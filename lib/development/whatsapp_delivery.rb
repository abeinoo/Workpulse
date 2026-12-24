require "phonelib"

module Development
  # Real WhatsApp delivery in DEVELOPMENT, explicitly opted in, for a local
  # end-to-end test against a Meta WhatsApp Cloud API TEST phone number.
  # Test and production never use it: outside development every method answers
  # "off" whatever the environment holds.
  #
  #   DEVELOPMENT_WHATSAPP_DELIVERY  blank (default): nothing changes — the
  #                                  whatsapp channel stays on the fake adapter and
  #                                  Messaging::Adapters::MetaWhatsapp never reaches
  #                                  the network; "meta": the channel uses the Meta
  #                                  adapter (config/messaging.yml).
  #
  # Recipients: any valid canonical E.164 number (+<country><number>); anything
  # else is refused before any network request. There is no local allow-list:
  # Meta's test account accepts only the recipients registered on it and
  # rejects every other one (error 131030, recorded as "meta:131030", a
  # recipient failure), which stays authoritative.
  #
  # With "meta", the Meta credentials must come from the development-only
  # credentials file (config/credentials/development.yml.enc, its own key),
  # never from config/credentials.yml.enc, which every environment shares and
  # which holds the production values. Any other value, or the shared
  # credentials file, is refused with an error naming the variable or file.
  module WhatsappDelivery
    VARIABLE         = "DEVELOPMENT_WHATSAPP_DELIVERY".freeze
    CREDENTIALS_FILE = "config/credentials/development.yml.enc".freeze
    API_VERSION      = "v27.0".freeze
    E164             = /\A\+[1-9]\d{6,14}\z/

    class ConfigurationError < StandardError; end

    module_function

    # Opted in: development, and the variable is exactly "meta".
    def enabled?(env: ENV, rails_env: Rails.env)
      return false unless rails_env.to_s == "development"

      value = env[VARIABLE].to_s.strip
      return false if value.empty?
      raise ConfigurationError, "#{VARIABLE} must be blank or \"meta\"" unless value == "meta"

      true
    end

    # The phone channels' country list in development (config/messaging.yml;
    # sms and whatsapp must match, M-1): every ISO country Phonelib knows when
    # opted in — no local restriction — else [] (not live, as before).
    def allowed_countries(env: ENV, rails_env: Rails.env)
      return [] unless enabled?(env: env, rails_env: rails_env)

      Phonelib.phone_data.keys.grep(/\A[A-Z]{2}\z/).sort
    end

    # A syntactically valid, canonical E.164 number.
    def valid_recipient?(number)
      value = number.to_s
      return false unless value.match?(E164)

      phone = Phonelib.parse(value)
      phone.valid? && phone.e164 == value
    end

    # The Meta credentials this process reads come from the development-only file.
    def development_credentials?(application: Rails.application)
      path = Pathname(application.config.credentials.content_path.to_s).expand_path
      path == application.root.join(CREDENTIALS_FILE).expand_path && path.exist?
    end

    # Whether the Meta adapter may reach the network from this development
    # process: opted in, on development credentials. Raises (naming the file)
    # when opted in on the shared credentials.
    def network_allowed?(env: ENV, rails_env: Rails.env, application: Rails.application)
      return false unless enabled?(env: env, rails_env: rails_env)
      return true if development_credentials?(application: application)

      raise ConfigurationError, "#{VARIABLE}=meta needs #{CREDENTIALS_FILE} " \
                                "(bin/rails credentials:edit --environment development); " \
                                "the shared config/credentials.yml.enc is never used for it"
    end
  end
end
