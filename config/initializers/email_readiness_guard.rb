# Production email readiness (F1 / F2): refuses to boot on a sender outside
# 3asb.com, an enabled or live email channel without the Resend SMTP
# configuration in effect, or email sign-in on while the email channel is not
# live. Names settings only — never values.
# See lib/deployment/email_readiness_guard.rb.
Rails.application.config.after_initialize do
  Deployment::EmailReadinessGuard.check! if Deployment::EmailReadinessGuard.applies?
end
