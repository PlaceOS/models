require "./helper"

module PlaceOS::Model
  # The public views of the sign on strategies never carry their credentials
  describe "authentication strategy credentials" do
    # `to_public_json` writes unset optional fields as null, the model and struct leave them out
    present = ->(json : String) { JSON.parse(json).as_h.reject { |_, value| value.raw.nil? } }

    it "omits the OAuth client secret" do
      strat = Generator.oauth_strat.save!
      full = JSON.parse(strat.to_json).as_h
      full["client_secret"].as_s.should_not be_empty

      JSON.parse(strat.to_public_json).as_h.has_key?("client_secret").should be_false
      shown = present.call(strat.to_public_json)
      shown.should eq full.reject("client_secret")
      shown["id"].as_s.should eq strat.id
      shown["client_id"].as_s.should eq strat.client_id
      shown["authority_id"].as_s.should eq strat.authority_id
      shown["created_at"].should eq full["created_at"]

      JSON.parse(strat.to_public_struct.to_json).as_h.should eq present.call(strat.to_public_json)
    end

    it "keeps the OAuth client secret when assigned a null" do
      strat = Generator.oauth_strat
      strat.client_secret = "stored-secret"
      strat.save!

      strat.assign_attributes_from_json(%({"name": "renamed", "client_secret": null}))
      strat.name.should eq "renamed"
      strat.client_secret.should eq "stored-secret"

      strat.assign_attributes_from_json(%({"client_secret": "replacement"}))
      strat.client_secret.should eq "replacement"
      strat.name.should eq "renamed"
    end

    it "omits the LDAP bind password" do
      strat = Generator.ldap_strat
      strat.bind_dn = "cn=admin,dc=example,dc=com"
      strat.password = "bind-password"
      strat.save!
      full = JSON.parse(strat.to_json).as_h
      full["password"].as_s.should eq "bind-password"

      JSON.parse(strat.to_public_json).as_h.has_key?("password").should be_false
      shown = present.call(strat.to_public_json)
      shown.should eq full.reject("password")
      shown["id"].as_s.should eq strat.id
      shown["bind_dn"].as_s.should eq "cn=admin,dc=example,dc=com"
      shown["authority_id"].as_s.should eq strat.authority_id

      JSON.parse(strat.to_public_struct.to_json).as_h.should eq present.call(strat.to_public_json)
    end

    it "keeps every SAML field" do
      strat = Generator.adfs_strat.save!
      present.call(strat.to_public_json).should eq JSON.parse(strat.to_json).as_h
      JSON.parse(strat.to_public_struct.to_json).as_h.should eq present.call(strat.to_public_json)
    end
  end
end
