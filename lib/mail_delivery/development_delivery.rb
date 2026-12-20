require_relative "resend_smtp"

# Real email delivery in DEVELOPMENT, explicitly opted in
# (docs/operations/resend_email_configuration.md §9). Required by
# config/environments/development.rb only; test and production never use it.
#
#   DEVELOPMENT_EMAIL_DELIVERY  — blank (default): nothing changes, the fake
#                                 adapter stays and no email leaves the machine;
#                                 "resend": Resend SMTP through MailDelivery::ResendSmtp.
#   RESEND_API_KEY              — required with "resend" (a development-only key,
#                                 kept in the Git-ignored .env.development.local).
#   RESEND_FROM_EMAIL           — optional; defaults to MailDelivery::DEFAULT_SENDER.
# Any other value, or "resend" without a key, stops the boot with a message
# naming the variable (never a value).
module MailDelivery
  module DevelopmentDelivery
    VARIABLE = "DEVELOPMENT_EMAIL_DELIVERY".freeze

    module_function

    def resend?(env = ENV)
      value = env[VARIABLE].to_s.strip
      return false if value.empty?
      return true if value == "resend"

      raise ResendSmtp::ConfigurationError, "#{VARIABLE} must be blank or \"resend\""
    end

    # The Resend configuration when opted in, else nil.
    def configuration(env = ENV)
      return nil unless resend?(env)

      if env["RESEND_API_KEY"].to_s.strip.empty?
        raise ResendSmtp::ConfigurationError,
              "#{VARIABLE}=resend needs RESEND_API_KEY (set it in .env.development.local, which Git ignores)"
      end

      ResendSmtp.from_env(env)
    end
  end
end
