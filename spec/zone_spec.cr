require "./helper"

module PlaceOS::Model
  describe Zone do
    test_round_trip(Zone)

    it "saves a zone" do
      zone = Generator.zone

      begin
        zone.save!
      rescue e : PgORM::Error::RecordInvalid
        inspect_error(e)
        raise e
      end

      zone.should_not be_nil
      id = zone.id
      id.should start_with "zone-" if id
      zone.persisted?.should be_true
    end

    it "no duplicate zone names" do
      expect_raises(PgORM::Error::RecordInvalid) do
        name = RANDOM.base64(10)
        zone1 = Zone.new(
          name: name,
        )
        zone1.save!
        zone2 = Zone.new(
          name: name,
        )
        zone2.save!
      end
    end

    it "scopes name uniqueness to the organisation" do
      previous = ENV["PLACE_TENANCY_ENFORCE"]?
      ENV["PLACE_TENANCY_ENFORCE"] = "true"
      org_a = Generator.organisation.save!
      org_b = Generator.organisation.save!
      name = "Boardroom #{RANDOM.hex(3)}"

      first = Generator.zone.tap { |z| z.name = name; z.organisation_id = org_a.id }.save!
      Generator.zone.tap { |z| z.name = name; z.organisation_id = org_b.id }.save!

      duplicate = Generator.zone.tap { |z| z.name = name; z.organisation_id = org_a.id }
      duplicate.valid?.should be_false
      duplicate.errors.map(&.field).should contain(:name)

      # rows with no organisation are unique among themselves
      unowned = Generator.zone.tap(&.name=(name)).save!
      Generator.zone.tap(&.name=(name)).valid?.should be_false

      first.destroy
      unowned.destroy
    ensure
      if previous
        ENV["PLACE_TENANCY_ENFORCE"] = previous
      else
        ENV.delete("PLACE_TENANCY_ENFORCE")
      end
    end

    it "has unique tags" do
      zone = Generator.zone
      zone.tags << "hello"
      zone.tags << "hello"
      zone.tags << "bye"
      zone.save!
      Zone.find!(zone.id.as(String)).tags.should eq Set{"hello", "bye"}
    end

    it "supports zone hierarchies" do
      zone = Generator.zone

      begin
        zone.save!
      rescue e : PgORM::Error::RecordInvalid
        inspect_error(e)
        raise e
      end

      zone.should_not be_nil
      id = zone.id.as(String)
      id.should start_with "zone-"
      zone.persisted?.should be_true

      zone2 = Generator.zone
      zone2.parent_id = id
      begin
        zone2.save!
      rescue e : PgORM::Error::RecordInvalid
        inspect_error(e)
        raise e
      end

      id2 = zone2.id.as(String)
      id2.should start_with "zone-"

      zone3 = Generator.zone
      zone3.parent_id = id2

      # should work before persisted
      zone3.root_zone_id.should eq id

      begin
        zone3.save!
      rescue e : PgORM::Error::RecordInvalid
        inspect_error(e)
        raise e
      end

      zone3.root_zone_id.should eq id

      zone.children.to_a.map(&.id).should eq [id2]
      zone2.parent!.id.should eq id

      # show that deleting the parent deletes the children
      Zone.find!(id2.as(String)).id.should eq id2
      zone.destroy
      Zone.find?(id2.as(String)).should be_nil
    end

    it "should create triggers when added and removed from a zone" do
      # Set up
      zone = Generator.zone.save!
      cs = Generator.control_system

      id = zone.id
      cs.zones = [id] if id

      cs.save!

      trigger = Trigger.create!(name: "trigger test")

      # No trigger_instances associated with zone
      zone.trigger_instances.to_a.size.should eq 0
      cs.triggers.to_a.size.should eq 0

      id = trigger.id
      zone.triggers = [id] if id
      zone.triggers_changed?.should be_true
      zone.save

      trigs = cs.triggers.to_a
      trigs.size.should eq 1
      trigs.first.zone_id.should eq zone.id

      # Reload the relationships
      zone = Zone.find!(zone.id.as(String))

      zone.trigger_instances.to_a.size.should eq 1
      zone.triggers = [] of String
      zone.save

      zone = Zone.find!(zone.id.as(String))
      zone.trigger_instances.to_a.size.should eq 0
      {cs, zone, trigger}.each &.destroy
    end

    describe "sign layout" do
      it "defaults to a single display" do
        zone = Generator.zone
        zone.sign_layout.should be_nil
        zone.sign_display_count.should eq 1
        zone.valid?.should be_true
      end

      it "counts the displays in a layout" do
        zone = Generator.zone
        zone.sign_layout = "11\n11"
        zone.valid?.should be_true
        zone.sign_display_count.should eq 4

        zone.sign_layout = "111\n010\n111"
        zone.valid?.should be_true
        zone.sign_display_count.should eq 7
      end

      it "normalises line endings and surrounding whitespace" do
        zone = Generator.zone
        zone.sign_layout = "\n 11\r\n10\r\n"
        zone.valid?.should be_true
        zone.sign_layout.should eq "11\n10"
      end

      it "treats a blank layout as unset" do
        zone = Generator.zone
        zone.sign_layout = " \n "
        zone.valid?.should be_true
        zone.sign_layout.should be_nil
        zone.sign_display_count.should eq 1
      end

      {
        "invalid characters" => "12\n11",
        "markup"             => "<script>1</script>",
        "inner whitespace"   => "1 1\n111",
        "empty rows"         => "11\n\n11",
        "ragged rows"        => "111\n11",
        "no displays"        => "00\n00",
        "too many columns"   => "1" * (Zone::SIGN_LAYOUT_MAX_DIMENSION + 1),
        "too many rows"      => (["1"] * (Zone::SIGN_LAYOUT_MAX_DIMENSION + 1)).join('\n'),
      }.each do |description, layout|
        it "rejects #{description}" do
          zone = Generator.zone
          zone.sign_layout = layout
          zone.valid?.should be_false
          zone.errors.map(&.field).should eq [:sign_layout]
        end
      end

      it "accepts the maximum dimensions" do
        zone = Generator.zone
        row = "1" * Zone::SIGN_LAYOUT_MAX_DIMENSION
        zone.sign_layout = ([row] * Zone::SIGN_LAYOUT_MAX_DIMENSION).join('\n')
        zone.valid?.should be_true
      end

      it "persists the layout" do
        zone = Generator.zone
        zone.sign_layout = "111\n010\n111"
        zone.save!
        Zone.find!(zone.id.as(String)).sign_layout.should eq "111\n010\n111"
        zone.destroy
      end

      it "rejects shrinking the layout below a synchronised display's index" do
        zone = Generator.zone
        zone.sign_layout = "11\n11"
        zone.save!

        sys = Generator.control_system
        sys.sign_sync_zone = zone
        sys.sign_sync_index = 3
        sys.save!

        zone.sign_layout = "11\n10"
        zone.valid?.should be_false
        zone.errors.map(&.field).should eq [:sign_layout]

        zone.sign_layout = nil
        zone.valid?.should be_false

        # growing or keeping enough displays is fine
        zone.sign_layout = "111\n101"
        zone.valid?.should be_true
        zone.save!

        sys.destroy
        zone.destroy
      end
    end

    describe "queries" do
      it ".with_tag" do
        zones = (0..5).map do |n|
          zone = Generator.zone
          zone.tags = (0..n).map(&.to_s).to_set
          zone.save!
        end

        Zone.with_tag("0").to_a.compact_map(&.id).sort!.should eq zones.compact_map(&.id).sort!
        Zone.with_tag("3").to_a.compact_map(&.id).sort!.should eq zones[3..].compact_map(&.id).sort!

        zones.each &.destroy
      end
    end
  end
end
