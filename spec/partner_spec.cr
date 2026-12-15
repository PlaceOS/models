require "./helper"

module PlaceOS::Model
  describe Partner do
    Spec.before_each do
      ControlSystem.clear
      Zone.clear
      Authority.clear
      # invoices keep their organisation (ON DELETE RESTRICT)
      BillingInvoice.clear
      Organisation.clear
      Partner.clear
    end

    it "saves a partner" do
      partner = Generator.partner.save!
      partner.persisted?.should be_true
      partner.management.should be_false
      partner.parent_id.should be_nil
    end

    it "saves a management partner" do
      partner = Generator.partner(management: true).save!
      partner.management.should be_true
    end

    it "rejects duplicate partner names" do
      existing = Generator.partner.save!
      duplicate = Generator.partner
      duplicate.name = existing.name
      duplicate.valid?.should be_false
      duplicate.errors.map(&.field).should contain(:name)
    end

    it "supports a two-tier parent chain" do
      distributor = Generator.partner.save!
      reseller = Generator.partner(parent: distributor).save!
      reseller.parent_id.should eq distributor.id
      distributor.children.to_a.map(&.id).should contain(reseller.id)
    end

    it "rejects a partner as its own parent" do
      partner = Generator.partner.save!
      partner.parent_id = partner.id
      partner.valid?.should be_false
      partner.errors.map(&.field).should contain(:parent_id)
    end

    it "rejects a cycle in the parent chain" do
      top = Generator.partner.save!
      bottom = Generator.partner(parent: top).save!
      top.parent_id = bottom.id
      top.valid?.should be_false
      top.errors.map(&.field).should contain(:parent_id)
    end

    it "lists its clients" do
      partner = Generator.partner.save!
      org = Generator.organisation(partner: partner).save!
      Generator.organisation.save!
      partner.organisations.to_a.map(&.id).should eq [org.id]
    end

    it "refuses to delete a partner that still has clients" do
      partner = Generator.partner.save!
      Generator.organisation(partner: partner).save!

      expect_raises(Exception, /foreign key/) { partner.destroy }
      Partner.find?(partner.id.not_nil!).should_not be_nil
    end

    it "records changes in history" do
      partner = Generator.partner.save!
      partner.description = "managed services"
      partner.save!
      partner.destroy

      entries = partner.change_history.to_a
      entries.map(&.action).should eq ["delete", "update", "create"]
      entries[1].changed_fields.should eq ["description"]
      entries[0].snapshot.not_nil!["name"].should eq partner.name
    end
  end
end
