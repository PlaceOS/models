require "openssl"
require "random"

require "./base/model"
require "./organisation_scoped_name"

module PlaceOS::Model
  class Broker < ModelBase
    include PlaceOS::Model::Timestamps

    table :broker
    Credentials.encrypted_fields "broker"

    enum AuthType
      Certificate
      NoAuth
      UserPassword
    end

    attribute auth_type : AuthType = AuthType::UserPassword, converter: Enum::ValueConverter(PlaceOS::Model::Broker::AuthType)

    attribute name : String, sanitize: :text, es_subfield: "keyword"
    attribute description : String = "", sanitize: :common

    attribute host : String
    attribute port : Int32 = 1883 # Default MQTT port for non-tls connections
    attribute tls : Bool = false

    attribute username : String?
    attribute password : String?
    attribute certificate : String?
    attribute secret : String = -> { Random::Secure.hex(64) }

    # Regex filters for sensitive data.
    # Matches will be replaced with a hmac_256(secret, match).
    attribute filters : Array(String) = -> { [] of String }

    # PPT-526: the Organisation (customer organisation) that owns this broker.
    # NULL = cluster-level infrastructure (the default; the backfill never
    # assigns brokers). Nullable while query enforcement is phased in.
    attribute organisation_id : UUID?, es_type: "keyword", mass_assignment: false

    # The owning Organisation, when ownership has been assigned.
    def organisation : PlaceOS::Model::Organisation?
      self.organisation_id.try { |id| PlaceOS::Model::Organisation.find?(id) }
    end

    # Validation
    ###############################################################################################

    validates :name, presence: true
    validates :host, presence: true
    validates :secret, presence: true

    include OrganisationScopedName
    ensure_unique_name_within_organisation

    validate ->Broker.validate_filters(Broker)

    # Validate broker's `filter` regexes
    def self.validate_filters(broker : Broker)
      return if broker.filters.empty?
      # Render regex errors
      error_string = broker.filters.compact_map { |filter|
        error = Regex.error?(filter)
        "'#{filter}' errored with '#{error}'" if error
      }.join(" and")

      broker.validation_error(:filters, error_string) unless error_string.empty?
    end

    # Payload Sanitization
    ###############################################################################################

    # Hash sensitive data from a string using the document's `filters`
    def sanitize(payload : String)
      return payload if self.filters.empty?

      # TODO: Cache and reuse unless filters_changed?
      regex = Regex.union(filters)

      payload.gsub(regex) do |match_string, _|
        hmac_sha256(match_string)
      end
    rescue e : ArgumentError
      raise Model::Error::MalformedFilter.new(self.filters)
    end

    protected def hmac_sha256(data : String)
      OpenSSL::HMAC.hexdigest(OpenSSL::Algorithm::SHA256, self.secret, data)
    end
  end
end
