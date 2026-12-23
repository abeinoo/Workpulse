# Reports once, at boot, that the production trusted origin (config/phone_sign_in.yml)
# is not a plain https origin.
# Phone sign-in is then not offered (404); nothing else is affected.
Rails.application.config.after_initialize do
  if Rails.env.production? && !Deployment::BuildStep.asset_precompile?
    OrganizationAccess::Identity::PhoneSignInOrigin.report_misconfiguration
  end
end
