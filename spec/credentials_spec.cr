require "./helper"

module PlaceOS::Model
  macro check_credential(generator, field)
      it "encrypts {{ generator.id }}.{{ field.id }} and preserves the model accessor" do
        record = Generator.{{ generator.id }}
        record.{{ field.id }} = "initial-value"
        record.save!
        plain = record.{{ field.id }}
        plain.should_not be_nil
        table = record.class.table_name
        id = record.id.not_nil!
        sql = %(SELECT {{ field.id }} FROM "#{table}" WHERE id = $1)
        db = PgORM::Database.pool
        raw = db.query_one(sql, args: [id], as: String)
        raw.should start_with(Credentials::PREFIX)
        raw.should_not eq plain
        found = record.class.find!(id)
        found.{{ field.id }}.should eq plain
        found.{{ field.id }} = "updated-value"
        found.save!
        found.reload!.{{ field.id }}.should eq "updated-value"
        db.query_one(sql, args: [id], as: String).should_not eq "updated-value"
        found.update_fields({{ field.id }}: "fast-update")
        found.reload!.{{ field.id }}.should eq "fast-update"
        db.query_one(sql, args: [id], as: String).should start_with(Credentials::PREFIX)
      end
    end

  describe Credentials do
    check_credential(doorkeeper_application, secret)
    check_credential(oauth_strat, client_secret)
    check_credential(ldap_strat, password)
    check_credential(broker, password)
    check_credential(broker, secret)
    check_credential(trigger_instance, webhook_secret)
    check_credential(user, access_token)
    check_credential(user, refresh_token)

    it "preserves absent LDAP passwords and empty strings" do
      ldap = Generator.ldap_strat.save!
      ldap.reload!.password.should be_nil
      ldap.password = ""
      ldap.save!.reload!.password.should eq ""
      ldap.password = nil
      ldap.save!.reload!.password.should be_nil
    end

    it "decrypts credentials in changefeed rows" do
      broker = Generator.broker
      broker.password = "feed-password"
      broker.save!
      sql = %(SELECT row_to_json(broker)::text FROM broker WHERE id = $1)
      row = PgORM::Database.pool.query_one(sql, args: [broker.id], as: String)
      row.should_not contain("feed-password")
      Broker.from_trusted_json(row).password.should eq "feed-password"
    end

    it "authenticates the field context and key" do
      encrypted = Credentials.encrypt("value", "oauth_strat.client_secret", "key")
      expect_raises(OpenSSL::Cipher::Error) { Credentials.decrypt(encrypted, "ldap_strat.password", "key") }
      expect_raises(OpenSSL::Cipher::Error) { Credentials.decrypt(encrypted, "oauth_strat.client_secret", "other") }
    end
  end
end
