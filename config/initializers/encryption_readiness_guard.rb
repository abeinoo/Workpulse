# Readiness guard (audit M5; email sign-in added by F2): a production process
# refuses to boot when a feature that writes Active Record encrypted data is
# switched on but the encryption keys are missing (email sign-in: or fail an
# encrypt/decrypt round trip). Names settings only — never values.
# See lib/deployment/encryption_readiness_guard.rb.
Rails.application.config.after_initialize do
  Deployment::EncryptionReadinessGuard.check! if Deployment::EncryptionReadinessGuard.applies?
end
