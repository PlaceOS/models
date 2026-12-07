require "./helper"

module PlaceOS::Model
  describe ControlSystem do
    test_round_trip(ControlSystem)

    it "saves a control system" do
      cs = Generator.control_system
      begin
        cs.save!
      rescue e : PgORM::Error::RecordInvalid
        inspect_error(e)
        raise e
      end

      cs.should_not be_nil
      id = cs.id
      id.should start_with "sys-" if id
      cs.persisted?.should be_true
    end

    it "no duplicate control system names" do
      expect_raises(PgORM::Error::RecordInvalid) do
        name = RANDOM.base64(10)
        cs1 = ControlSystem.new(
          name: name,
        )
        cs1.save!
        cs2 = ControlSystem.new(
          name: name,
        )
        cs2.save!
      end
    end

    it "removes modules with only self as parent on destroy" do
      control_system = Generator.control_system
      control_system.save!

      driver = Generator.driver(role: Driver::Role::Logic)
      mod = Generator.module(driver: driver, control_system: control_system).save!
      mod.control_system!.modules.should contain(mod.id)

      control_system = ControlSystem.find!(control_system.id.as(String))
      control_system.destroy

      Module.find?(mod.id.as(String)).should be_nil
      driver.destroy
    end

    it "removes modules only when there is a single instance of it remaining" do
      device_driver = Generator.driver(role: Driver::Role::Device)
      device_mod2 = Generator.module(driver: device_driver).save!
      device_mod = Generator.module(driver: device_driver).save!

      control_system = Generator.control_system
      control_system.modules = [device_mod.id.as(String), device_mod2.id.as(String)]
      control_system.save!

      driver = Generator.driver(role: Driver::Role::Logic)
      mod = Generator.module(driver: driver, control_system: control_system).save!
      control_system = mod.control_system!
      control_system.modules.should contain(mod.id)
      control_system.modules.size.should eq 3

      control_system2 = Generator.control_system
      control_system2.modules = [device_mod2.id.as(String)]
      control_system2.save!

      control_system = ControlSystem.find!(control_system.id.as(String))
      control_system.destroy

      Module.find?(mod.id.as(String)).should be_nil
      Module.find?(device_mod.id.as(String)).should be_nil
      Module.find!(device_mod2.id.as(String)).id.should eq device_mod2.id
      device_driver.destroy
      driver.destroy
    end

    describe "generation of json data" do
      it "#module_data" do
        cs = Generator.control_system.save!
        modules = [Driver::Role::Logic, Driver::Role::SSH, Driver::Role::Device].map do |role|
          driver = Generator.driver(role: role)
          Generator.module(driver: driver, control_system: cs).save!
        end

        driver_names = modules.compact_map(&.driver.try &.name).sort!

        module_ids = modules.compact_map(&.id)
        cs.modules = module_ids

        data = cs.module_data
        module_anys = data.map do |d|
          any = JSON.parse(d).as_h
          any.merge({"driver" => any["driver"].as_h})
        end

        data_driver_names = module_anys.map(&.["driver"]["name"].to_s).sort!
        data_driver_names.should eq driver_names

        ids = module_anys.map &.["id"].to_s
        ids.sort.should eq module_ids.sort
      end

      it "#zone_data" do
        cs = Generator.control_system.save!
        zones = Array(Zone).new(3) { Generator.zone.save! }
        zone_ids = zones.compact_map(&.id)
        cs.zones = zone_ids

        data = cs.zone_data
        data.size.should eq 3

        ids = data.map { |d| JSON.parse(d).as_h["id"].to_s }
        ids.sort.should eq zone_ids.sort
      end

      it "#space_config" do
        cs = Generator.control_system.save!
        space_config = {} of String => (String | Int32 | Int64 | Float64 | Bool | Nil)
        space_config["enabled"] = false
        space_config["allow_recurrence_bookings"] = "disabled"
        space_config["threshold"] = 0.25
        space_config["temp"] = 50
        space_config["i64"] = 20_i64
        space_config["none"] = nil
        cs.space_config = JSON.parse(space_config.to_json).as_h
        cs.save

        cs.space_config["enabled"].should be_false
        cs.space_config["allow_recurrence_bookings"].should eq("disabled")
        cs.space_config["threshold"].should eq 0.25
      end
    end

    describe "validation" do
      it "rejects invalid support URI" do
        sys = Generator.control_system
        sys.support_url = "string"
        sys.valid?.should be_false
      end

      it "rejects module_ids that don't exist" do
        control_system = Generator.control_system
        control_system.save!

        driver = Generator.driver(role: Driver::Role::Logic)
        mod = Generator.module(driver: driver, control_system: control_system).save!
        control_system = mod.control_system!
        control_system.modules.should contain(mod.id)

        control_system.modules += ["mod-no-exist", "mod-breaking"]
        control_system.modules.size.should eq 3
        control_system.save!
        control_system.modules.size.should eq 1
        control_system.modules.should contain(mod.id)

        control_system = ControlSystem.find!(control_system.id.as(String))
        control_system.destroy

        Module.find?(mod.id.as(String)).should be_nil
        driver.destroy
      end
    end

    describe "video wall sync" do
      it "is valid without a sync zone" do
        sys = Generator.control_system
        sys.sign_sync_zone_id.should be_nil
        sys.sign_sync_index.should eq 0
        sys.valid?.should be_true
      end

      it "rejects a negative sign_sync_index" do
        sys = Generator.control_system
        sys.sign_sync_index = -1
        sys.valid?.should be_false
        sys.errors.map(&.field).should eq [:sign_sync_index]
      end

      it "treats a blank sign_sync_zone_id as unset" do
        sys = Generator.control_system
        sys.sign_sync_zone_id = ""
        sys.valid?.should be_true
        sys.sign_sync_zone_id.should be_nil
      end

      it "rejects a sync zone that does not exist" do
        sys = Generator.control_system
        sys.sign_sync_zone_id = "zone-does-not-exist"
        sys.valid?.should be_false
        sys.errors.map(&.field).should eq [:sign_sync_zone_id]
      end

      it "treats a zone without a layout as a single display" do
        zone = Generator.zone.save!
        sys = Generator.control_system
        sys.sign_sync_zone = zone
        sys.sign_sync_index = 0
        sys.valid?.should be_true

        sys.sign_sync_index = 1
        sys.valid?.should be_false
        sys.errors.map(&.field).should eq [:sign_sync_index]
        zone.destroy
      end

      it "accepts every display index in the layout and rejects the next" do
        zone = Generator.zone
        zone.sign_layout = "111\n010\n111"
        zone.save!

        sys = Generator.control_system
        sys.sign_sync_zone = zone
        (0...7).each do |index|
          sys.sign_sync_index = index
          sys.valid?.should be_true
        end

        sys.sign_sync_index = 7
        sys.valid?.should be_false
        sys.errors.map(&.field).should eq [:sign_sync_index]
        zone.destroy
      end

      it "persists the sync zone and index" do
        zone = Generator.zone
        zone.sign_layout = "11\n11"
        zone.save!

        sys = Generator.control_system
        sys.sign_sync_zone = zone
        sys.sign_sync_index = 3
        sys.save!

        found = ControlSystem.find!(sys.id.as(String))
        found.sign_sync_zone_id.should eq zone.id
        found.sign_sync_index.should eq 3
        found.sign_sync_zone.try(&.id).should eq zone.id
        found.sign_sync_zone!.sign_display_count.should eq 4

        sys.destroy
        zone.destroy
      end

      it "serialises the sync fields" do
        zone = Generator.zone.save!
        sys = Generator.control_system
        sys.sign_sync_zone = zone
        json = JSON.parse(sys.to_json)
        json["sign_sync_zone_id"].should eq zone.id
        json["sign_sync_index"].should eq 0
        zone.destroy
      end

      it "clears the sync zone when the zone is destroyed" do
        zone = Generator.zone
        zone.sign_layout = "11"
        zone.save!

        sys = Generator.control_system
        sys.sign_sync_zone = zone
        sys.sign_sync_index = 1
        sys.save!

        zone.destroy
        found = ControlSystem.find!(sys.id.as(String))
        found.sign_sync_zone_id.should be_nil
        found.valid?.should be_true
        sys.destroy
      end

      it "enforces a non-negative index in the database" do
        sys = Generator.control_system.save!
        expect_raises(Exception, /sys_sign_sync_index_check/) do
          ::PgORM::Database.exec_sql("UPDATE sys SET sign_sync_index = -1 WHERE id = $1", sys.id)
        end
        sys.destroy
      end
    end

    describe "sign dimensions" do
      it "is valid with neither dimension set" do
        sys = Generator.control_system
        sys.valid?.should be_true
        sys.orientation.should eq Playlist::Orientation::Unspecified
      end

      it "rejects only sign_height being set" do
        sys = Generator.control_system
        sys.sign_height = 1920
        sys.valid?.should be_false
        sys.errors.map(&.field).should eq [:sign_width]
      end

      it "rejects only sign_width being set" do
        sys = Generator.control_system
        sys.sign_width = 1080
        sys.valid?.should be_false
        sys.errors.map(&.field).should eq [:sign_height]
      end

      it "rejects non-positive dimensions" do
        sys = Generator.control_system
        sys.sign_height = 0
        sys.sign_width = -5
        sys.valid?.should be_false
        sys.errors.map(&.field).should eq [:sign_height, :sign_width]
        sys.orientation.should eq Playlist::Orientation::Unspecified
      end

      it "derives portrait orientation" do
        sys = Generator.control_system
        sys.sign_height = 1920
        sys.sign_width = 1080
        sys.valid?.should be_true
        sys.orientation.should eq Playlist::Orientation::Portrait
      end

      it "derives landscape orientation" do
        sys = Generator.control_system
        sys.sign_height = 1080
        sys.sign_width = 1920
        sys.valid?.should be_true
        sys.orientation.should eq Playlist::Orientation::Landscape
      end

      it "derives square orientation" do
        sys = Generator.control_system
        sys.sign_height = 1080
        sys.sign_width = 1080
        sys.valid?.should be_true
        sys.orientation.should eq Playlist::Orientation::Square
      end

      it "overrides an explicitly set orientation that conflicts with the dimensions" do
        sys = Generator.control_system
        sys.orientation = Playlist::Orientation::Landscape
        sys.sign_height = 1920
        sys.sign_width = 1080
        sys.valid?.should be_true
        sys.orientation.should eq Playlist::Orientation::Portrait
      end

      it "leaves orientation untouched when dimensions are cleared" do
        sys = Generator.control_system
        sys.sign_height = 1920
        sys.sign_width = 1080
        sys.save!
        sys.orientation.should eq Playlist::Orientation::Portrait

        sys.sign_height = nil
        sys.sign_width = nil
        sys.save!
        sys.orientation.should eq Playlist::Orientation::Portrait
      end

      it "persists dimensions and derived orientation" do
        sys = Generator.control_system
        sys.sign_height = 1080
        sys.sign_width = 1920
        sys.save!

        found = ControlSystem.find!(sys.id.as(String))
        found.sign_height.should eq 1080
        found.sign_width.should eq 1920
        found.orientation.should eq Playlist::Orientation::Landscape
        found.destroy
      end

      it "persists nil dimensions" do
        sys = Generator.control_system
        sys.save!

        found = ControlSystem.find!(sys.id.as(String))
        found.sign_height.should be_nil
        found.sign_width.should be_nil
        found.destroy
      end
    end

    describe "add_module" do
      it "adds a module if not already present" do
        control_system = Generator.control_system
        control_system.save!

        control_system_id = control_system.id.as(String)

        driver = Generator.driver(role: Driver::Role::SSH).save!
        mod = Generator.module(driver: driver).save!
        module_id = mod.id.as(String)

        version = control_system.version
        control_system.add_module(module_id)

        cs = ControlSystem.find!(control_system_id)
        cs.modules.should contain module_id
        cs.version.should eq(version + 1)

        {control_system, driver, mod}.each &.destroy
      end
    end

    describe "camera_feeds" do
      it "restores feeds from a legacy delete snapshot" do
        control_system = Generator.control_system.save!
        id = control_system.id.as(String)
        front = "https://camera.placeos.com/front"
        rear = "https://camera.placeos.com/rear"
        urls = [front, rear, front]
        snapshot = JSON.parse(control_system.attributes_json)
        snapshot.as_h.delete("camera_feeds")
        snapshot.as_h["camera_snapshot_urls"] = JSON.parse(urls.to_json)
        control_system.delete
        History.record_change(resource_type: ControlSystem.table_name, resource_id: id, action: "delete", snapshot: snapshot)

        restored = ControlSystem.undelete(id)
        restored.reload!
        restored.camera_feeds.should eq urls.map { |url| ControlSystem::CameraFeed.new(name: "", url: url) }
      ensure
        restored.try &.delete
      end

      it "uses the canonical field when a trusted payload contains both shapes" do
        control_system = ControlSystem.from_trusted_json(%({"camera_feeds":[],"camera_snapshot_urls":["https://camera.placeos.com/front"]}))
        control_system.camera_feeds.should be_empty
        control_system.legacy_camera_snapshot_urls.should be_nil
        control_system.changed?.should be_false
      end

      it "saves feeds with blank names and updates them from JSON" do
        control_system = Generator.control_system
        signed_url = "https://camera.placeos.com/front?token=a%2Fb&view=2"
        unnamed = ControlSystem::CameraFeed.new(name: "", url: signed_url)
        rear = ControlSystem::CameraFeed.new(name: "Rear", url: "https://camera.placeos.com/rear")
        control_system.camera_feeds = [unnamed, rear]
        control_system.save!
        control_system.reload!
        control_system.camera_feeds.should eq [unnamed, rear]

        control_system.assign_attributes_from_json({
          camera_feeds: [
            {name: "Rear", url: rear.url},
            {name: "<b>Front</b>", url: signed_url},
          ],
        }.to_json)
        control_system.save!
        control_system.reload!
        control_system.camera_feeds.should eq [
          rear,
          ControlSystem::CameraFeed.new(name: "Front", url: signed_url),
        ]

        control_system.assign_attributes_from_json(%({"camera_feeds":[]}))
        control_system.save!
        control_system.reload!
        control_system.camera_feeds.should be_empty
      ensure
        control_system.try &.destroy
      end

      it "drops feeds with blank URLs on save" do
        control_system = Generator.control_system
        valid_feed = ControlSystem::CameraFeed.new(name: "", url: "https://camera.placeos.com/front")
        control_system.camera_feeds = [
          ControlSystem::CameraFeed.new(name: "Empty", url: ""),
          ControlSystem::CameraFeed.new(name: "Whitespace", url: "  \t"),
          valid_feed,
        ]
        control_system.save!
        control_system.reload!
        control_system.camera_feeds.should eq [valid_feed]
      ensure
        control_system.try &.destroy
      end

      it "rejects invalid URLs without changing the saved feeds" do
        control_system = Generator.control_system
        valid_feed = ControlSystem::CameraFeed.new(name: "Front", url: "https://camera.placeos.com/front")
        control_system.camera_feeds = [valid_feed]
        control_system.save!

        control_system.camera_feeds = [ControlSystem::CameraFeed.new(name: "Rear", url: "/rear")]
        expect_raises(PgORM::Error::RecordInvalid) { control_system.save! }
        control_system.errors.map(&.field).should contain :camera_feeds
        control_system.reload!
        control_system.camera_feeds.should eq [valid_feed]
      ensure
        control_system.try &.destroy
      end
    end

    describe "url cleanup" do
      it "strips blank strings from images on save" do
        control_system = Generator.control_system
        control_system.images = ["", "https://placeos.com/image.png", "  "]
        control_system.save!
        control_system.reload!
        control_system.images.should eq(["https://placeos.com/image.png"])

        control_system.images = ["", ""]
        control_system.save!
        control_system.reload!
        control_system.images.should eq([] of String)

        control_system.destroy
      end

      it "nils blank single url fields on save" do
        control_system = Generator.control_system
        control_system.support_url = "  "
        control_system.timetable_url = ""
        control_system.camera_url = "\t"
        control_system.room_booking_url = "   "
        control_system.save!
        control_system.reload!
        control_system.support_url.should eq("")
        control_system.timetable_url.should be_nil
        control_system.camera_url.should be_nil
        control_system.room_booking_url.should be_nil

        control_system.destroy
      end

      it "preserves valid urls" do
        control_system = Generator.control_system
        control_system.support_url = "https://support.placeos.com/"
        control_system.timetable_url = "https://timetable.placeos.com/"
        control_system.camera_url = "https://camera.placeos.com/"
        control_system.room_booking_url = "https://booking.placeos.com/"
        control_system.save!
        control_system.reload!
        control_system.support_url.should eq("https://support.placeos.com/")
        control_system.timetable_url.should eq("https://timetable.placeos.com/")
        control_system.camera_url.should eq("https://camera.placeos.com/")
        control_system.room_booking_url.should eq("https://booking.placeos.com/")

        control_system.destroy
      end
    end

    describe "remove_module" do
      it "removes a module if present" do
        control_system = Generator.control_system
        control_system.save!

        control_system_id = control_system.id.as(String)

        driver = Generator.driver(role: Driver::Role::SSH)
        mod = Generator.module(driver: driver).save!
        module_id = mod.id.as(String)

        control_system.modules = [module_id]
        control_system.save

        cs = ControlSystem.find!(control_system_id)

        version = cs.version

        cs.modules.should contain module_id

        control_system.remove_module(module_id)
        control_system.save!

        cs = ControlSystem.find!(control_system_id)
        cs.modules.should_not contain module_id
        cs.version.should eq(version + 1)

        {control_system, driver, mod}.each &.destroy
      end

      it "deletes module if no longer referenced" do
        control_system = Generator.control_system
        control_system.save!

        control_system_id = control_system.id.as(String)

        driver = Generator.driver(role: Driver::Role::SSH)
        mod = Generator.module(driver: driver).save!
        module_id = mod.id.as(String)

        control_system.modules = [module_id]
        control_system.save!

        cs = ControlSystem.find!(control_system_id)

        version = cs.version

        cs.modules.should contain module_id

        control_system.remove_module(module_id)

        cs = ControlSystem.find!(control_system_id)
        cs.modules.should_not contain module_id
        cs.version.should eq(version + 1)

        Module.exists?(module_id).should be_false

        {control_system, driver, mod}.each &.destroy
      end
    end

    it "should create triggers when added and removed from a zone" do
      begin
        zone2 = Generator.zone.save!

        cs = Generator.control_system
        zone2_id = zone2.id
        if zone2_id
          cs.zones = [zone2_id]
        end

        cs.save!

        trigger = Trigger.create!(name: "trigger test")
        zone = Generator.zone
        trigger_id = trigger.id
        if trigger_id
          zone.triggers = [trigger_id]
        end
        zone.save!
        zone_id = zone.id
      rescue e : PgORM::Error::RecordInvalid
        inspect_error(e)
        raise e
      end

      cs.triggers.to_a.size.should eq 0

      # Set zones on the ControlSystem
      cs.zones = [zone_id, zone2_id] if zone_id && zone2_id
      cs.save!
      cs_id = cs.id.as(String)

      cs = ControlSystem.find!(cs_id)
      cs.triggers.to_a.size.should eq 1
      cs.triggers.to_a[0].zone_id.should eq zone.id

      cs.zones = [zone2_id] if zone2_id
      cs.save!

      cs = ControlSystem.find!(cs_id)
      cs.triggers.to_a.size.should eq 0
      zone.trigger_instances.to_a.size.should eq 0

      {cs, zone, zone2, trigger}.each &.destroy
    end
  end
end
