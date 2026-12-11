# Readiness guard (audit M5): a production process refuses to boot when a
# feature that writes Active Record encrypted data is switched on but the
# encryption keys are missing. Names the missing settings only — never values.
Rails.application.config.after_initialize do
  next unless Rails.env.production?

  features = []
  features << "API tokens (config/api_tokens.yml)" if OrganizationAccess::ApiTokens.configured_on?
  flags = OrganizationAccess::Identity::Flags
  features << "OTP flows (config/otp.yml)" if flags::FLOWS.any? { |flow| flags.global(flow) }
  next if features.empty? || EncryptionReadiness.ready?

  raise "Active Record encryption is not configured (missing: #{EncryptionReadiness.missing.join(', ')}) " \
        "but #{features.join(', ')} is enabled. Add active_record_encryption.* to the credentials " \
        "(bin/rails db:encryption:init) or switch the feature off."
end
