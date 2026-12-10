# Composition root for the OrganizationAccess::RegistrationProfile contract
# (OTP P6): Organization & Access defines it, Workforce implements it. Wired
# here so neither domain names the other. to_prepare re-registers after a code
# reload in development.
Rails.application.config.to_prepare do
  OrganizationAccess::RegistrationProfile.register(Workforce::RegistrationProfileWriter)
end
