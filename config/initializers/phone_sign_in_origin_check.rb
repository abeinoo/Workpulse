# Reports once, at boot, that APP_HOST does not give the approved public origin.
# Phone sign-in is then not offered (404); nothing else is affected.
Rails.application.config.after_initialize do
  if Rails.env.production? && !Deployment::BuildStep.asset_precompile?
    OrganizationAccess::Identity::PhoneSignInOrigin.report_misconfiguration
  end
end
