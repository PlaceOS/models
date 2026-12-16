require "CrystalEmail"
require "crypto/bcrypt/password"
require "digest/md5"
require "oauth2"
require "./base/model"
require "./api_key"
require "./metadata"
require "./email"
require "./utilities/metadata_helper"
require "./history"

module PlaceOS::Model
  class User < ModelBase
    include PlaceOS::Model::Timestamps
    include Utilities::MetadataHelper

    table :user
    Credentials.encrypted_fields "user"

    include History::Tracked
    history_ignore :email_digest, :login_count, :last_login, :logged_out_at, :expires_at, :expires
    history_redact :password_digest, :password, :access_token, :refresh_token

    # start_time: Start time of work hours. e.g. `7.5` being 7:30AM
    # end_time: End time of work hours. e.g. `18.5` being 6:30PM
    # location: Name of the location the work is being performed at
    struct WorktimeBlock
      include JSON::Serializable

      property start_time : Float64
      property end_time : Float64
      property location : String = ""
    end

    # day_of_week: Index of the day of the week. `0` being Sunday
    struct WorktimePreference
      include JSON::Serializable

      property day_of_week : Int32
      property blocks : Array(WorktimeBlock) = [] of WorktimeBlock
    end

    attribute name : String, sanitize: :text, es_subfield: "keyword"
    attribute nickname : String?, sanitize: :text
    attribute email : Email = Email.new(""), converter: PlaceOS::Model::EmailConverter, es_type: "text"
    attribute phone : String?, sanitize: :text
    attribute country : String?
    attribute image : String?
    attribute ui_theme : String? = "light"
    attribute misc : String?, sanitize: :common

    attribute login_name : String?, mass_assignment: false
    attribute staff_id : String?, mass_assignment: false
    attribute first_name : String?, sanitize: :text
    attribute last_name : String?, sanitize: :text
    attribute building : String?, sanitize: :text
    attribute department : String?, sanitize: :text
    attribute preferred_language : String?

    # Secrets are never serialised (they're still read, e.g. by changefeeds)
    attribute password_digest : String?, mass_assignment: false, ignore_serialize: true
    attribute email_digest : String?, mass_assignment: false
    attribute card_number : String?, mass_assignment: false

    attribute deleted : Bool = false, mass_assignment: false
    attribute groups : Array(String) = [] of String, mass_assignment: false

    attribute access_token : String?, mass_assignment: false, ignore_serialize: true
    attribute refresh_token : String?, mass_assignment: false, ignore_serialize: true
    attribute expires_at : Int64?, mass_assignment: false, ignore_serialize: true
    attribute expires : Bool = false, mass_assignment: false, ignore_serialize: true

    attribute password : String?, ignore_serialize: true

    attribute sys_admin : Bool = false, mass_assignment: false
    attribute support : Bool = false, mass_assignment: false
    attribute locatable : Bool = true

    attribute login_count : Int64 = 0, mass_assignment: false
    attribute last_login : Time? = nil, mass_assignment: false, converter: Time::EpochConverterOptional, type: "integer", format: "Int64"
    attribute logged_out_at : Time? = nil, mass_assignment: false, es_ignore: true

    attribute work_preferences : Array(WorktimePreference) = [] of WorktimePreference, converter: PlaceOS::Model::DBArrConverter(PlaceOS::Model::User::WorktimePreference)
    attribute work_overrides : Hash(String, WorktimePreference) = {} of String => WorktimePreference, converter: PlaceOS::Model::DBHashConverter(String, PlaceOS::Model::User::WorktimePreference)

    # Association
    ################################################################################################

    belongs_to Authority
    belongs_to Upload, foreign_key: :photo_upload_id

    has_many(
      child_class: UserAuthLookup,
      collection_name: "auth_lookups",
      foreign_key: "user_id",
      dependent: :destroy,
    )

    # Metadata belonging to this user
    has_many(
      child_class: Metadata,
      collection_name: "metadata_and_versions",
      foreign_key: "parent_id",
      dependent: :destroy
    )

    has_many(
      child_class: ApiKey,
      collection_name: "api_tokens",
      foreign_key: "user_id",
      dependent: :destroy
    )

    # Validation
    ###############################################################################################

    validates :authority_id, presence: true
    validates :email, presence: true

    validate ->(this : User) {
      this.validation_error(:email, "is an invalid email") unless this.email.valid?
      if lang = this.preferred_language
        # match ISO 639-x codes - 2 and 3 letters
        # the country code is optional and not validated as i8n libs will fallback to the base language
        this.validation_error(:preferred_language, "is an invalid preferred language") unless lang =~ /^[a-zA-Z]{2}[a-zA-Z]?(-[a-zA-Z]+)?$/
      end
    }

    # Ensure email is unique under the authority scope
    #
    ensure_unique :email_digest, scope: [:authority_id, :email_digest] do |authority_id, email_digest|
      {authority_id, email_digest}
    end

    ensure_unique :login_name, scope: [:authority_id]
    ensure_unique :staff_id, scope: [:authority_id]

    # Callbacks
    ###############################################################################################

    before_destroy :ensure_admin_remains
    before_destroy :cleanup_auth_tokens
    before_save :build_name
    before_save :write_email_fields

    # Prevent the system from entering a state with no admin
    protected def ensure_admin_remains
      return unless self.sys_admin

      # Serialise admin deletes, the lock is held until the destroy transaction completes
      ::PgORM::Database.with_connection &.exec("SELECT pg_advisory_xact_lock(hashtext('admin_destroy_lock'))")
      if User.where({sys_admin: true}).count == 1
        raise Model::Error.new("At least one admin must remain")
      end
    end

    # Deletes auth tokens for the `User`
    protected def cleanup_auth_tokens
      user_id = self.id

      begin
        ::PgORM::Database.exec_sql("delete from \"oauth_access_grants\" where resource_owner_id = $1", user_id)
      rescue error
        Log.warn(exception: error) { "failed to remove User<#{user_id}> auth grants" }
      end

      begin
        ::PgORM::Database.exec_sql("delete from \"oauth_access_tokens\" where resource_owner_id = $1", user_id)
      rescue error
        Log.warn(exception: error) { "failed to remove User<#{user_id}> auth token" }
      end
    end

    protected def build_name
      self.name = "#{self.first_name} #{self.last_name}" if self.first_name.presence
    end

    # Sets email_digest to allow user look up without leaking emails
    protected def write_email_fields
      self.email_digest = email.digest
    end

    # Queries
    ###############################################################################################

    def by_authority_id(auth_id : String)
      User.where(auth_id: auth_id)
    end

    def self.find_by_email(authority_id : String, email : PlaceOS::Model::Email | String)
      find_by_emails(authority_id, [email]).first?
    end

    def self.find_by_emails(authority_id : String, emails : Enumerable(String) | Enumerable(Email))
      return [] of self if emails.empty?

      digests = emails.map do |email|
        email = PlaceOS::Model::Email.new(email) if email.is_a?(String)
        email.digest
      end

      User.where(email_digest: digests, authority_id: authority_id)
    end

    def self.find_by_login_name(login_name : String)
      User.where(login_name: login_name).first?
    end

    def self.find_by_login_name(authority_id : String, login_name : String)
      User.where({login_name: login_name, authority_id: authority_id}).first?
    end

    def self.find_by_staff_id(staff_id : String)
      User.where(staff_id: staff_id).first?
    end

    def self.find_by_staff_id(authority_id : String, staff_id : String)
      User.where(staff_id: staff_id, authority_id: authority_id).first?
    end

    def self.find_sys_admins
      User.where(sys_admin: true)
    end

    # Access Control
    ###############################################################################################

    def is_admin?
      sys_admin
    end

    def is_support?
      support
    end

    def to_jwt_permission : UserJWT::Permissions
      is_admin? ? UserJWT::Permissions::Admin : (is_support? ? UserJWT::Permissions::Support : UserJWT::Permissions::User)
    end

    # NOTE: required due to use of `JSON.mapping` macro by `active-model`
    macro finished
      # Ensure the `PlaceOS::Model::User`'s `PlaceOS::Model::Authority` doesn't change
      #
      def assign_attributes_from_json(json)
        saved_authority = self.authority_id
        previous_def(json)
        self.authority_id = saved_authority
        self
      end
    end

    # Sets sensitve admin attributes restricted from mass assigment.
    # Handles.. {% for field in AdminAttributes.instance_vars %}
    # - {{ field.name }}
    # {% end %}
    def assign_admin_attributes_from_json(json)
      admin_attributes = AdminAttributes.from_json(json)
      admin_attributes.apply(self)
    end

    # :nodoc:
    struct AdminAttributes
      include JSON::Serializable

      getter sys_admin : Bool?
      getter support : Bool?
      getter login_name : String?
      getter staff_id : String?
      getter card_number : String?
      getter groups : Array(String)?

      def apply(user : Model::User)
        set_if_present(sys_admin, user)
        set_if_present(support, user)
        set_if_present(login_name, user)
        set_if_present(staff_id, user)
        set_if_present(card_number, user)
        set_if_present(groups, user)
        user
      end

      private macro set_if_present(field, model)
        unless (%field = {{ field }}).nil?
          {{ model.id }}.{{ field.id }} = %field
        end
      end
    end

    # Serialisation
    ###############################################################################################

    PUBLIC_DATA = [
      :email_digest, :email, :nickname, :name, :first_name, :last_name, :groups,
      :country, :building, :image, :created_at, :authority_id, :deleted,
      :department, :preferred_language, :staff_id, :phone, :work_preferences,
      :work_overrides, :login_count, :last_login, :photo_upload_id, :locatable,
    ]

    {% begin %}
    ADMIN_DATA = {{
                   PUBLIC_DATA + [
                     :sys_admin, :support, :misc, :login_name, :card_number, :ui_theme,
                   ]
                 }}
    {% end %}

    # Public visible fields
    define_to_json :public, only: PUBLIC_DATA, methods: :id
    define_to_json :public_metadata, only: PUBLIC_DATA, methods: [:id, :associated_metadata]

    # Groups only
    define_to_json :group, only: :groups, methods: :id

    # Admin visible fields
    define_to_json :admin, only: ADMIN_DATA, methods: :id
    define_to_json :admin_metadata, only: ADMIN_DATA, methods: [:id, :associated_metadata, :subsystem_access]

    def associated_metadata : Hash(String, Model::Metadata::Interface)
      Model::Metadata.build_metadata(self)
    end

    # Unique subsystem codes the user has effective access to via
    # group membership.
    #
    # A user is effectively a member of every descendant of any group
    # they have an explicit `GroupUser` row on (closest-ancestor-wins
    # semantics, same as `Group.resolve_user_permissions`). The
    # subsystem access for the user is the union of `groups.subsystems`
    # across every such reachable group, scoped to the user's
    # authority.
    #
    # Implemented as a single recursive CTE so the cost is independent
    # of tree depth or member count.
    def subsystem_access : Array(String)
      user_id = self.id
      authority_id = self.authority_id
      return [] of String if user_id.nil? || authority_id.nil?

      sql = <<-SQL
        WITH RECURSIVE accessible_groups AS (
          SELECT g.id, g.subsystems
          FROM groups g
          INNER JOIN group_users gu ON gu.group_id = g.id
          WHERE gu.user_id = $1 AND g.authority_id = $2
          UNION ALL
          SELECT child.id, child.subsystems
          FROM groups child
          INNER JOIN accessible_groups ag ON child.parent_id = ag.id
        )
        SELECT DISTINCT subsystem
        FROM accessible_groups, unnest(subsystems) AS subsystem
        ORDER BY subsystem
      SQL

      args = [user_id.as(::PgORM::Value), authority_id.as(::PgORM::Value)]
      result = [] of String
      ::PgORM::Database.connection do |conn|
        conn.query_all(sql, args: args) do |rs|
          result << rs.read(String)
        end
      end
      result
    end

    # Password Encryption
    ###############################################################################################

    alias Password = Crypto::Bcrypt::Password

    before_save do
      # No password prevents people logging in using the account locally
      if pass = @password
        if pass.empty?
          @password_digest = nil
        else
          digest = Password.create(pass)
          self.password_digest = digest.to_s
        end
      end
      @password = nil
    end

    @[JSON::Field(ignore: true)]
    @[YAML::Field(ignore: true)]
    @pass_compare : Password? = nil

    def password : Password
      @pass_compare ||= Password.new(self.password_digest)
    end

    def password=(new_password : String) : String
      @pass_compare = digest = Password.create(new_password)
      self.password_digest = digest.to_s
      new_password
    end

    # SSO resource tokens
    ###############################################################################################

    record ResourceToken, token : String, expires : Int64? do
      include JSON::Serializable
    end

    # Returns a token for delegated access to the user's SSO resources, such as
    # the MS Graph API or Google APIs, in the context of the user.
    #
    # The stored access token is refreshed (and saved) when it expires within
    # five minutes. If the refresh fails, a token that hasn't actually expired
    # yet is still returned.
    #
    # Raises `Model::Error::NoResourceToken` when there is nothing to return or refresh with.
    def resource_token(authority : Authority? = self.authority) : ResourceToken
      expired = true

      if token = access_token.presence
        return ResourceToken.new(token, nil) unless expires

        if expiry = expires_at
          expires_at_time = Time.unix(expiry)
          return ResourceToken.new(token, expiry) if 5.minutes.from_now < expires_at_time

          # Allow for clock drift
          expired = 15.seconds.from_now > expires_at_time
        end
      end

      refresh = refresh_token.presence
      raise Model::Error::NoResourceToken.new("no refresh token available") unless refresh

      strategy = authority.try { |auth| oauth_strategy(auth) }
      raise Model::Error::NoResourceToken.new("no oauth configuration found") unless strategy

      begin
        token = oauth_client(strategy).get_access_token_using_refresh_token(refresh, strategy.scope)

        self.access_token = token.access_token
        self.refresh_token = token.refresh_token if token.refresh_token
        self.expires_at = Time.utc.to_unix + token.expires_in.not_nil!
        save!

        ResourceToken.new(token.access_token, expires_at)
      rescue error
        Log.warn(exception: error) { "failed to refresh resource token for user #{id}" }
        raise error if expired
        ResourceToken.new(access_token.as(String), expires_at)
      end
    end

    private def oauth_strategy(authority : Authority) : OAuthAuthentication?
      if strategy_id = authority.internals["oauth-strategy"]?.try(&.as_s?)
        OAuthAuthentication.find?(strategy_id)
      else
        OAuthAuthentication.where(authority_id: authority.id).first?
      end
    end

    private def oauth_client(strategy : OAuthAuthentication) : OAuth2::Client
      # `token_url` may be relative to the provider's `site`
      token_uri = URI.parse(strategy.site).resolve(strategy.token_url)

      OAuth2::Client.new(
        token_uri.hostname.as(String),
        strategy.client_id,
        strategy.client_secret,
        port: token_uri.port,
        scheme: token_uri.scheme || "https",
        token_uri: token_uri.request_target,
      )
    end
  end
end

require "./authority"
