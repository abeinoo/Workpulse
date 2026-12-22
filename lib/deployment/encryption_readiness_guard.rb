module Deployment
  # Readiness guard (audit M5; email sign-in added by F2, 2026-12-21): a
  # production process refuses to boot when a feature that writes Active Record
  # encrypted data is switched on but the encryption keys are missing. Email
  # sign-in additionally requires the keys to pass a real encrypt/decrypt round
  # trip (EncryptionReadiness.verified?). Messages name settings only — never
  # values. Wired in config/initializers/encryption_readiness_guard.rb.
  module EncryptionReadinessGuard
    class NotReady < StandardError; end

    API_TOKENS    = "API tokens (config/api_tokens.yml)".freeze
    OTP_FLOWS     = "OTP flows (config/otp.yml)".freeze
    EMAIL_SIGN_IN = "email sign-in (config/authentication.yml email_otp)".freeze

    module_function

    # Not during the image build's asset step (Deployment::BuildStep): it has no runtime secrets.
    def applies?(env: Rails.env, build_step: BuildStep.asset_precompile?) = env.production? && !build_step

    # The switched-on features that write encrypted data.
    def features
      flags = OrganizationAccess::Identity::Flags
      list = []
      list << API_TOKENS if OrganizationAccess::ApiTokens.configured_on?
      # Not phone sign-in: its switch is in the database, and this runs at boot,
      # also of bin/migrate, before the table exists. Switching it on checks
      # encryption instead (Identity::PhoneSignInGlobalSwitch).
      list << OTP_FLOWS if (flags::FLOWS - [ flags::PHONE_SIGN_IN ]).any? { |flow| flags.global(flow) }
      list << EMAIL_SIGN_IN if OrganizationAccess::Identity::SignInMethods.config[:email_otp] == true
      list
    end

    def check!(features: self.features, readiness: EncryptionReadiness)
      return if features.empty?

      unless readiness.ready?
        raise NotReady, "Active Record encryption is not configured (missing: #{readiness.missing.join(', ')}) " \
                        "but #{features.join(', ')} is enabled. Add active_record_encryption.* to the credentials " \
                        "(bin/rails db:encryption:init) or switch the feature off."
      end
      return unless features.include?(EMAIL_SIGN_IN)
      return if readiness.verified?

      raise NotReady, "Active Record encryption keys are present but failed verification (encrypt/decrypt round trip) " \
                      "while #{EMAIL_SIGN_IN} is enabled. Check active_record_encryption.* in the credentials " \
                      "or switch email sign-in off."
    end
  end
end
