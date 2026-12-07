require "time"
require "uri"
require "future"

require "./converter/time_location"

require "./base/model"
require "./organisation_scoped_name"
require "./settings"
require "./email"
require "./utilities/settings_helper"
require "./utilities/metadata_helper"
require "./playlist"
require "./history"

module PlaceOS::Model
  class ControlSystem < ModelBase
    include PlaceOS::Model::Timestamps
    include Utilities::SettingsHelper
    include Utilities::MetadataHelper
    include Playlist::Checker

    table :sys

    include History::Tracked
    history_ignore :signage_last_seen, :playlist_item_id, :version, :installed_ui_devices, :camera_snapshot_urls

    attribute name : String, sanitize: :text, es_subfield: "keyword"
    attribute description : String = "", sanitize: :common

    # Room search meta-data
    # Building + Level are both filtered using zones
    attribute features : Set(String) = -> { Set(String).new }, sanitize: :text
    attribute email : Email?, converter: PlaceOS::Model::EmailConverter
    attribute bookable : Bool = false
    attribute public : Bool = false
    attribute display_name : String?, sanitize: :text
    attribute code : String?, sanitize: :text
    attribute type : String?, sanitize: :text
    attribute capacity : Int32 = 0
    attribute map_id : String?
    attribute approval : Bool = false

    # Array of URLs to images for a system
    attribute images : Array(String) = -> { [] of String }

    # Array of security group ids for room access
    attribute security_groups : Array(String) = -> { [] of String }

    # PPT-526: the Organisation (customer organisation) that owns this system.
    # Nullable while ownership backfill and query enforcement are phased in.
    attribute organisation_id : UUID?, es_type: "keyword", mass_assignment: false

    # The owning Organisation, when ownership has been assigned.
    def organisation : PlaceOS::Model::Organisation?
      self.organisation_id.try { |id| PlaceOS::Model::Organisation.find?(id) }
    end

    attribute timezone : Time::Location?, converter: Time::Location::Converter, es_type: "text"

    struct CameraFeed
      include JSON::Serializable
      include ActiveModel::Sanitizable

      getter name : String
      getter url : String

      def initialize(@name : String, @url : String)
      end

      def sanitize(policy : Symbol) : self
        self.class.new(ActiveModel::Sanitizer.sanitize(name, policy), url)
      end
    end

    # Provide fields for simplifying support
    attribute support_url : String = ""
    attribute timetable_url : String? # The timetable visualisation
    attribute camera_feeds : Array(CameraFeed) = -> { [] of CameraFeed },
      converter: PlaceOS::Model::DBArrConverter(PlaceOS::Model::ControlSystem::CameraFeed),
      sanitize: :text
    attribute legacy_camera_snapshot_urls : Array(String)? = nil, persistence: false,
      show: true, json_key: "camera_snapshot_urls", ignore_serialize: true
    attribute camera_url : String? # admin control

    # if not bookable via google / O365 calendaring systems
    attribute room_booking_url : String?

    attribute version : Int32 = 0

    # The number of UI devices that are always available in the room
    # i.e. the number of iPads mounted on the wall
    attribute installed_ui_devices : Int32 = 0

    # IDs of associated models
    attribute zones : Array(String) = [] of String, es_type: "keyword"
    attribute modules : Array(String) = [] of String, es_type: "keyword"

    # Systems as digital signage displays
    # playlists can be assigned directly to displays or to zones
    # playlists in zones will only be loaded if they have matching orientations
    attribute orientation : Playlist::Orientation = Playlist::Orientation::Unspecified, converter: PlaceOS::Model::PGEnumConverter(PlaceOS::Model::Playlist::Orientation)
    # Physical dimensions of the sign, orientation is derived from these when set
    attribute sign_height : Int32? = nil
    attribute sign_width : Int32? = nil
    attribute playlists : Array(String) = [] of String, es_type: "keyword"
    attribute signage : Bool = false

    # Optional video wall: displays sharing a sign_sync_zone synchronise playback.
    # The zone's `sign_layout` describes the wall, see `Zone#sign_display_count`.
    belongs_to Zone, foreign_key: "sign_sync_zone_id", association_name: "sign_sync_zone"

    # This display's position in the sign_sync_zone's `sign_layout`: the zero-based
    # index of its `1`, counting left to right, top to bottom.
    attribute sign_sync_index : Int32 = 0

    attribute signage_last_seen : Time = -> { 5.hours.ago }, converter: PlaceOS::Model::Timestamps::EpochConverter, type: "integer", format: "Int64", mass_assignment: false
    belongs_to Playlist::Item, foreign_key: "playlist_item_id"

    # Telemetry and descriptive metadata do not require running drivers to reload.
    # ORM saves advance updated_at; PostgreSQL also regenerates search_vector.
    changefeed_ignore_updates :signage_last_seen, :playlist_item_id,
      :name, :description, :version, :playlists, :orientation, :sign_height, :sign_width,
      :sign_sync_zone_id, :sign_sync_index,
      :updated_at,
      database_columns: [:search_vector]

    attribute space_config : Hash(String, JSON::Any) = {} of String => JSON::Any

    # Extend ActiveModel's generated initializer for legacy delete snapshots.
    macro finished
      def after_initialize(trusted : Bool)
        previous_def
        return unless trusted && (urls = legacy_camera_snapshot_urls)

        unless camera_feeds_present?
          self.camera_feeds = urls.map { |url| CameraFeed.new(name: "", url: url) }
        end
        self.legacy_camera_snapshot_urls = nil
        clear_changes_information
      end
    end

    def update_last_seen_time(item_id : String? = nil)
      system_id = self.id.as(String)

      ::PgORM::Database.connection do |db|
        db.exec(<<-SQL, args: [system_id, item_id])
          UPDATE sys
          SET
            signage_last_seen = now(),
            playlist_item_id  = NULLIF($2, '')
          WHERE id = $1;
        SQL
      end
    end

    # Associations
    ###############################################################################################

    # Encrypted yaml settings, with metadata
    has_many(
      child_class: Settings,
      collection_name: "settings_and_versions",
      foreign_key: "parent_id",
      dependent: :destroy
    )

    # Metadata belonging to this control_system
    has_many(
      child_class: Metadata,
      collection_name: "metadata_and_versions",
      foreign_key: "parent_id",
      dependent: :destroy
    )

    # Single System triggers
    has_many(
      child_class: Trigger,
      dependent: :destroy,
      collection_name: :system_triggers,
      foreign_key: "control_system_id"
    )

    # Validation
    ###############################################################################################

    # Zones and settings are only required for confident coding
    validates :name, presence: true

    include OrganisationScopedName
    ensure_unique_name_within_organisation

    # Validate URIs
    validate ->(this : ControlSystem) {
      this.camera_feeds.each do |feed|
        snap_url = feed.url
        next if snap_url.blank?
        if !Validation.valid_uri?(snap_url)
          this.validation_error(:camera_feeds, "contains an invalid URI")
          break
        end
      end

      return if this.support_url.blank?
      this.validation_error(:support_url, "is an invalid URI") unless Validation.valid_uri?(this.support_url)
    }

    # Sign dimensions must be set together, orientation is derived from them
    validate ->(this : ControlSystem) {
      height = this.sign_height
      width = this.sign_width
      return if height.nil? && width.nil?

      if height.nil?
        this.validation_error(:sign_height, "must be set when sign_width is set")
        return
      end
      if width.nil?
        this.validation_error(:sign_width, "must be set when sign_height is set")
        return
      end

      this.validation_error(:sign_height, "must be greater than 0") unless height > 0
      this.validation_error(:sign_width, "must be greater than 0") unless width > 0
      return unless height > 0 && width > 0

      orientation = if height > width
                      Playlist::Orientation::Portrait
                    elsif width > height
                      Playlist::Orientation::Landscape
                    else
                      Playlist::Orientation::Square
                    end
      this.orientation = orientation unless this.orientation == orientation
    }

    # Video wall position must exist in the sync zone's layout
    validate ->(this : ControlSystem) {
      this.sign_sync_zone_id = nil if this.sign_sync_zone_id.try(&.blank?)

      index = this.sign_sync_index
      if index < 0
        this.validation_error(:sign_sync_index, "must be 0 or greater")
        return
      end

      zone_id = this.sign_sync_zone_id
      return unless zone_id
      return unless this.sign_sync_zone_id_changed? || this.sign_sync_index_changed?

      unless zone = Zone.find?(zone_id)
        this.validation_error(:sign_sync_zone_id, "does not exist")
        return
      end

      displays = zone.sign_display_count
      this.validation_error(:sign_sync_index, "must be less than #{displays}, the number of displays in the sign_sync_zone layout") unless index < displays
    }

    before_save :clean_urls

    def clean_urls
      # Strip blank entries from array URL fields
      cleaned_camera_feeds = self.camera_feeds.reject(&.url.blank?)
      if cleaned_camera_feeds.size != self.camera_feeds.size
        self.camera_feeds = cleaned_camera_feeds
      end

      cleaned_images = self.images.reject(&.blank?)
      if cleaned_images.size != self.images.size
        self.images = cleaned_images
      end

      # Blank single URL fields to their empty/nil defaults
      self.support_url = "" if self.support_url.blank?
      self.timetable_url = nil if self.timetable_url.try(&.blank?)
      self.camera_url = nil if self.camera_url.try(&.blank?)
      self.room_booking_url = nil if self.room_booking_url.try(&.blank?)
    end

    # Queries
    ###############################################################################################

    def self.by_zone_id(id)
      ControlSystem.where("$1 = Any(zones)", id)
    end

    @[Deprecated("Use `by_zone_id`")]
    def self.in_zone(id)
      self.by_zone_id(id)
    end

    def self.by_module_id(id)
      ControlSystem.where("$1 = Any(modules)", id)
    end

    @[Deprecated("Use `by_module_id`")]
    def self.using_module(id)
      self.by_module_id(id)
    end

    # Obtains the control system's modules as json
    # FIXME: Dreadfully needs optimisation, i.e. subset serialisation
    def module_data
      Module.find_all(self.modules).to_a.map do |mod|
        # Pick off driver name, and module_name from associated driver
        driver_data = mod.driver.try do |driver|
          {
            :driver => {
              name:        driver.name,
              module_name: driver.module_name,
            },
          }
        end

        if driver_data
          JSON.parse(mod.to_json).as_h.merge(driver_data).to_json
        else
          mod.to_json
        end
      end
    end

    # Obtains the control system's zones as json
    def zone_data
      Zone.find_all(self.zones).to_a.map(&.to_json)
    end

    # Triggers
    def triggers
      TriggerInstance.for(self.id)
    end

    # Collect Settings ordered by hierarchy
    #
    # Control System < Zone/n < Zone/(n-1) < ... < Zone/0
    def settings_hierarchy : Array(Settings)
      # Start with Control System Settings
      hierarchy = settings

      # Zone Settings
      zone_models = Model::Zone.find_all(self.zones).to_a
      # Merge by highest associated zone
      self.zones.reverse_each do |zone_id|
        next if (zone = zone_models.find &.id.==(zone_id)).nil?

        begin
          hierarchy.concat(zone.settings)
        rescue error
          Log.warn(exception: error) { "failed to merge zone #{zone_id} settings" }
        end
      end

      hierarchy.compact
    end

    # Callbacks
    ###############################################################################################

    before_destroy :cleanup_modules

    before_save :check_zones

    before_save :check_modules

    after_save :update_triggers

    # Internal modules
    private IGNORED_MODULES = ["__Triggers__"]

    # Remove Modules not associated with any other systems
    # NOTE: Includes compulsory associated Logic Modules
    def cleanup_modules
      return if self.modules.empty?

      modules_with_single_occurrence.map do |m|
        future { m.destroy }
      end.each(&.get)
    end

    def modules_with_single_occurrence : Array(Module)
      Module.where(%[
        id IN (
        SELECT module
        FROM (
            SELECT UNNEST(modules) AS module
            FROM sys
        ) AS module_list
        WHERE module IN ('#{self.modules.join("', '")}')
        GROUP BY module
        HAVING COUNT(*) = 1)
      ]).to_a
    end

    # ensure all the modules are valid and exist
    def check_modules
      sql_query = %[
        WITH input_ids AS (
          SELECT unnest(#{Associations.format_list_for_postgres(self.modules)}) AS id
        )

        SELECT ARRAY_AGG(input_ids.id)
        FROM input_ids
        LEFT JOIN mod ON input_ids.id = mod.id
        WHERE mod.id IS NULL;
      ]

      remove_mods = ::PgORM::Database.connection do |conn|
        conn.query_one(sql_query, &.read(Array(String)?))
      end

      if remove_mods && !remove_mods.empty?
        self.modules = self.modules - remove_mods
      end
    end

    private getter remove_zones : Array(String) { [] of String }
    private getter add_zones : Array(String) { [] of String }

    private property? update_triggers = false

    # Update the zones on the model
    protected def check_zones
      if self.zones_changed?
        previous = self.zones_was || [] of String
        current = self.zones

        @remove_zones = previous - current
        @add_zones = current - previous

        self.update_triggers = !remove_zones.empty? || !add_zones.empty?
      else
        self.update_triggers = false
      end
    end

    # Updates triggers after save
    #
    # - Destroy `Trigger`s from removed zones
    # - Adds `TriggerInstance`s to added zones
    protected def update_triggers
      return unless update_triggers?

      unless remove_zones.empty?
        trigger_models = self.triggers.to_a

        # Remove ControlSystem's triggers associated with the removed zone
        Zone.find_all(remove_zones).each do |zone|
          # Destroy the associated triggers
          zone.triggers.each do |trig_id|
            trigger_models.each do |trigger_model|
              # Ensure trigger is for the removed zone
              if trigger_model.trigger_id == trig_id && trigger_model.zone_id == zone.id
                trigger_model.destroy
              end
            end
          end
        end
      end

      # Add trigger instances to zones
      Zone.find_all(add_zones).each do |zone|
        zone.triggers.each do |trig_id|
          inst = TriggerInstance.new(trigger_id: trig_id, zone_id: zone.id)
          inst.control_system = self
          inst.save
        end
      end
    end

    # Module Management
    ###############################################################################################

    # Removes the module from the system and deletes it if not used elsewhere
    #
    def add_module(module_id : String)
      if !self.modules.includes?(module_id) && ControlSystem.add_module(id.as(String), module_id)
        self.modules << module_id
        self.version = ControlSystem.find(id).version
      end
    end

    def self.add_module(control_system_id : String, module_id : String)
      response = ::PgORM::Database.connection do |db|
        db.exec(<<-SQL, control_system_id, [module_id])
          update #{ControlSystem.table_name} set modules = modules || $2, version = version + 1 where id = $1
        SQL
      end

      response.rows_affected > 0
    end

    # Removes the module from the system and deletes it if not used elsewhere
    #
    def remove_module(module_id : String)
      mod = Module.find?(module_id)
      if self.modules.includes?(module_id) && ControlSystem.remove_module(id.as(String), module_id)
        self.modules_will_change!
        self.modules.delete(module_id)
        unless mod.nil?
          # Remove the module from the control system's features
          self.features_will_change!
          self.features.delete(mod.resolved_name)
          self.features.delete(mod.name)
        end
        self.version = ControlSystem.find(id).version
      end
    end

    def self.remove_module(control_system_id : String, module_id : String)
      response = ::PgORM::Database.connection do |db|
        db.exec(<<-SQL, control_system_id, [module_id])
          update #{ControlSystem.table_name} set modules=(select array(select unnest(modules) except select unnest($2::text[]))), version = version + 1 where id = $1
        SQL
      end

      return false unless response.rows_affected > 0

      # Keep if any other ControlSystem is using the module
      still_in_use = ControlSystem.by_module_id(module_id).any? do |sys|
        sys.id != control_system_id
      end

      Module.find?(module_id).try(&.destroy) unless still_in_use

      Log.debug do
        {
          message:           "module removed from system #{still_in_use ? "still in use" : "deleted as not in any other systems"}",
          module_id:         module_id,
          control_system_id: control_system_id,
        }
      end

      true
    end

    # Playlist management
    # ===================

    def playlists_last_updated(playlists : Hash(String, Array(String)) = all_playlists) : Time
      playlist_ids = playlists.values.flatten.uniq!
      if !playlist_ids.empty?
        play_updated_at = Playlist.where(id: playlist_ids).order(updated_at: :desc).limit(1).to_a.first?.try(&.updated_at)
        rev_updated_at = Playlist::Revision.where(playlist_id: playlist_ids, approved: true).order(updated_at: :desc).limit(1).to_a.first?.try(&.updated_at)
      end
      trig_updated_at = TriggerInstance
        .where(control_system_id: self.id.as(String))
        .where("cardinality(playlists) > ?", 0)
        .order(updated_at: :desc)
        .limit(1).to_a.first?.try(&.updated_at)

      [play_updated_at, rev_updated_at, trig_updated_at, self.updated_at].compact.max
    end

    def self.with_playlists(ids : Enumerable(String))
      ControlSystem.where("playlists @> #{Associations.format_list_for_postgres(ids)}")
    end

    def all_playlists : Hash(String, Array(String))
      # find all the zones and triggers with playlists configured
      # then construct a hash
      sys_id = self.id.as(String)
      sql_query = %[
        WITH settings AS (
          SELECT
            zones,
            orientation
          FROM sys
          WHERE id = $1
        ),
        all_playlists AS (
          -- unnest() in the SELECT is implicitly lateral
          SELECT
            z.id                          AS source_id,
            unnest(z.playlists)          AS playlist_id
          FROM zone z
          JOIN settings st
            ON z.id = ANY(st.zones)

          UNION ALL

          SELECT
            t.id,
            unnest(t.playlists)
          FROM trig t
          WHERE t.control_system_id = $1
        )
        SELECT
          ap.source_id,
          array_agg(ap.playlist_id ORDER BY ap.playlist_id) AS playlists
        FROM all_playlists ap
        JOIN settings st   ON TRUE
        JOIN playlists p    ON p.id = ap.playlist_id
        WHERE
            st.orientation = 'UNSPECIFIED'
          OR p.orientation  = st.orientation
          OR p.orientation  = 'UNSPECIFIED'
        GROUP BY ap.source_id;
      ]

      playlists = {
        sys_id => self.playlists,
      }
      ::PgORM::Database.connection do |conn|
        conn.query(sql_query, args: [sys_id]) do |rs|
          while rs.move_next
            playlists[rs.read(String)] = rs.read(Array(String))
          end
        end
      end

      playlists
    end
  end
end
