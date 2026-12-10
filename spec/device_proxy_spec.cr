require "./helper"
require "uuid"

module PlaceOS::Model
  DEVICE_PROXY_SCRIPT = "export default async ({ context }) => ({ data: { secrets: { token: 'fetched' } }, type: 'application/json' })"

  describe DeviceProxy do
    Spec.before_each do
      History.clear
      DeviceProxy.clear
    end

    test_round_trip(DeviceProxy)

    it "saves with a uuid primary key" do
      row = Generator.device_proxy.save!
      row.id.should be_a(UUID)
      DeviceProxy.find!(row.id.as(UUID)).slug.should eq row.slug
    end

    describe "secrets" do
      it "encrypts secrets and keeps them out of as_json" do
        row = Generator.device_proxy(secrets: {
          "username" => JSON::Any.new("admin"),
          "password" => JSON::Any.new("not-a-real-password"),
        }).save!

        row.secrets_encrypted?.should be_true
        row.secrets.should_not contain "not-a-real-password"

        found = DeviceProxy.find!(row.id.as(UUID))
        found.secrets_json["password"].as_s.should eq "not-a-real-password"

        rendered = found.as_json.to_json
        rendered.should_not contain "not-a-real-password"
        rendered.should_not contain %("secrets")
        found.as_json[:secret_keys].should eq ["password", "username"]
        found.as_json[:auth_type].should eq "basic"
      end

      it "does not double encrypt on repeated saves" do
        row = Generator.device_proxy(auth_type: DeviceProxy::AuthType::Bearer, secrets: {"token" => JSON::Any.new("one")}).save!
        ciphertext = row.secrets
        row.name = "renamed"
        row.save!
        row.secrets.should eq ciphertext
        DeviceProxy.find!(row.id.as(UUID)).secrets_json["token"].as_s.should eq "one"
      end

      it "replaces secrets" do
        row = Generator.device_proxy(auth_type: DeviceProxy::AuthType::Bearer, secrets: {"token" => JSON::Any.new("one")}).save!
        row.secrets_json = {"token" => JSON::Any.new("two")}
        row.save!
        DeviceProxy.find!(row.id.as(UUID)).secrets_json["token"].as_s.should eq "two"
      end

      it "is not mass assignable" do
        row = DeviceProxy.from_json(%({"slug":"cam","name":"Cam","secrets":"{\\"token\\":\\"x\\"}"}))
        row.secrets.should eq "{}"
      end

      it "rejects secrets that are not a JSON object" do
        row = Generator.device_proxy(auth_type: DeviceProxy::AuthType::None)
        row.secrets = "[1, 2]"
        row.valid?.should be_false
        row.errors.map(&.field).should contain :secrets
      end

      {
        DeviceProxy::AuthType::Basic      => ["username", "password"],
        DeviceProxy::AuthType::Digest     => ["username", "password"],
        DeviceProxy::AuthType::Bearer     => ["token"],
        DeviceProxy::AuthType::Header     => ["header", "value"],
        DeviceProxy::AuthType::QueryParam => ["param", "value"],
      }.each do |auth_type, keys|
        it "requires #{keys.join(" and ")} for #{auth_type}" do
          Generator.device_proxy(auth_type: auth_type).valid?.should be_true

          keys.each do |key|
            secrets = keys.to_h { |k| {k, JSON::Any.new("x")} }
            secrets[key] = JSON::Any.new("")
            row = Generator.device_proxy(auth_type: auth_type, secrets: secrets)
            row.valid?.should be_false
            row.errors.map(&.message).join.should contain key

            secrets.delete(key)
            Generator.device_proxy(auth_type: auth_type, secrets: secrets).valid?.should be_false
          end
        end
      end

      it "accepts any secrets for none" do
        row = Generator.device_proxy(auth_type: DeviceProxy::AuthType::None, secrets: {
          "apikey"     => JSON::Any.new("k"),
          "lagSeconds" => JSON::Any.new(0_i64),
        }).save!
        DeviceProxy.find!(row.id.as(UUID)).secrets_json["lagSeconds"].as_i.should eq 0
      end

      it "doesn't require auth secrets when a script can supply them" do
        row = Generator.device_proxy(
          auth_type: DeviceProxy::AuthType::Bearer,
          secrets: {"client_id" => JSON::Any.new("id"), "client_secret" => JSON::Any.new("shh")},
          script: DEVICE_PROXY_SCRIPT,
        )
        row.valid?.should be_true

        row.script = nil
        row.valid?.should be_false
        row.errors.map(&.field).should contain :secrets
      end
    end

    describe "slug" do
      it "normalises case and whitespace" do
        row = Generator.device_proxy(slug: "  Sony-Cam ").save!
        row.slug.should eq "sony-cam"
      end

      it "rejects invalid slugs" do
        ["sony cam", "sony_cam", "-cam", "cam-", "sony--cam", "cam/1", "a" * 65].each do |slug|
          row = Generator.device_proxy(slug: slug)
          row.valid?.should be_false
          row.errors.map(&.field).should contain :slug
        end
        Generator.device_proxy(slug: "a" * 64).valid?.should be_true
      end

      it "is unique per authority" do
        authority = Generator.localhost_authority
        other = Generator.authority(domain: "http://proxy-#{UUID.random}.test").save!

        Generator.device_proxy(authority: authority, slug: "rhombus-cam").save!
        Generator.device_proxy(authority: other, slug: "rhombus-cam").save!

        duplicate = Generator.device_proxy(authority: authority, slug: "Rhombus-Cam")
        duplicate.valid?.should be_false
        duplicate.errors.map(&.field).should contain :slug
      end

      it "finds a row by authority and slug" do
        authority = Generator.localhost_authority
        other = Generator.authority(domain: "http://proxy-#{UUID.random}.test").save!
        row = Generator.device_proxy(authority: authority, slug: "axis-cam").save!
        Generator.device_proxy(authority: other, slug: "axis-cam").save!

        DeviceProxy.find_by_slug(authority.id.as(String), "Axis-Cam").try(&.id).should eq row.id
        DeviceProxy.find_by_slug(authority.id.as(String), "missing").should be_nil
      end
    end

    describe "script" do
      it "is optional for every auth type" do
        DeviceProxy::AuthType.each do |auth_type|
          Generator.device_proxy(auth_type: auth_type).valid?.should be_true
          Generator.device_proxy(auth_type: auth_type, script: DEVICE_PROXY_SCRIPT).valid?.should be_true
        end
      end

      it "treats a blank script as no script" do
        row = Generator.device_proxy(script: "   ").save!
        DeviceProxy.find!(row.id.as(UUID)).script.should be_nil
      end

      it "is stored verbatim" do
        js = %(export default async ({ context }) => ({ data: { url: `https://a.test/?x=${1 < 2 && "y"}` }, type: "application/json" });)
        row = Generator.device_proxy(auth_type: DeviceProxy::AuthType::Header, script: js).save!
        DeviceProxy.find!(row.id.as(UUID)).script.should eq js
      end
    end

    describe "history" do
      it "records changes without secret values" do
        row = Generator.device_proxy(auth_type: DeviceProxy::AuthType::Bearer, secrets: {"token" => JSON::Any.new("first-token")}).save!
        created = row.change_history.to_a.first
        created.action.should eq "create"
        created.changed_fields.should contain "secrets"
        created.diff.to_json.should_not contain row.secrets

        row.secrets_json = {"token" => JSON::Any.new("second-token")}
        row.script = DEVICE_PROXY_SCRIPT
        row.save!

        updated = row.change_history.to_a.first
        updated.action.should eq "update"
        updated.changed_fields.sort.should eq ["script", "secrets"]
        updated.diff["secrets"].should eq JSON::Any.new([History::Tracked::REDACTED, History::Tracked::REDACTED])
        updated.diff["script"][1].as_s.should eq DEVICE_PROXY_SCRIPT

        rendered = row.change_history.to_a.to_json
        rendered.should_not contain "first-token"
        rendered.should_not contain "second-token"
      end

      it "keeps secrets out of the delete snapshot" do
        row = Generator.device_proxy.save!
        id = row.id.to_s
        row.destroy

        deleted = DeviceProxy.change_history(id).to_a.first
        deleted.action.should eq "delete"
        snapshot = deleted.snapshot.not_nil!.as_h
        snapshot["slug"].as_s.should eq row.slug
        snapshot.has_key?("secrets").should be_false
      end
    end

    it "cannot move to another authority" do
      row = Generator.device_proxy.save!
      row.authority_id = Generator.authority(domain: "http://proxy-#{UUID.random}.test").save!.id.as(String)
      row.valid?.should be_false
      row.errors.map(&.field).should contain :authority_id
    end

    it "defaults to verifying TLS" do
      Generator.device_proxy.verify_tls.should be_true
    end

    it "is removed with its authority" do
      authority = Generator.authority(domain: "http://proxy-#{UUID.random}.test").save!
      row = Generator.device_proxy(authority: authority).save!
      authority.destroy
      DeviceProxy.find?(row.id.as(UUID)).should be_nil
    end
  end
end
