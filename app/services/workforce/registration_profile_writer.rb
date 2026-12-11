module Workforce
  # Workforce implementation of OrganizationAccess::RegistrationProfile: stages
  # the self-registered employee's names (Workforce-stewarded profile columns)
  # on the account record built by Organization & Access. Nothing else of the
  # profile is set — the administrator completes it later.
  module RegistrationProfileWriter
    module_function

    def assign!(user, first_name:, last_name:)
      user.first_name = first_name.to_s.strip
      user.last_name  = last_name.to_s.strip
      user
    end
  end
end
