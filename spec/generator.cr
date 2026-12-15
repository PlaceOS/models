require "faker"
require "random"

require "../src/placeos-models/*"
require "../src/placeos-models/**"

RANDOM = Random.new

module PlaceOS::Model
  # Defines generators for models
  module Generator
    def self.event_metadata(tenant_id, start : Time, ending : Time, system_id = "sys-1234")
      EventMetadata.new(
        system_id: system_id,
        event_start: start.to_unix,
        event_end: ending.to_unix,
        event_id: RANDOM.hex(4),
        ical_uid: RANDOM.hex(4),
        recurring_master_id: RANDOM.hex(4),
        resource_master_id: RANDOM.hex(4),
        host_email: Faker::Internet.email,
        resource_calendar: Faker::Internet.email,
        tenant_id: tenant_id
      )
    end

    def self.booking_attendee
      user_name = Faker::Hacker.noun
      user_email = Faker::Internet.email

      visitor_name = Faker::Hacker.noun
      visitor_email = Faker::Internet.email

      tenant_id = tenant.id

      booking = Booking.new(
        booking_type: "visitor",
        asset_id: visitor_email,
        booking_start: 1.hour.from_now.to_unix,
        booking_end: 2.hours.from_now.to_unix,
        user_email: PlaceOS::Model::Email.new(user_email),
        user_name: user_name,
        booked_by_email: PlaceOS::Model::Email.new(user_email),
        booked_by_name: user_name,
        tenant_id: tenant_id,
        booked_by_id: "user-1234",
        history: [] of Booking::History
      ).save!

      guest = Guest.new(
        email: visitor_email,
        name: visitor_name,
        tenant_id: tenant_id,
      ).save!

      Attendee.new(
        tenant_id: tenant_id,
        visit_expected: true,
        booking_id: booking.id,
        guest_id: guest.id,
        checked_in: false,
      ).save!

      booking.id
    end

    def self.booking(tenant_id, asset_id : String, start : Time, ending : Time, booking_type = "booking", parent_id = nil, event_id = nil)
      user_name = Faker::Hacker.noun
      user_email = Faker::Internet.email
      Booking.new(
        booking_type: booking_type,
        asset_id: asset_id,
        booking_start: start.to_unix,
        booking_end: ending.to_unix,
        user_email: PlaceOS::Model::Email.new(user_email),
        user_name: user_name,
        booked_by_email: PlaceOS::Model::Email.new(user_email),
        booked_by_name: user_name,
        tenant_id: tenant_id,
        parent_id: parent_id,
        event_id: event_id,
        booked_by_id: "user-1234",
        history: [] of Booking::History
      )
    end

    def self.playlist(
      name : String = Faker::Hacker.noun,
      description : String = "",
      authority : Authority? = nil,
      distribution : Bool = false,
    )
      unless authority
        # look up an existing authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
      end

      play = Playlist.new(
        name: name,
        description: description,
        authority_id: authority.id,
        distribution: distribution,
      )
      play
    end

    def self.item_schedule(
      playlist : Playlist? = nil,
      item : Playlist::Item? = nil,
      schedules : Array(Playlist::Schedule) = [Playlist::Schedule.new],
    )
      playlist ||= self.playlist(distribution: true).save!
      authority = Authority.find!(playlist.authority_id.not_nil!)
      item ||= self.item(authority: authority).save!

      schedule = Playlist::ItemSchedule.new
      schedule.playlist_id = playlist.id
      schedule.item_id = item.id
      schedule.schedules = schedules
      schedule
    end

    def self.signage_plugin(
      name : String = Faker::Hacker.noun,
      description : String = "",
      uri : String = "/plugins/default",
      authority : Authority? = nil,
      params : Hash(String, JSON::Any) = {"type" => JSON::Any.new("object"), "properties" => JSON::Any.new({"play_at_period" => JSON::Any.new({"type" => JSON::Any.new("integer")} of String => JSON::Any)} of String => JSON::Any)},
      defaults : Hash(String, JSON::Any) = {"play_at_period" => JSON::Any.new(10_i64)},
    )
      unless authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
      end

      SignagePlugin.new(
        name: name,
        description: description,
        uri: uri,
        authority_id: authority.id,
        params: params,
        defaults: defaults,
      )
    end

    def self.widget_plugin(
      name : String = Faker::Hacker.noun,
      authority : Authority? = nil,
      **args,
    )
      plugin = signage_plugin(**args, name: name, authority: authority)
      plugin.plugin_type = SignagePlugin::PluginType::Widget
      plugin
    end

    def self.layout(
      plugin : SignagePlugin? = nil,
      position : SignageTemplate::Layout::Position = SignageTemplate::Layout::Position::Top,
      x_pos : Float32? = nil,
      y_pos : Float32? = 0.25_f32,
      plugin_params : Hash(String, JSON::Any) = {} of String => JSON::Any,
    )
      SignageTemplate::Layout.new(
        position: position,
        plugin_id: plugin.try(&.id),
        x_pos: x_pos,
        y_pos: y_pos,
        plugin_params: plugin_params,
      )
    end

    def self.signage_template(
      name : String = Faker::Hacker.noun,
      authority : Authority? = nil,
      layouts : Array(SignageTemplate::Layout) = [] of SignageTemplate::Layout,
      tags : Array(String) = [] of String,
    )
      unless authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
      end

      template = SignageTemplate.new
      template.name = name
      template.authority_id = authority.id.as(String)
      template.layouts = layouts
      template.tags = tags
      template
    end

    def self.system_template(
      template : SignageTemplate? = nil,
      control_system : ControlSystem? = nil,
      zone : Zone? = nil,
      schedule : Playlist::Schedule? = nil,
    )
      template ||= signage_template.save!
      control_system = self.control_system.save! if control_system.nil? && zone.nil?

      sys_template = SignageTemplate::SystemTemplate.new
      sys_template.control_system_id = control_system.id.as(String) if control_system
      sys_template.zone_id = zone.id.as(String) if zone
      sys_template.template_id = template.id.as(UUID)
      sys_template.schedule = schedule
      sys_template
    end

    def self.revision(playlist : Playlist = playlist.save!, user : User = user.save!)
      rev = Playlist::Revision.new
      rev.playlist_id = playlist.id
      rev.user = user
      rev
    end

    def self.shortener(
      uri : String = "https://google.com.au/maps",
      user : User = user.save!,
      authority : Authority? = nil,
    )
      unless authority
        # look up an existing authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
      end

      short = Shortener.new(
        name: uri,
        uri: uri,
        authority_id: authority.id
      )
      short.user = user
      short
    end

    def self.item(
      name : String = Faker::Hacker.noun,
      media_uri : String = "https://placeos.com/",
      media_id : String? = nil,
      authority : Authority? = nil,
    )
      unless authority
        # look up an existing authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
      end

      item = Playlist::Item.new
      item.authority_id = authority.id
      item.name = name
      item.media_uri = media_uri
      if media_id
        item.media_id = media_id
        item.media_type = Playlist::Item::MediaType::Image
      else
        item.media_type = Playlist::Item::MediaType::Webpage
      end
      item
    end

    def self.plugin_item(
      name : String = Faker::Hacker.noun,
      plugin : SignagePlugin = signage_plugin.save!,
      plugin_params : Hash(String, JSON::Any) = {} of String => JSON::Any,
      authority : Authority? = nil,
    )
      unless authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
      end

      item = Playlist::Item.new
      item.authority_id = authority.id
      item.name = name
      item.media_type = Playlist::Item::MediaType::Plugin
      item.plugin_id = plugin.id
      item.plugin_params = plugin_params
      item
    end

    def self.booking(tenant_id, asset_ids : Array(String), start : Time, ending : Time, booking_type = "booking", parent_id = nil, event_id = nil)
      user_name = Faker::Hacker.noun
      user_email = Faker::Internet.email
      Booking.new(
        booking_type: booking_type,
        asset_ids: asset_ids,
        booking_start: start.to_unix,
        booking_end: ending.to_unix,
        user_email: PlaceOS::Model::Email.new(user_email),
        user_name: user_name,
        booked_by_email: PlaceOS::Model::Email.new(user_email),
        booked_by_name: user_name,
        tenant_id: tenant_id,
        parent_id: parent_id,
        event_id: event_id,
        booked_by_id: "user-1234",
        history: [] of Booking::History
      )
    end

    def self.driver(role : Driver::Role? = nil, module_name : String? = nil, repo : Repository? = nil)
      role = self.role unless role
      repo = self.repository(type: Repository::Type::Driver).save! unless repo
      module_name = Faker::Hacker.noun unless module_name

      driver = Driver.new(
        name: RANDOM.base64(10),
        commit: RANDOM.hex(7),
        module_name: module_name,
      )

      driver.file_name = "drivers/#{repository.name}/#{driver.name}.cr"
      driver.role = role
      driver.repository = repo.not_nil!
      driver
    end

    def self.json_schema
      schema = JsonSchema.new
      schema.name = "test"
      schema.schema = JSON.parse %({
        "title": "Person",
        "type": "object",
        "properties": {
          "firstName": {
            "type": "string",
            "description": "The person's first name."
          },
          "lastName": {
            "type": "string",
            "description": "The person's last name."
          },
          "age": {
            "description": "Age in years which must be equal to or greater than zero.",
            "type": "integer",
            "minimum": 0
          }
        }
      })
      schema
    end

    def self.role
      role_value = Driver::Role.names.sample(1).first
      Driver::Role.parse(role_value)
    end

    def self.repository_type
      type = Repository::Type.names.sample(1).first
      Repository::Type.parse(type)
    end

    def self.repository(type : Repository::Type? = nil)
      type = self.repository_type unless type
      Repository.new(
        name: Faker::Hacker.noun,
        repo_type: type,
        folder_name: UUID.random.to_s,
        description: Faker::Hacker.noun,
        uri: Faker::Internet.url,
        commit_hash: "HEAD",
      )
    end

    def self.trigger(system : ControlSystem? = nil)
      trigger = Trigger.new(
        name: Faker::Hacker.noun,
      )
      trigger.control_system = system if system
      trigger
    end

    def self.trigger_instance(trigger = nil, zone = nil, control_system = nil)
      trigger = self.trigger.save! unless trigger
      instance = TriggerInstance.new(important: false)
      instance.trigger = trigger

      instance.zone = zone if zone

      instance.control_system = control_system ? control_system : self.control_system.save!

      instance
    end

    def self.control_system
      ControlSystem.new(
        name: RANDOM.base64(10),
      )
    end

    def self.module(driver = nil, control_system = nil)
      mod_name = Faker::Hacker.noun

      driver = Generator.driver(module_name: mod_name) if driver.nil?
      driver.save! unless driver.persisted?

      mod = case driver.role
            in .logic?
              Module.new(custom_name: mod_name, uri: Faker::Internet.url)
            in .device?
              Module.new(
                custom_name: mod_name,
                uri: Faker::Internet.url,
                ip: Faker::Internet.ip_v4_address,
                port: rand((1..6555)),
              )
            in .ssh?
              Module.new(
                custom_name: mod_name,
                uri: Faker::Internet.url,
                ip: Faker::Internet.ip_v4_address,
                port: rand((1..65_535)),
              )
            in .service?, .websocket?
              Module.new(custom_name: mod_name, uri: Faker::Internet.url)
            end

      # Set driver
      mod.driver = driver

      if driver.role.logic?
        mod.control_system = !control_system ? Generator.control_system.save! : control_system
      end
      mod
    end

    def self.edge(user : User? = nil)
      user = self.user.save! if user.nil?
      Edge.for_user(user, name: "#{Faker::Address.city}_#{RANDOM.base64(5)}")
    end

    def self.encryption_level
      Encryption::Level.parse(Encryption::Level.names.sample(1).first)
    end

    def self.metadata(
      name : String = Faker::Hacker.noun + RANDOM.base64(10),
      parent : String | User | Zone | ControlSystem? = nil,
      modifier : User? = nil,
    )
      Metadata.new(name: name, details: JSON::Any.new({} of String => JSON::Any)).tap do |meta|
        case parent
        in ControlSystem then meta.control_system = parent
        in String        then meta.parent_id = parent
        in User          then meta.user = parent
        in Zone          then meta.zone = parent
        in Nil
          # Generate a single parent for the metadata model
          {
            -> { meta.control_system = self.control_system.save! },
            -> { meta.zone = self.zone.save! },
            -> { meta.user = self.user.save! },
          }.sample.call
        end

        modifier = user.save! if modifier.nil?
        meta.modified_by = modifier
      end
    end

    def self.settings(
      settings_string = "{}",
      encryption_level = self.encryption_level,
      driver : Driver? = nil,
      mod : Module? = nil,
      control_system : ControlSystem? = nil,
      zone : Zone? = nil,
      parent : Union(Zone, ControlSystem, Driver, Module)? = nil,
      modifier : User? = nil,
    ) : Settings
      Settings.new(
        settings_string: settings_string,
        encryption_level: encryption_level,
      ).tap do |settings|
        settings.control_system = control_system if control_system
        settings.driver = driver if driver
        settings.mod = mod if mod
        settings.zone = zone if zone
        settings.parent = parent if parent

        unless {parent, control_system, driver, mod, zone}.one?
          # Generate a single parent for the settings model
          {
            -> { settings.control_system = self.control_system.save! },
            -> { settings.driver = self.driver.save! },
            -> { settings.mod = self.module.save! },
            -> { settings.zone = self.zone.save! },
          }.sample.call
        end

        settings.parse_parent_type
        modifier = user.save! if modifier.nil?
        settings.modified_by = modifier
      end
    end

    def self.zone
      Zone.new(
        name: RANDOM.base64(10),
      )
    end

    def self.asset_category(authority : Authority = localhost_authority)
      AssetCategory.new(
        # name is unique per-authority; keep it unique so suites that don't
        # clear the table between examples don't collide.
        name: "#{Faker::Hacker.noun}-#{RANDOM.hex(4)}",
        authority_id: authority.id,
      )
    end

    def self.asset_type(category = Generator.asset_category.save!)
      AssetType.new(
        # name is unique per-category; keep it unique for the same reason.
        name: "#{Faker::Hacker.noun}-#{RANDOM.hex(4)}",
        brand: Faker::Hacker.noun,
        category_id: category.id,
      )
    end

    @@asset_zone : Zone? = nil

    # Cached zone reused by `Generator.asset`. Verified on access — if a prior
    # spec called `Zone.clear`, the in-memory reference is stale and would
    # cause an `fk_zone` violation; re-seed in that case.
    def self.asset_zone : Zone
      cached = @@asset_zone
      if cached && (zid = cached.id) && Zone.find?(zid)
        return cached
      end
      @@asset_zone = self.zone.save!
    end

    # `Authority` with `domain == "localhost"`, find-or-create. Specs that
    # need the shared `localhost` authority can rely on this across any
    # test-ordering (a prior `Authority.clear` doesn't break us).
    def self.localhost_authority : Authority
      existing = Authority.find_by_domain("localhost")
      return existing if existing
      auth = self.authority
      auth.domain = "localhost"
      auth.save!
      auth
    end

    def self.asset(asset_type = Generator.asset_type.save!, purchase_order = Generator.asset_purchase_order.save!)
      Asset.new(
        asset_type_id: asset_type.id,
        purchase_order_id: purchase_order.id,
        zone_id: asset_zone.id,
      )
    end

    def self.asset_purchase_order(authority : Authority = localhost_authority)
      AssetPurchaseOrder.new(
        purchase_order_number: Faker::Hacker.noun,
        authority_id: authority.id,
      )
    end

    def self.authority(domain : String = "http://localhost", email_domains : Array(String) = [] of String)
      Authority.new(
        name: Faker::Hacker.noun,
        domain: domain,
        email_domains: email_domains
      )
    end

    def self.partner(management : Bool = false, parent : Partner? = nil)
      Partner.new(
        name: Faker::Hacker.noun + "-" + RANDOM.hex(3),
        management: management,
        parent_id: parent.try(&.id),
      )
    end

    def self.organisation(partner : Partner? = nil, payer : String = Organisation::PAYER_PARTNER, partner_staff : Bool = false)
      Organisation.new(
        name: Faker::Hacker.noun + "-" + RANDOM.hex(3),
        partner_id: partner.try(&.id),
        payer: payer,
        partner_staff: partner_staff,
      )
    end

    def self.grant(
      user : User,
      scope_type : String,
      scope_id : String,
      permissions : Permissions = Permissions::Read,
      expires_at : Time? = nil,
    )
      grant = Grant.new(
        user_id: user.id.not_nil!,
        scope_type: scope_type,
        scope_id: scope_id,
        expires_at: expires_at,
      )
      grant.permission_flags = permissions
      grant
    end

    def self.user(authority : Authority? = nil, support : Bool = false, admin : Bool = false)
      unless authority
        # look up an existing authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
      end

      User.new(
        name: Faker::Name.name,
        email: Email.new(Random.rand(9999).to_s + Faker::Internet.email),
        authority_id: authority.id,
        sys_admin: admin,
        support: support,
      )
    end

    def self.authenticated_user(authority = nil)
      user = self.user(authority)
      user.support = true
      user.sys_admin = true
      user
    end

    def self.api_key(authority : Authority? = nil, support : Bool = false, admin : Bool = false)
      user = self.user(authority, support, admin)
      user.save!
      key = ApiKey.new
      key.name = Faker::Name.name
      key.user = user
      key
    end

    def self.adfs_strat(authority : Authority? = nil)
      unless authority
        # look up an existing authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
      end

      SamlAuthentication.new(
        name: Faker::Name.name,
        authority_id: authority.id,
        assertion_consumer_service_url: Faker::Internet.url,
        idp_sso_target_url: Faker::Internet.url,
      )
    end

    def self.oauth_strat(authority : Authority? = nil)
      unless authority
        # look up an existing authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
      end

      OAuthAuthentication.new(
        name: Faker::Name.name,
        authority_id: authority.id,
        client_id: RANDOM.hex(32),
        client_secret: RANDOM.hex(64),
        site: Faker::Internet.url,
        scope: "public:read",
      )
    end

    def self.ldap_strat(authority : Authority? = nil)
      unless authority
        # look up an existing authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
      end

      LdapAuthentication.new(
        name: Faker::Name.name,
        authority_id: authority.id,
        host: Faker::Internet.domain_name,
        port: rand(1..65535),
        base: "/",
      )
    end

    def self.broker
      Broker.new(
        name: Faker::Name.name,
        host: Faker::Internet.domain_name,
      )
    end

    def self.bool
      [true, false].sample(1).first
    end

    def self.jwt(user : User? = nil, scope : Array(UserJWT::Scope) = [UserJWT::Scope.new("public")])
      user = self.user.save! if user.nil?

      permissions = case ({user.support, user.sys_admin})
                    when {true, true}  then UserJWT::Permissions::AdminSupport
                    when {true, false} then UserJWT::Permissions::Support
                    when {false, true} then UserJWT::Permissions::Admin
                    else                    UserJWT::Permissions::User
                    end

      meta = UserJWT::Metadata.new(
        name: user.name,
        email: user.email.to_s,
        permissions: permissions
      )

      UserJWT.new(
        iss: "POS",
        iat: Time.utc,
        exp: 2.weeks.from_now,
        domain: Faker::Internet.email,
        id: user.id.as(String),
        scope: scope,
        user: meta,
      )
    end

    def self.permissions
      UserJWT::Permissions.parse(UserJWT::Permissions.names.sample(1).first)
    end

    def self.user_jwt(
      id : String? = nil,
      domain : String? = nil,
      name : String? = nil,
      email : String? = nil,
      permission : UserJWT::Permissions? = nil,
    )
      meta = UserJWT::Metadata.new(
        name: name || Faker::Hacker.noun,
        email: email || Faker::Internet.email,
        permissions: permission || self.permissions
      )

      UserJWT.new(
        iss: "POS",
        iat: Time.utc,
        exp: 2.weeks.from_now,
        domain: Faker::Internet.email,
        id: id || RANDOM.base64(10),
        user: meta,
      )
    end

    MOCK_TENANT_PARAMS = {
      name:           "Toby",
      platform:       "office365",
      domain:         "toby.staff-api.dev",
      credentials:    %({"tenant":"bb89674a-238b-4b7d-91ec-6bebad83553a","client_id":"6316bc86-b615-49e0-ad24-985b39898cb7","client_secret": "k8S1-0c5PhIh:[XcrmuAIsLo?YA[=-GS"}),
      delegated:      false,
      outlook_config: Tenant::OutlookConfig.from_json(%({"app_id": "0114c179-de01-4707-b558-b4b535551b91"})),
    }

    def self.tenant(params = MOCK_TENANT_PARAMS)
      Tenant.create(**params)
    end

    def self.tenant(
      *,
      name = "Toby",
      platform = "office365",
      domain = "toby.staff-api.dev",
      credentials = %({"tenant":"bb89674a-238b-4b7d-91ec-6bebad83553a","client_id":"6316bc86-b615-49e0-ad24-985b39898cb7","client_secret": "k8S1-0c5PhIh:[XcrmuAIsLo?YA[=-GS"}),
      delegated = false,
      outlook_config = Tenant::OutlookConfig.from_json(%({"app_id": "0114c179-de01-4707-b558-b4b535551b91"})),
    )
      Tenant.create(
        name: name,
        platform: platform,
        domain: domain,
        credentials: credentials,
        delegated: delegated,
        outlook_config: outlook_config
      )
    end

    def self.signage_ai_provider(
      authority : Authority? = nil,
      provider : SignageAIProvider::Provider = SignageAIProvider::Provider::OPENAI,
      name : String? = nil,
      credentials : String = %({"api_key":"test-key"}),
      is_default : Bool = false,
      enabled : Bool = true,
      quotas : Hash(String, JSON::Any) = {} of String => JSON::Any,
      text_model : String? = nil,
    )
      row = SignageAIProvider.new
      row.name = name || "provider-#{UUID.random}"
      row.provider = provider
      row.authority_id = authority.try(&.id.as(String))
      row.credentials = credentials
      row.default_model = provider.google? ? "gemini-3.1-flash-image" : "gpt-image-2"
      row.text_model = text_model
      row.is_default = is_default
      row.enabled = enabled
      row.quotas = JSON::Any.new(quotas)
      row
    end

    def self.device_proxy(
      authority : Authority = localhost_authority,
      auth_type : DeviceProxy::AuthType = DeviceProxy::AuthType::Basic,
      slug : String? = nil,
      secrets : Hash(String, JSON::Any)? = nil,
      script : String? = nil,
    )
      secrets ||= auth_type.required_secrets.to_h { |key| {key, JSON::Any.new("#{key}-#{RANDOM.hex(4)}")} }
      row = DeviceProxy.new
      # slug is unique per-authority; keep it unique for suites that don't clear
      row.slug = slug || "device-#{RANDOM.hex(6)}"
      row.name = Faker::Hacker.noun
      row.authority_id = authority.id.as(String)
      row.auth_type = auth_type
      row.secrets_json = secrets
      row.script = script
      row
    end

    def self.signage_ai_job(
      authority : Authority? = nil,
      user : User? = nil,
      provider : SignageAIProvider? = nil,
      kind : SignageAIJob::Kind = SignageAIJob::Kind::Generate,
      state : SignageAIJob::State = SignageAIJob::State::Queued,
      candidates : Int32 = 2,
      parent_job_id : UUID? = nil,
    )
      unless authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
      end
      user ||= self.user(authority: authority).save!

      job = SignageAIJob.new
      job.authority_id = authority.id.as(String)
      job.user_id = user.id
      job.user_email = user.email.to_s
      job.user_name = user.name
      job.kind = kind
      job.state = state
      job.candidates = candidates
      job.parent_job_id = parent_job_id
      if kind.map_edit?
        job.prompt = "recolour the boardroom light blue"
        job.result = JSON::Any.new({"ops" => JSON::Any.new([] of JSON::Any)})
      else
        job.prompt = "a poster for the office party"
        job.result = JSON::Any.new({"images" => JSON::Any.new(Array(JSON::Any).new(candidates) { JSON::Any.new(nil) })})
      end
      if provider
        job.provider_id = provider.id.as(UUID)
        job.provider_type = provider.provider.to_s
        job.model = kind.map_edit? ? (provider.text_model || "gpt-5.4-mini") : provider.default_model
      end
      job
    end

    def self.storage(type = Storage::Type::S3, bucket : String? = nil, authority_id : String? = nil)
      Storage.new(storage_type: type, bucket_name: bucket || Faker::Hacker.noun,
        access_key: Faker::Hacker.noun, access_secret: Faker::Hacker.noun,
        authority_id: authority_id)
    end

    def self.upload(uploader : User? = nil, storage_id : String? = nil,
                    file_name : String? = nil, file_size : Int64 = 5120,
                    object_key : String? = nil, file_md5 : String? = nil,
                    permissions = Upload::Permissions::Admin)
      uploader = uploader || self.user(admin: true).save!
      Upload.new(uploaded_by: uploader.id, uploaded_email: uploader.email,
        storage_id: storage_id || self.storage.save!.id,
        file_name: file_name || Faker::Hacker.noun,
        file_size: file_size, file_md5: file_md5 || Faker::Hacker.noun,
        object_key: object_key || Faker::Hacker.noun,
        permissions: permissions)
    end

    def self.chat(user : User? = nil, system : ControlSystem? = nil, summary : String? = nil)
      u = user || self.user.save!
      s = system || self.control_system.save!

      Chat.new(user_id: u.id.not_nil!, system_id: s.id.not_nil!, summary: summary || Faker::Lorem.paragraph)
    end

    def self.chat_message(chat : Chat? = nil, role = ChatMessage::Role::User, content : String? = nil, func_name : String? = nil,
                          func_args : JSON::Any? = nil, tool_call_id : String? = nil)
      cid = chat || self.chat.save!
      msg = content || Faker::Lorem.paragraph
      func = func_name || Faker::Internet.slug
      call_id = tool_call_id || "Call_#{Faker::Internet.slug}"

      ChatMessage.new(chat_id: cid.id, role: role, content: msg, function_name: func, tool_call_id: call_id)
    end

    # a survey needs an authority and a zone_id or building_id, a new zone is created when
    # neither is provided
    def self.survey(
      title : String = Faker::Hacker.abbreviation,
      description : String = Faker::Hacker.say_something_smart,
      trigger : Survey::TriggerType = Survey::TriggerType::NONE,
      zone_id : String? = nil,
      building_id : String? = nil,
      pages : Array(Survey::Page) = [self.page],
      authority : Authority = localhost_authority,
    )
      zone_id = self.zone.save!.id if zone_id.nil? && building_id.nil?
      Survey.new(
        title: title,
        description: description,
        trigger: trigger,
        zone_id: zone_id,
        building_id: building_id,
        pages: pages,
        authority_id: authority.id,
      )
    end

    def self.page(
      title : String = Faker::Hacker.adjective,
      description : String = Faker::Hacker.say_something_smart,
      question_order : Array(Int64) = [] of Int64,
    )
      Survey::Page.new(
        title: title,
        description: description,
        question_order: question_order,
      )
    end

    def self.question(
      title : String = Faker::Hacker.noun,
      description : String = Faker::Hacker.say_something_smart,
      type : String = "text",
      options : JSON::Any = JSON::Any.new({} of String => JSON::Any),
      required : Bool = false,
      choices : JSON::Any = JSON::Any.new({} of String => JSON::Any),
      max_rating : Int32? = nil,
      tags : Array(String) = [] of String,
      deleted_at : Int64? = nil,
      authority : Authority = localhost_authority,
    )
      Survey::Question.new(
        title: title,
        description: description,
        type: type,
        options: options,
        required: required,
        choices: choices,
        max_rating: max_rating,
        tags: tags,
        deleted_at: deleted_at,
        authority_id: authority.id,
      )
    end

    def self.invitation(
      survey_id : Int64? = nil,
      email : String = Faker::Internet.email,
      sent : Bool? = nil,
    )
      id = survey_id || self.survey.save!.id
      Survey::Invitation.new(
        survey_id: id,
        email: email,
        sent: sent,
      )
    end

    def self.alert_dashboard(
      name : String = Faker::Lorem.word,
      description : String = Faker::Lorem.sentence,
      enabled : Bool = true,
      authority_id : String? = nil,
    )
      unless authority_id
        # look up an existing authority
        existing = Authority.find_by_domain("localhost")
        authority = existing || self.authority.save!
        authority_id = authority.id
      end

      AlertDashboard.new(
        name: name,
        description: description,
        enabled: enabled,
        authority_id: authority_id
      )
    end

    def self.alert(
      name : String = Faker::Lorem.word,
      description : String = Faker::Lorem.sentence,
      enabled : Bool = true,
      severity : Alert::Severity = Alert::Severity::MEDIUM,
      alert_type : Alert::AlertType = Alert::AlertType::THRESHOLD,
      debounce_period : Int32 = 60000,
      alert_dashboard_id : String? = nil,
    )
      unless alert_dashboard_id
        # generate a dashboard if none provided
        dashboard = self.alert_dashboard.save!
        alert_dashboard_id = dashboard.id
      end

      Alert.new(
        name: name,
        description: description,
        enabled: enabled,
        severity: severity,
        alert_type: alert_type,
        debounce_period: debounce_period,
        alert_dashboard_id: alert_dashboard_id
      )
    end

    def self.history(
      resource_type : String = "zone",
      resource_id : String = "zone-#{RANDOM.hex(4)}",
      action : String = "update",
      correlation_id : String? = nil,
      created_at : Time = Time.utc,
    )
      History.new(
        resource_type: resource_type,
        resource_id: resource_id,
        action: action,
        correlation_id: correlation_id,
        changed_fields: ["name"],
        diff: JSON.parse(%({"name": ["old", "new"]})),
        created_at: created_at,
      )
    end

    # -------------------------------------------------------------------
    # Group permissions system
    # -------------------------------------------------------------------

    def self.group(
      authority : Authority? = nil,
      parent : Group? = nil,
      subsystems : Array(String) = [] of String,
      features : Hash(String, Hash(String, JSON::Any)) = {} of String => Hash(String, JSON::Any),
    )
      unless authority
        if parent
          authority = Authority.find!(parent.authority_id)
        else
          existing = Authority.find_by_domain("localhost")
          authority = existing || self.authority.save!
        end
      end
      Group.new(
        name: Faker::Hacker.noun + "-" + RANDOM.hex(3),
        description: "",
        authority_id: authority.id.not_nil!,
        parent_id: parent.try(&.id),
        subsystems: subsystems,
        features: features,
      )
    end

    def self.doorkeeper_application(
      owner : Authority? = nil,
      name : String? = nil,
      subsystems : Array(String) = [] of String,
    )
      owner_auth = owner || begin
        existing = Authority.find_by_domain("localhost")
        existing || self.authority.save!
      end
      DoorkeeperApplication.new(
        name: name || "oauth-#{RANDOM.hex(6)}",
        redirect_uri: "http://example.com/callback/#{RANDOM.hex(4)}",
        owner_id: owner_auth.id.not_nil!,
        subsystems: subsystems,
      )
    end

    def self.group_user(
      user : User? = nil,
      group : Group? = nil,
      permissions : Permissions? = Permissions::Read,
    )
      u = user || self.user.save!
      g = group || self.group.save!
      GroupUser.new(
        user_id: u.id.not_nil!,
        group_id: g.id.not_nil!,
        permissions: permissions.try(&.to_i),
      )
    end

    def self.group_zone(
      group : Group? = nil,
      zone : Zone? = nil,
      permissions : Permissions = Permissions::Read,
      deny : Bool = false,
    )
      g = group || self.group.save!
      z = zone || self.zone.save!
      GroupZone.new(
        group_id: g.id.not_nil!,
        zone_id: z.id.not_nil!,
        permissions: permissions.to_i,
        deny: deny,
      )
    end

    def self.group_invitation(
      group : Group? = nil,
      email : String? = nil,
      permissions : Permissions = Permissions::Read,
      expires_at : Time? = nil,
    )
      g = group || self.group.save!
      GroupInvitation.build_with_secret(
        group: g,
        email: email || Faker::Internet.email,
        permissions: permissions,
        expires_at: expires_at,
      )
    end

    def self.group_playlist(
      group : Group? = nil,
      playlist : Playlist? = nil,
    )
      authority = if group
                    Authority.find!(group.authority_id)
                  elsif playlist
                    Authority.find!(playlist.authority_id.not_nil!)
                  else
                    existing = Authority.find_by_domain("localhost")
                    existing || self.authority.save!
                  end
      g = group || self.group(authority: authority).save!
      pl = playlist || self.playlist(authority: authority).save!
      GroupPlaylist.new(
        group_id: g.id.not_nil!,
        playlist_id: pl.id.not_nil!,
      )
    end

    def self.group_playlist_item(
      group : Group? = nil,
      playlist_item : Playlist::Item? = nil,
    )
      authority = if group
                    Authority.find!(group.authority_id)
                  elsif playlist_item
                    Authority.find!(playlist_item.authority_id.not_nil!)
                  else
                    existing = Authority.find_by_domain("localhost")
                    existing || self.authority.save!
                  end
      g = group || self.group(authority: authority).save!
      pi = playlist_item || self.item(authority: authority).save!
      GroupPlaylistItem.new(
        group_id: g.id.not_nil!,
        playlist_item_id: pi.id.not_nil!,
      )
    end

    def self.group_signage_template(
      group : Group? = nil,
      signage_template : SignageTemplate? = nil,
    )
      authority = if group
                    Authority.find!(group.authority_id)
                  elsif signage_template
                    Authority.find!(signage_template.authority_id)
                  else
                    existing = Authority.find_by_domain("localhost")
                    existing || self.authority.save!
                  end
      g = group || self.group(authority: authority).save!
      template = signage_template || self.signage_template(authority: authority).save!
      GroupSignageTemplate.new(
        group_id: g.id.not_nil!,
        signage_template_id: template.id.not_nil!,
      )
    end

    def self.pending_mail(
      authority : Authority? = nil,
      user : User? = nil,
      send_to : Array(String) = ["recipient@place.technology"],
    )
      authority ||= Authority.find_by_domain("localhost") || self.authority.save!
      user ||= self.user(authority: authority).save!

      PendingMail.new(
        authority_id: authority.id.not_nil!,
        user_id: user.id.not_nil!,
        send_to: send_to,
        template: ["welcome", "email"],
        args: {"name" => "Jen", "count" => 3_i64} of String => (String | Int64 | Float64 | Bool | Nil),
      )
    end

    # Self service and billing
    ###########################################################################

    def self.self_service_account(
      provider : String = SelfServiceAccount::PROVIDER_GOOGLE,
      email : String? = nil,
      organisation : Organisation? = nil,
    )
      row = SelfServiceAccount.new(
        provider: provider,
        subject: "sub-#{RANDOM.hex(8)}",
        email: email || "admin-#{RANDOM.hex(4)}@#{RANDOM.hex(4)}.example.com",
        name: Faker::Name.name,
      )
      row.organisation_id = organisation.try(&.id)
      row
    end

    def self.organisation_slug(organisation : Organisation? = nil, email_domain : String? = nil)
      domain = email_domain || "#{RANDOM.hex(5)}.example.com"
      OrganisationSlug.new(
        slug: domain.gsub('.', '-'),
        email_domain: domain,
        organisation_id: organisation.try(&.id),
      )
    end

    def self.custom_domain(organisation : Organisation? = nil, hostname : String? = nil)
      organisation ||= self.organisation.save!
      CustomDomain.new(
        organisation_id: organisation.id.as(UUID),
        hostname: hostname || "signage.#{RANDOM.hex(5)}.example.com",
      )
    end

    def self.billing_feature(key : String? = nil, metric : String = "signage_systems")
      BillingFeature.new(
        key: key || "feature_#{RANDOM.hex(4)}",
        name: Faker::Hacker.noun,
        default_metric: metric,
        self_service: true,
      )
    end

    def self.billing_price(
      feature : BillingFeature? = nil,
      organisation : Organisation? = nil,
      mode : String = BillingPrice::MODE_PER_UNIT,
      unit_amount : Int64? = 1500_i64,
      free_quantity : Int32? = 1,
    )
      feature ||= billing_feature.save!
      price = BillingPrice.new(
        feature_id: feature.id.as(UUID),
        organisation_id: organisation.try(&.id),
        metric: feature.default_metric,
        currency: "usd",
        mode: mode,
        free_quantity: free_quantity,
      )
      case mode
      when BillingPrice::MODE_PER_UNIT then price.unit_amount = unit_amount
      when BillingPrice::MODE_DISCOUNT then price.discount_percent = 20
      when BillingPrice::MODE_FIXED    then price.fixed_amount = 10000_i64
      end
      price
    end

    def self.billing_account(organisation : Organisation? = nil)
      organisation ||= self.organisation.save!
      BillingAccount.new(organisation_id: organisation.id.as(UUID), currency: "usd")
    end

    def self.billing_invoice(organisation : Organisation? = nil, period_start : Time = Time.utc(2026, 11, 1))
      organisation ||= self.organisation.save!
      BillingInvoice.new(
        organisation_id: organisation.id.as(UUID),
        period_start: period_start,
        period_end: period_start + 30.days,
        currency: "usd",
      )
    end
  end
end
