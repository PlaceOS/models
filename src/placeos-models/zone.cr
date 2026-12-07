require "time"

require "./base/model"
require "./organisation_scoped_name"
require "./settings"
require "./utilities/settings_helper"
require "./utilities/metadata_helper"
require "./converter/time_location"
require "./playlist"
require "./history"

module PlaceOS::Model
  class Zone < ModelBase
    include PlaceOS::Model::Timestamps
    include Utilities::SettingsHelper
    include Utilities::MetadataHelper
    include Playlist::Checker

    table :zone

    include History::Tracked

    # Descriptive and signage fields do not change running driver configuration.
    changefeed_ignore_updates :name, :description, :display_name, :playlists,
      :images, :updated_at, database_columns: [:search_vector]

    attribute name : String, sanitize: :text, es_subfield: "keyword"
    attribute description : String = "", sanitize: :common
    attribute tags : Set(String) = -> { Set(String).new }, sanitize: :text

    # =============================
    # Additional top level metadata that is fairly common
    # =============================
    # Geo-location string (lat,long) or any other location
    attribute location : String?, sanitize: :text
    # For display on staff app
    attribute display_name : String?, sanitize: :text
    # Could be used as floor code
    attribute code : String?, sanitize: :text
    # Could be used as floor type
    attribute type : String?, sanitize: :text
    # Could be used as a desk count
    attribute count : Int32 = 0
    # Could be used as a people capacity
    attribute capacity : Int32 = 0
    # Map identifier, could be a URL or id
    attribute map_id : String?
    # Timezone
    attribute timezone : Time::Location?, converter: Time::Location::Converter, es_type: "text"
    # =============================

    attribute triggers : Array(String) = [] of String
    attribute images : Array(String) = [] of String
    attribute playlists : Array(String) = [] of String, es_type: "keyword"

    # a multi-line string representing a video wall display layout
    # where 1 represents a display and 0 empty space
    # i.e. "11\n11" is a 2x2 square video wall
    # "111\n010\n111" is a hour glass shaped video wall
    # a single display is assumed when nil
    attribute sign_layout : String? = nil

    # Largest number of rows or columns a sign_layout may have
    SIGN_LAYOUT_MAX_DIMENSION = 32

    # Number of displays in the sign_layout (a single display when unset)
    def sign_display_count : Int32
      sign_layout.try(&.count('1')) || 1
    end

    # PPT-526: the Organisation (customer organisation) that owns this zone.
    # Nullable while ownership backfill and query enforcement are phased in.
    attribute organisation_id : UUID?, es_type: "keyword", mass_assignment: false

    # The owning Organisation, when ownership has been assigned.
    def organisation : PlaceOS::Model::Organisation?
      self.organisation_id.try { |id| PlaceOS::Model::Organisation.find?(id) }
    end

    attribute place_id : String?

    # Association
    ###############################################################################################
    belongs_to Zone, foreign_key: "parent_id", association_name: "parent"

    has_many(
      child_class: Zone,
      collection_name: "children",
      foreign_key: "parent_id",
      dependent: :destroy
    )

    has_many(
      child_class: TriggerInstance,
      collection_name: "trigger_instances",
      foreign_key: "zone_id",
      dependent: :destroy,
    )

    # Metadata belonging to this zone
    has_many(
      child_class: Metadata,
      collection_name: "metadata_and_versions",
      foreign_key: "parent_id",
      dependent: :destroy
    )

    # Encrypted yaml settings
    has_many(
      child_class: Settings,
      collection_name: "settings_and_versions",
      foreign_key: "parent_id",
      dependent: :destroy
    )

    def root_zone_id : String
      raise "zone model not persisted and has no parent" unless persisted? || self.parent_id.presence
      return self.id.as(String) unless self.parent_id.presence

      query = %[
        WITH RECURSIVE zone_hierarchy AS (
            SELECT id, parent_id
            FROM zone
            WHERE id = $1

            UNION ALL
            SELECT z.id, z.parent_id
            FROM zone z
            INNER JOIN zone_hierarchy zh ON z.id = zh.parent_id
        )
        SELECT id
        FROM zone_hierarchy
        WHERE parent_id IS NULL OR parent_id = '';
      ]

      ::PgORM::Database.connection(&.query_one?(query, self.parent_id, &.read(String))).as(String)
    end

    def root_zone
      return self unless self.parent_id.presence
      Zone.find!(root_zone_id)
    end

    # Validation
    ###############################################################################################

    validates :name, presence: true
    include OrganisationScopedName
    ensure_unique_name_within_organisation

    # sign_layout must be a rectangular grid of 0s and 1s containing at least one display
    validate ->(this : Zone) {
      layout = this.sign_layout
      return if layout.nil?

      # Normalise line endings and surrounding whitespace, blank means a single display
      normalised = layout.gsub('\r', "").strip
      normalised = nil if normalised.empty?
      this.sign_layout = normalised unless normalised == layout
      return unless normalised

      rows = normalised.split('\n')
      unless rows.all?(&.matches?(/\A[01]+\z/))
        this.validation_error(:sign_layout, "must only contain rows of 0s and 1s")
        return
      end

      width = rows.first.size
      unless rows.all? { |row| row.size == width }
        this.validation_error(:sign_layout, "rows must all be the same length")
        return
      end

      if rows.size > SIGN_LAYOUT_MAX_DIMENSION || width > SIGN_LAYOUT_MAX_DIMENSION
        this.validation_error(:sign_layout, "must not exceed #{SIGN_LAYOUT_MAX_DIMENSION} rows or columns")
        return
      end

      this.validation_error(:sign_layout, "must contain at least one display") unless normalised.includes?('1')
    }

    # Shrinking a layout must not orphan the positions of synchronised displays
    validate ->(this : Zone) {
      return unless this.persisted? && this.sign_layout_changed? && this.errors.empty?
      displays = this.sign_display_count
      orphaned = ControlSystem.where("sign_sync_zone_id = ? AND sign_sync_index >= ?", this.id, displays).count
      return if orphaned.zero?
      this.validation_error(:sign_layout, "has #{displays} displays but #{orphaned} synchronised systems have a sign_sync_index outside the layout")
    }

    # Callbacks
    ###############################################################################################

    before_destroy :remove_array_references

    before_save :check_triggers

    after_save :update_triggers

    # Tables (other than `sys`) holding a `zones` text-array that references
    # zone ids. Rows are pruned in-place when this zone is destroyed.
    ZONE_ARRAY_REFERENCES = {"asset", "pending_mail"}

    # Prune this zone's id from every array column that references zones.
    # ControlSystems get special handling (a version bump so caches /
    # change-feeds invalidate); the remaining tables are updated in-place.
    protected def remove_array_references
      self.systems.try &.each do |cs|
        zones = cs.zones
        if zones
          cs.zones = zones.reject(self.id)

          version = cs.version
          cs.version = version + 1 if version

          cs.save!
        end
      end

      zone_id = self.id
      ZONE_ARRAY_REFERENCES.each do |table|
        ::PgORM::Database.exec_sql(<<-SQL, zone_id)
          UPDATE #{table}
          SET zones = array_remove(zones, $1)
          WHERE $1 = ANY(zones)
        SQL
      end
    end

    private property remove_triggers : Array(String) { [] of String }
    private property add_triggers : Array(String) { [] of String }
    private property? update_systems = false

    protected def check_triggers
      if triggers_changed?
        previous = self.triggers_was || [] of String
        current = self.triggers

        self.remove_triggers = previous - current
        self.add_triggers = current - previous

        self.update_systems = !remove_triggers.empty? || !add_triggers.empty?
      else
        self.update_systems = false
      end
    end

    protected def update_triggers
      return unless update_systems?

      # Remove TriggerInstances
      unless remove_triggers.empty?
        self.trigger_instances.each do |trig|
          trig.destroy if remove_triggers.includes?(trig.trigger_id)
        end
      end

      # Add TriggerInstances
      unless add_triggers.empty?
        self.systems.try &.each do |sys|
          add_triggers.each do |trig_id|
            inst = TriggerInstance.new(trigger_id: trig_id, zone_id: self.id)
            inst.control_system = sys
            inst.save
          end
        end
      end
    end

    # Queries
    ###########################################################################

    def settings_hierarchy : Array(Settings)
      settings
    end

    def self.with_tag(tag : String)
      Zone.where("$1 = Any(tags)", tag)
    end

    # TODO: Implement multiple element `contains` in crystal-rethinkdb
    # def self.with_tag(tags : Enumerable(String))
    #   Zone.raw_query do |q|
    #     q
    #       .table(PlaceOS::Model::Zone.table_name)
    #       .filter &.["tags"].contains(*tags)
    #   end
    # end

    # Find systems
    def systems
      ControlSystem.by_zone_id(self.id)
    end

    # Looks up the triggers attached to the zone
    def trigger_data : Array(Trigger)
      if self.triggers.empty?
        [] of Trigger
      else
        Trigger.find_all(self.triggers).to_a
      end
    end

    def self.with_playlists(ids : Enumerable(String))
      Zone.where("playlists @> #{Associations.format_list_for_postgres(ids)}")
    end
  end
end
