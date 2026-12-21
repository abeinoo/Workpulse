# Resend SMTP settings for Action Mailer, PRODUCTION ONLY
# (docs/operations/resend_email_configuration.md). Required by
# config/environments/production.rb; development and test never use it.
#
# Built from environment variables set in the server's .env (passed by
# docker-compose.yml); nothing is hard-coded or committed:
#   RESEND_API_KEY        — the SMTP password (secret; absent = no SMTP at all)
#   RESEND_SMTP_USERNAME  — default "resend"
#   RESEND_SMTP_ADDRESS   — default "smtp.resend.com"
#   RESEND_SMTP_PORT      — 587 / 2587 (STARTTLS) or 465 / 2465 (implicit TLS); default 587
#   RESEND_FROM_EMAIL     — optional sender override; blank = MailDelivery::DEFAULT_SENDER
#                           (lib/mail_delivery/sender.rb, the one source of the sender)
#
# A key with an invalid port raises at boot (fail fast, naming the variable —
# never a value). The returned object never prints the key.
require_relative "sender"

module MailDelivery
  module ResendSmtp
    DEFAULT_ADDRESS  = "smtp.resend.com".freeze
    DEFAULT_USERNAME = "resend".freeze
    DEFAULT_PORT     = 587
    PORT_MODES       = { 587 => :starttls, 2587 => :starttls, 465 => :tls, 2465 => :tls }.freeze
    OPEN_TIMEOUT     = 5
    READ_TIMEOUT     = 10

    class ConfigurationError < StandardError; end

    Configuration = Data.define(:smtp_settings, :from) do
      def inspect = "#<MailDelivery::ResendSmtp::Configuration address=#{smtp_settings[:address]} port=#{smtp_settings[:port]} [password redacted]>"
      alias_method :to_s, :inspect
    end

    module_function

    # nil unless RESEND_API_KEY is set.
    def from_env(env = ENV)
      key = env["RESEND_API_KEY"].to_s.strip
      return nil if key.empty?

      port = port_from(env["RESEND_SMTP_PORT"])
      from = MailDelivery.sender(env)

      settings = {
        address:        presence(env["RESEND_SMTP_ADDRESS"]) || DEFAULT_ADDRESS,
        port:           port,
        user_name:      presence(env["RESEND_SMTP_USERNAME"]) || DEFAULT_USERNAME,
        password:       key,
        authentication: :plain,
        open_timeout:   OPEN_TIMEOUT,
        read_timeout:   READ_TIMEOUT
      }
      PORT_MODES.fetch(port) == :tls ? settings[:tls] = true : settings[:enable_starttls] = true
      Configuration.new(smtp_settings: settings.freeze, from: from)
    end

    # Whether the mailer's EFFECTIVE delivery is exactly the Resend SMTP
    # configuration this environment describes (F1, 2026-12-21): delivery
    # method :smtp and every Resend setting in place. Action Mailer's built-in
    # default (smtp to localhost:25) never qualifies, nor does anything when
    # RESEND_API_KEY is unset or RESEND_SMTP_PORT is invalid. Answers only
    # true / false; no setting or secret is returned or logged.
    def effective?(mailer, env = ENV)
      expected = from_env(env)
      return false if expected.nil? || mailer.delivery_method != :smtp

      actual = mailer.smtp_settings || {}
      expected.smtp_settings.all? { |setting, value| actual[setting] == value }
    rescue ConfigurationError
      false
    end

    def port_from(value)
      return DEFAULT_PORT if value.to_s.strip.empty?

      port = Integer(value.to_s.strip, 10)
      return port if PORT_MODES.key?(port)

      raise ConfigurationError, "RESEND_SMTP_PORT must be one of #{PORT_MODES.keys.sort.join(', ')}"
    rescue ArgumentError
      raise ConfigurationError, "RESEND_SMTP_PORT must be one of #{PORT_MODES.keys.sort.join(', ')}"
    end

    def presence(value)
      stripped = value.to_s.strip
      stripped.empty? ? nil : stripped
    end
  end
end
