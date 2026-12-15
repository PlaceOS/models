require "./helper"

module PlaceOS::Model
  describe SelfServiceAccount do
    Spec.before_each do
      SelfServiceAccount.clear
    end

    test_round_trip(SelfServiceAccount)

    it "normalises the email and derives its domain" do
      account = Generator.self_service_account(email: " Jane.Doe@Acme.COM.au ").save!
      account.email.should eq "jane.doe@acme.com.au"
      account.email_domain.should eq "acme.com.au"
      account.state.should eq SelfServiceAccount::STATE_UNVERIFIED
    end

    it "requires a known provider and a valid email" do
      account = Generator.self_service_account
      account.provider = "github"
      account.email = "not-an-email"
      account.valid?.should be_false
      account.errors.map(&.field).should contain :provider
      account.errors.map(&.field).should contain :email
    end

    it "keeps one account per identity" do
      first = Generator.self_service_account.save!
      second = Generator.self_service_account
      second.subject = first.subject
      second.valid?.should be_false
      second.errors.first.field.should eq :subject

      second.provider = SelfServiceAccount::PROVIDER_MICROSOFT
      second.valid?.should be_true

      SelfServiceAccount.find_identity?(first.provider, first.subject).try(&.id).should eq first.id
    end

    it "does not mass assign state, links or verification" do
      account = SelfServiceAccount.from_json(%({"provider":"google","subject":"x","email":"a@b.com","state":"active","user_id":"user-1","verification_digest":"abc"}))
      account.state.should eq SelfServiceAccount::STATE_UNVERIFIED
      account.user_id.should be_nil
      account.verification_digest.should be_nil
    end

    describe "verification" do
      it "issues a single use token stored as a digest" do
        account = Generator.self_service_account.save!
        token = account.issue_verification!

        account.verification_digest.should eq SelfServiceAccount.digest(token)
        account.verification_digest.should_not eq token
        account.to_json.should_not contain account.verification_digest.not_nil!

        found = SelfServiceAccount.find_by_verification?(token).not_nil!
        found.id.should eq account.id
        found.verify!
        found.verified?.should be_true

        SelfServiceAccount.find_by_verification?(token).should be_nil
      end

      it "replaces an earlier token" do
        account = Generator.self_service_account.save!
        first = account.issue_verification!
        second = account.issue_verification!
        SelfServiceAccount.find_by_verification?(first).should be_nil
        SelfServiceAccount.find_by_verification?(second).should_not be_nil
      end

      it "ignores expired tokens" do
        account = Generator.self_service_account.save!
        token = account.issue_verification!(ttl: 1.hour)
        Timecop.travel(2.hours.from_now) do
          SelfServiceAccount.find_by_verification?(token).should be_nil
        end
      end
    end

    it "lists accounts waiting for approval in an organisation" do
      organisation = Generator.organisation.save!
      pending = Generator.self_service_account(organisation: organisation)
      pending.state = SelfServiceAccount::STATE_PENDING
      pending.save!
      active = Generator.self_service_account(organisation: organisation)
      active.state = SelfServiceAccount::STATE_ACTIVE
      active.save!

      SelfServiceAccount.pending_for(organisation.id.as(UUID)).map(&.id).should eq [pending.id]
    ensure
      SelfServiceAccount.clear
      organisation.try &.destroy
    end
  end
end
