require "openssl"
require "openssl/hmac"
require "openssl_ext/cipher"
require "base64"

module PlaceOS::Model::Credentials
  PREFIX = "\ecred1|"
  FIELDS = {
    "oauth_applications" => ["secret"],
    "oauth_strat"        => ["client_secret"],
    "ldap_strat"         => ["password"],
    "broker"             => ["password", "secret"],
    "trig"               => ["webhook_secret"],
    "user"               => ["access_token", "refresh_token"],
  }

  private def self.key(context, secret)
    raise "PLACE_SERVER_SECRET is required for credentials" if secret.blank?
    OpenSSL::HMAC.digest(:sha256, secret, "PlaceOS credentials v1:#{context}")
  end

  def self.encrypt(value : String, context : String, secret : String = ENV["PLACE_SERVER_SECRET"]) : String
    cipher = OpenSSL::Cipher.new("aes-256-gcm")
    cipher.encrypt
    cipher.key = key(context, secret)
    iv = cipher.random_iv
    body = cipher.update(value)
    cipher.final
    PREFIX + Base64.strict_encode(iv + cipher.gcm_tag + body)
  end

  def self.decrypt(value : String, context : String, secret : String = ENV["PLACE_SERVER_SECRET"]?.to_s) : String
    return value unless value.starts_with?(PREFIX)
    data = Base64.decode(value.byte_slice(PREFIX.bytesize))
    cipher = OpenSSL::Cipher.new("aes-256-gcm")
    cipher.decrypt
    cipher.key = key(context, secret)
    # The envelope holds a 96-bit nonce, a 128-bit tag and the ciphertext.
    raise ArgumentError.new("Invalid credential envelope") if data.size < 28
    cipher.iv = data[0, 12]
    cipher.gcm_tag = data[12, 16]
    plain = cipher.update(data[28..])
    cipher.final
    String.new(plain)
  end

  # PgORM writes String attributes directly, even with a converter. Encrypt the
  # persistence copy only, and restore plaintext on both load and reload.
  macro encrypted_fields(table)
    macro finished
      def persistent_attributes
        previous_def.tap do |values|
          {% for field in PlaceOS::Model::Credentials::FIELDS[table] %}
            if value = @{{field.id}}
              values[{{field.id.symbolize}}] = ::PlaceOS::Model::Credentials.encrypt(value, {{table + "." + field}})
            end
          {% end %}
        end
      end

      # PgORM's fast update bypasses persistent_attributes.
      def update_fields(**attributes)
        if attributes.keys.any? { |name| ::PlaceOS::Model::Credentials::FIELDS[{{table}}].includes?(name.to_s) }
          raise ::PgORM::Error::RecordNotSaved.new("Cannot update fields of a new record!") if new_record?
          assign_attributes(**attributes)
          self.class.update(self.id, persistent_attributes.select { |name, _| attributes.has_key?(name) })
          clear_changes_information
          self
        else
          super(**attributes)
        end
      end

      def self.new(rs : ::DB::ResultSet)
        previous_def(rs).tap(&.decrypt_credentials)
      end

      protected def load_attributes(rs : ::DB::ResultSet)
        previous_def(rs)
        decrypt_credentials
      end

      protected def decrypt_credentials
        {% for field in PlaceOS::Model::Credentials::FIELDS[table] %}
          if value = @{{field.id}}
            @{{field.id}} = ::PlaceOS::Model::Credentials.decrypt(value, {{table + "." + field}})
          end
        {% end %}
      end
    end
  end
end
