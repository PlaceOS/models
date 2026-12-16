require "./helper"

module PlaceOS::Model
  describe CredentialMigration do
    it "backfills legacy credentials in batches, preserving nulls and existing ciphertext" do
      # Isolate the migration from credentials created by other specs.
      DB.open(ENV["PG_DATABASE_URL"]) do |db|
        Credentials::FIELDS.each_key do |table|
          db.exec(%(CREATE TEMP TABLE "#{table}" AS SELECT * FROM public."#{table}" WITH NO DATA))
        end
        db.exec("INSERT INTO oauth_applications (id, secret) SELECT i, 'legacy' FROM generate_series(1, 251) i")
        db.exec(%(INSERT INTO "user" (id, access_token) VALUES ('a', 'old-token')))
        db.exec("INSERT INTO ldap_strat (id, password) VALUES ('a', NULL)")
        existing = Credentials.encrypt("client", "oauth_strat.client_secret")
        db.exec("INSERT INTO oauth_strat (id, client_secret) VALUES ('a', $1)", args: [existing])

        secret = ENV.delete("PLACE_SERVER_SECRET")
        begin
          expect_raises(Exception, /PLACE_SERVER_SECRET/) { CredentialMigration.backfill!(db) }
          db.query_one("SELECT secret FROM oauth_applications WHERE id = 1", as: String).should eq "legacy"
        ensure
          ENV["PLACE_SERVER_SECRET"] = secret if secret
        end

        CredentialMigration.backfill!(db).should eq 252
        CredentialMigration.backfill!(db).should eq 0
        encrypted = db.query_one("SELECT secret FROM oauth_applications WHERE id = 251", as: String)
        encrypted.should start_with(Credentials::PREFIX)
        Credentials.decrypt(encrypted, "oauth_applications.secret").should eq "legacy"
        token = db.query_one(%(SELECT access_token FROM "user"), as: String)
        Credentials.decrypt(token, "user.access_token").should eq "old-token"
        db.query_one(%(SELECT refresh_token FROM "user"), as: String?).should be_nil
        db.query_one("SELECT password FROM ldap_strat", as: String?).should be_nil
        db.query_one("SELECT client_secret FROM oauth_strat", as: String).should eq existing
      end
    end

    it "rotates atomically on an older schema and leaves plaintext alone" do
      DB.open(ENV["PG_DATABASE_URL"]) do |db|
        db.exec("SET search_path = pg_temp")
        db.exec("CREATE TEMP TABLE broker (id text PRIMARY KEY, password text, secret text)")
        password = Credentials.encrypt("password", "broker.password", "old")
        secret = Credentials.encrypt("secret", "broker.secret", "other")
        db.exec("INSERT INTO broker VALUES ('a', $1, $2), ('b', 'legacy', NULL)", args: [password, secret])

        expect_raises(Exception) { CredentialMigration.rotate!(db, "old") }
        db.query_one("SELECT password FROM broker WHERE id = 'a'", as: String).should eq password

        secret = Credentials.encrypt("secret", "broker.secret", "old")
        db.exec("UPDATE broker SET secret = $1 WHERE id = 'a'", args: [secret])
        CredentialMigration.rotate!(db, "old").should eq 2
        rotated = db.query_one("SELECT password, secret FROM broker WHERE id = 'a'", as: {String, String})
        Credentials.decrypt(rotated[0], "broker.password").should eq "password"
        Credentials.decrypt(rotated[1], "broker.secret").should eq "secret"
        db.query_one("SELECT password FROM broker WHERE id = 'b'", as: String).should eq "legacy"
      end
    end
  end
end
