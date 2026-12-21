require Rails.root.join("lib/mail_delivery/resend_smtp").to_s

module Deployment
  # Production email readiness (F1 and F2, 2026-12-21;
  # docs/operations/resend_email_configuration.md). A production process
  # refuses to boot when:
  #   * the email sender is not an address at MailDelivery::SENDER_DOMAIN;
  #   * the email channel is enabled or live (config/messaging.yml) while the
  #     Resend SMTP configuration is not in effect — RESEND_API_KEY unset, or
  #     ActionMailer not using exactly the Resend settings (never its
  #     localhost:25 default);
  #   * email sign-in is on (config/authentication.yml email_otp) while the email
  #     channel is not live — a combination that could only answer 404.
  # With the channel off and email sign-in off (the committed production
  # defaults) only the sender check applies. Messages name settings only —
  # never values. Wired in config/initializers/email_readiness_guard.rb.
  module EmailReadinessGuard
    class NotReady < StandardError; end

    module_function

    # Not during the image build's asset step (Deployment::BuildStep): it has no runtime secrets.
    def applies?(env: Rails.env, build_step: BuildStep.asset_precompile?) = env.production? && !build_step

    # Every problem found, as a message naming settings only.
    def problems(channel: Messaging::Config.channel("email"), mailer: ActionMailer::Base, env: ENV,
                 email_sign_in: OrganizationAccess::Identity::SignInMethods.config[:email_otp] == true)
      found = []
      senders = [ MailDelivery.sender(env), channel.sender ].compact.map(&:to_s).uniq
      unless senders.all? { |sender| MailDelivery.sender_domain_allowed?(sender) }
        found << "the email sender (RESEND_FROM_EMAIL, or MailDelivery::DEFAULT_SENDER when blank) must be an " \
                 "address at #{MailDelivery::SENDER_DOMAIN}"
      end

      if channel.adapter_name == "email" && (channel.enabled? || channel.live_flag)
        if env["RESEND_API_KEY"].to_s.strip.empty?
          found << "the email channel is enabled or live (config/messaging.yml) but RESEND_API_KEY is not set"
        elsif !MailDelivery::ResendSmtp.effective?(mailer, env)
          found << "the email channel is enabled or live (config/messaging.yml) but ActionMailer is not using the " \
                   "Resend SMTP configuration (RESEND_SMTP_ADDRESS / RESEND_SMTP_PORT / RESEND_SMTP_USERNAME)"
        end
      end

      if email_sign_in && !channel.live?
        found << "email sign-in is on (config/authentication.yml email_otp) but the email channel is not live " \
                 "(config/messaging.yml enabled + live, with the Resend SMTP configuration in effect)"
      end
      found
    end

    def check!(**inputs)
      found = problems(**inputs)
      return if found.empty?

      raise NotReady, "Refusing to start: #{found.join('; ')}."
    end
  end
end
