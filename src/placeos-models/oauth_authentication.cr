require "uri"
require "json"

require "./base/model"
require "./history"

module PlaceOS::Model
  # See: https://github.com/omniauth/omniauth-oauth2
  class OAuthAuthentication < ModelBase
    include PlaceOS::Model::Timestamps

    table :oauth_strat
    Credentials.encrypted_fields "oauth_strat"

    include History::Tracked
    history_redact :client_secret

    attribute name : String, sanitize: :text, es_subfield: "keyword"

    # The client ID configured for this application
    attribute client_id : String

    # The secret configured for this application
    attribute client_secret : String

    # Maps an expected key to a provided key i.e. {used_in_engine => used_by_remote}
    attribute info_mappings : Hash(String, String) = {} of String => String

    # Maps additional params to be added to the authorisation request
    attribute authorize_params : Hash(String, String) = {} of String => String

    # Security checks to be made on the returned data
    attribute ensure_matching : Hash(String, Array(String)) = {} of String => Array(String)

    # The HTTP URL of the SSO provider
    attribute site : String

    # The SSO providers URL for authorization, defaults to: `oauth/authorize`
    # Google is `/o/oauth2/auth`
    attribute authorize_url : String = "/oauth/authorize"

    # If not set it defaults to "post"
    attribute token_method : String = "post"

    # If not set it defaults to "request_body", others include "basic_auth"
    attribute auth_scheme : String = "request_body"

    # defaults to: `oauth/token` however google is: `/o/oauth2/token`
    attribute token_url : String = "/oauth/token"

    # Space separated scope strings
    # i.e. `https://www.googleapis.com/auth/devstorage.readonly https://www.googleapis.com/auth/prediction`
    attribute scope : String

    # URL to call with a valid token to obtain the users profile data (name, email etc)
    attribute raw_info_url : String?

    # Association
    ###############################################################################################

    belongs_to Authority, foreign_key: "authority_id"

    # Validation
    ###############################################################################################

    validates :name, presence: true
    validates :authority_id, presence: true

    # NOTE: required due to use of `JSON.mapping` macro by `active-model`
    macro finished
      # The client secret is never nil, so a null leaves it as it is, the same as
      # omitting it. Clients are not sent the secret and may echo back a null.
      def assign_attributes_from_json(json)
        json = json.read_string(json.read_remaining) if json.responds_to?(:read_remaining) && json.responds_to?(:read_string)
        if (fields = JSON.parse(json).as_h?) && fields["client_secret"]?.try(&.raw.nil?)
          fields.delete("client_secret")
          json = fields.to_json
        end
        previous_def(json)
      end
    end

    # Serialisation
    ###############################################################################################

    # What the API returns, the strategy without its credentials
    define_to_json :public, except: :client_secret, methods: :id
  end
end
