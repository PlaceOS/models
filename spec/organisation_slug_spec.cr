require "./helper"

module PlaceOS::Model
  describe OrganisationSlug do
    Spec.before_each do
      OrganisationSlug.clear
    end

    test_round_trip(OrganisationSlug)

    it "accepts DNS labels only" do
      ["acme-com-au", "a", "x1-2"].each do |slug|
        OrganisationSlug.new(slug: slug).valid?.should be_true
      end
      ["-acme", "acme-", "ac.me", "ac_me", "a" * 64, ""].each do |slug|
        OrganisationSlug.new(slug: slug).valid?.should be_false
      end
    end

    it "normalises case" do
      slug = OrganisationSlug.new(slug: "Acme-COM", email_domain: " Acme.COM ").save!
      slug.slug.should eq "acme-com"
      slug.email_domain.should eq "acme.com"
      OrganisationSlug.taken?("ACME-com").should be_true
      OrganisationSlug.find_by_email_domain?("ACME.com").try(&.id).should eq slug.id
    end

    it "never hands out a slug or email domain twice" do
      Generator.organisation_slug(email_domain: "acme.com").save!

      duplicate = OrganisationSlug.new(slug: "acme-com")
      duplicate.valid?.should be_false

      other = OrganisationSlug.new(slug: "acme-2", email_domain: "acme.com")
      other.valid?.should be_false
      other.errors.first.field.should eq :email_domain
    end

    it "outlives its organisation" do
      organisation = Generator.organisation.save!
      slug = Generator.organisation_slug(organisation: organisation).save!
      organisation.destroy

      reloaded = OrganisationSlug.find!(slug.id.as(UUID))
      reloaded.organisation_id.should be_nil
      OrganisationSlug.taken?(slug.slug).should be_true
    end
  end
end
