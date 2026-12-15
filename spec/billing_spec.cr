require "./helper"

module PlaceOS::Model
  describe "billing" do
    Spec.before_each do
      BillingEvent.clear
      BillingInvoice.clear
      BillingUsageSnapshot.clear
      BillingAccount.clear
      BillingPrice.clear
      OrganisationFeature.clear
      BillingFeature.clear
    end

    describe BillingFeature do
      test_round_trip(BillingFeature)

      it "has unique, machine readable keys" do
        Generator.billing_feature(key: "signage").save!
        BillingFeature.find_key?("signage").should_not be_nil
        Generator.billing_feature(key: "signage").valid?.should be_false
        Generator.billing_feature(key: "Digital Signage").valid?.should be_false
      end
    end

    describe OrganisationFeature do
      it "enables, disables and re-enables a feature" do
        organisation = Generator.organisation.save!
        feature = Generator.billing_feature.save!
        org_id = organisation.id.as(UUID)

        row = OrganisationFeature.enable!(org_id, feature)
        row.enabled.should be_true
        OrganisationFeature.enable!(org_id, feature).id.should eq row.id
        OrganisationFeature.enabled_for(org_id).size.should eq 1

        row.disable!
        OrganisationFeature.enabled_for(org_id).should be_empty
        row.disabled_at.should_not be_nil

        again = OrganisationFeature.enable!(org_id, feature)
        again.id.should eq row.id
        again.disabled_at.should be_nil
      end
    end

    describe BillingPrice do
      test_round_trip(BillingPrice)

      it "requires the amount for its mode" do
        organisation = Generator.organisation.save!
        price = Generator.billing_price(unit_amount: nil)
        price.valid?.should be_false

        override = Generator.billing_price(organisation: organisation, mode: BillingPrice::MODE_DISCOUNT)
        override.valid?.should be_true
        override.discount_percent = 101
        override.valid?.should be_false

        fixed = Generator.billing_price(organisation: organisation, mode: BillingPrice::MODE_FIXED, free_quantity: nil)
        fixed.valid?.should be_true
      end

      it "only allows per unit defaults with a free quantity" do
        Generator.billing_price(mode: BillingPrice::MODE_FIXED).valid?.should be_false
        Generator.billing_price(free_quantity: nil).valid?.should be_false
      end

      it "finds the current default and override" do
        feature = Generator.billing_feature.save!
        feature_id = feature.id.as(UUID)
        organisation = Generator.organisation.save!
        org_id = organisation.id.as(UUID)

        old = Generator.billing_price(feature: feature, unit_amount: 1000_i64)
        old.valid_until = Time.utc(2026, 1, 1)
        old.save!
        current = Generator.billing_price(feature: feature, unit_amount: 1500_i64)
        current.valid_from = Time.utc(2026, 1, 1)
        current.save!

        BillingPrice.default_for(feature_id).try(&.id).should eq current.id
        BillingPrice.default_for(feature_id, Time.utc(2025, 6, 1)).try(&.id).should eq old.id
        BillingPrice.override_for(feature_id, org_id).should be_nil

        override = Generator.billing_price(feature: feature, organisation: organisation, mode: BillingPrice::MODE_DISCOUNT).save!
        BillingPrice.override_for(feature_id, org_id).try(&.id).should eq override.id
        BillingPrice.default_for(feature_id).try(&.id).should eq current.id
      end

      it "normalises the currency" do
        price = Generator.billing_price
        price.currency = "AUD"
        price.save!.currency.should eq "aud"
      end
    end

    describe BillingAccount do
      test_round_trip(BillingAccount)

      it "starts the trial when the first card is saved" do
        account = Generator.billing_account.save!
        account.status.should eq BillingAccount::STATUS_INCOMPLETE
        account.card?.should be_false

        now = Time.utc
        account.stripe_customer_id = "cus_#{Random.new.hex(4)}"
        account.card_saved("visa", "4242", 12, 2030, at: now).save!
        account.card?.should be_true
        account.status.should eq BillingAccount::STATUS_ACTIVE
        account.trial_ends_at.should eq now + 30.days
        account.next_invoice_at.should eq now + 30.days
        account.in_trial?(now + 1.day).should be_true

        # a replacement card does not restart the trial
        account.card_saved("mastercard", "4444", 1, 2031, at: now + 10.days).save!
        account.trial_ends_at.should eq now + 30.days
        account.card_brand.should eq "mastercard"
      end

      it "tracks past due" do
        account = Generator.billing_account
        account.stripe_customer_id = "cus_#{Random.new.hex(4)}"
        account.card_saved("visa", "4242", 12, 2030)
        account.mark_past_due.save!
        account.past_due?.should be_true
        since = account.past_due_since
        account.mark_past_due.past_due_since.should eq since
        account.mark_paid_up.save!
        account.status.should eq BillingAccount::STATUS_ACTIVE
        account.past_due_since.should be_nil
      end

      it "finds card accounts with an invoice due" do
        due = Generator.billing_account
        due.next_invoice_at = 1.day.ago
        due.save!

        later = Generator.billing_account
        later.next_invoice_at = 1.day.from_now
        later.save!

        direct = Generator.billing_account
        direct.billing_mode = BillingAccount::MODE_DIRECT
        direct.next_invoice_at = 1.day.ago
        direct.save!

        BillingAccount.invoice_due.map(&.id).should eq [due.id]
      end

      it "allows one account per organisation and keeps mode out of mass assignment" do
        organisation = Generator.organisation.save!
        Generator.billing_account(organisation).save!
        Generator.billing_account(organisation).valid?.should be_false

        BillingAccount.from_json(%({"currency":"usd","billing_mode":"direct"})).billing_mode.should eq BillingAccount::MODE_CARD
      end
    end

    describe BillingUsageSnapshot do
      it "records one count per day and reports the peak" do
        organisation = Generator.organisation.save!
        org_id = organisation.id.as(UUID)
        day = Time.utc(2026, 11, 3, 2, 0, 0)

        BillingUsageSnapshot.record(org_id, "signage_systems", 3, at: day)
        BillingUsageSnapshot.record(org_id, "signage_systems", 5, at: day + 20.hours)
        BillingUsageSnapshot.record(org_id, "signage_systems", 4, at: day + 1.day)
        BillingUsageSnapshot.record(org_id, "level_zones", 9, at: day)

        BillingUsageSnapshot.where(organisation_id: org_id, metric: "signage_systems").count.should eq 2
        BillingUsageSnapshot.peak(org_id, "signage_systems", Time.utc(2026, 11, 1), Time.utc(2026, 12, 1)).should eq 5
        BillingUsageSnapshot.peak(org_id, "signage_systems", Time.utc(2026, 11, 4), Time.utc(2026, 12, 1)).should eq 4
        BillingUsageSnapshot.peak(org_id, "signage_systems", Time.utc(2026, 12, 1), Time.utc(2027, 1, 1)).should be_nil
      end
    end

    describe BillingInvoice do
      test_round_trip(BillingInvoice)

      it "stores frozen lines and allows one invoice per period" do
        organisation = Generator.organisation.save!
        invoice = Generator.billing_invoice(organisation)
        invoice.lines = [BillingInvoice::Line.new("signage", "signage_systems", "Signage displays", 4, 1, 1500_i64, 4500_i64)]
        invoice.subtotal = 4500_i64
        invoice.save!

        found = BillingInvoice.for_period?(organisation.id.as(UUID), invoice.period_start).not_nil!
        found.lines.first.amount.should eq 4500
        found.lines.first.free_quantity.should eq 1

        Generator.billing_invoice(organisation).valid?.should be_false
        BillingInvoice.unfinished.map(&.id).should eq [invoice.id]
      end

      it "knows when it is overdue" do
        invoice = Generator.billing_invoice
        invoice.stripe_status = "open"
        invoice.due_at = 1.day.ago
        invoice.overdue?.should be_true
        invoice.due_at = 1.day.from_now
        invoice.overdue?.should be_false
        invoice.stripe_status = "paid"
        invoice.due_at = 1.day.ago
        invoice.overdue?.should be_false
      end
    end

    describe BillingEvent do
      it "claims an event only once" do
        first = BillingEvent.claim?("evt_123", "invoice.paid")
        first.should_not be_nil
        BillingEvent.claim?("evt_123", "invoice.paid").should be_nil
        first.not_nil!.processed!.processed_at.should_not be_nil
      end
    end
  end
end
