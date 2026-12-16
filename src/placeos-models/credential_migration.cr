require "db"
require "./base/credentials"

# Operate on stored values directly. Model getters would already have tried
# to decrypt them with the current key, and saves would record new history.
module PlaceOS::Model::CredentialMigration
  def self.backfill!(db : DB::Database) : Int64
    rewrite!(db, nil)
  end

  def self.rotate!(db : DB::Database, old_secret : String) : Int64
    rewrite!(db, old_secret)
  end

  # Keep key rotation atomic across all fields. A failed decryption must not
  # leave some records using the new secret and others using the old one.
  private def self.rewrite!(db : DB::Database, old_secret : String?) : Int64
    total = 0_i64
    db.transaction do |tx|
      conn = tx.connection
      Credentials::FIELDS.each do |table, columns|
        # Rotation can also run against installations on an older schema.
        if old_secret
          next unless conn.query_one("SELECT to_regclass($1) IS NOT NULL", args: [%("#{table}")], as: Bool)
        end
        columns.each do |column|
          total += rewrite_column!(conn, table, column, old_secret)
        end
      end
    end
    total
  end

  # Only identifiers from the model's credential registry are interpolated.
  private def self.rewrite_column!(conn : DB::Connection, table : String, column : String, old_secret : String?) : Int64
    context = "#{table}.#{column}"
    total = 0_i64
    cursor = nil
    loop do
      rows = conn.query_all(<<-SQL, args: [Credentials::PREFIX, !old_secret.nil?, cursor], as: {Int64 | String, String})
        SELECT id, "#{column}" FROM "#{table}"
        WHERE starts_with("#{column}", $1) = $2 AND (id > $3 OR $3 IS NULL)
        ORDER BY id LIMIT 250 FOR UPDATE
        SQL
      break if rows.empty?
      raise "PLACE_SERVER_SECRET is required to migrate credentials" if ENV["PLACE_SERVER_SECRET"]?.to_s.blank?

      rows.each do |id, value|
        plain = old_secret ? Credentials.decrypt(value, context, old_secret) : value
        encrypted = Credentials.encrypt(plain, context)
        conn.exec(%(UPDATE "#{table}" SET "#{column}" = $1 WHERE id = $2), args: [encrypted, id])
        cursor = id
      end
      total += rows.size
    end
    total
  end
end
