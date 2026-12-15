require "./helper"

module PlaceOS::Model
  describe CustomDomain do
    Spec.before_each do
      CustomDomain.clear
    end

    test_round_trip(CustomDomain)

    it "normalises the hostname" do
      domain = Generator.custom_domain(hostname: "Signage.Acme.COM.").save!
      domain.hostname.should eq "signage.acme.com"
      domain.state.should eq CustomDomain::STATE_PENDING_DNS
    end

    it "rejects invalid hostnames" do
      ["acme", "*.acme.com", "acme..com", "-a.acme.com", "http://acme.com"].each do |hostname|
        Generator.custom_domain(hostname: hostname).valid?.should be_false
      end
    end

    it "allows one registration per organisation" do
      organisation = Generator.organisation.save!
      Generator.custom_domain(organisation, "signage.acme.com").save!
      Generator.custom_domain(organisation, "signage.acme.com").valid?.should be_false
    end

    it "lets only one organisation verify a hostname" do
      first = Generator.custom_domain(hostname: "signage.acme.com").save!
      second = Generator.custom_domain(hostname: "signage.acme.com").save!

      first.transition(CustomDomain::STATE_PENDING_TLS).save!
      CustomDomain.verified_owner("Signage.acme.com.").try(&.id).should eq first.id

      second.transition(CustomDomain::STATE_PENDING_TLS)
      second.valid?.should be_false
      second.errors.first.message.to_s.should contain "another organisation"

      first.transition(CustomDomain::STATE_FAILED, error: "timed out").save!
      first.last_error.should eq "timed out"
      second.valid?.should be_true
    end

    it "records activation" do
      domain = Generator.custom_domain.save!
      domain.transition(CustomDomain::STATE_ACTIVE).save!
      domain.active?.should be_true
      domain.activated_at.should_not be_nil
      domain.last_error.should be_nil
      CustomDomain.in_state(CustomDomain::STATE_ACTIVE).map(&.id).should eq [domain.id]
    end

    it "does not mass assign state or Cloudflare details" do
      domain = CustomDomain.from_json(%({"hostname":"a.b.com","state":"active","cloudflare_hostname_id":"x","authority_id":"auth-1"}))
      domain.state.should eq CustomDomain::STATE_PENDING_DNS
      domain.cloudflare_hostname_id.should be_nil
      domain.authority_id.should be_nil
    end
  end
end
