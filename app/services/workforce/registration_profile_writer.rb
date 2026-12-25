module Workforce
  # Workforce implementation of OrganizationAccess::RegistrationProfile: stages
  # the self-registered employee's names (Workforce-stewarded profile columns)
  # on the account record built by Organization & Access. For a link request
  # nothing else of the profile is set — the administrator completes it later.
  # For a directory request, the applicant's own employee data is staged
  # through the Employee Add Request's whitelist (EmployeeAttributes), and the
  # ID photos are copied the same way an approved Employee Add Request's are.
  module RegistrationProfileWriter
    module_function

    def assign!(user, first_name:, last_name:)
      user.first_name = first_name.to_s.strip
      user.last_name  = last_name.to_s.strip
      user
    end

    # hire_date is the reviewer's (an applicant never submits one).
    def assign_employee_data!(user, profile:, hire_date:)
      # Login fields stay Organization & Access's (OrganizationAccess::Accounts).
      user.assign_attributes(EmployeeDataRequests::EmployeeAttributes.for(profile).except(:phone_number))
      user.hire_date = hire_date
      EmployeeDataRequests::EmployeeAttributes.copy_documents(profile, user)
      user
    end

    def employee_rule_errors(profile, business_id:)
      EmployeeDataRequests::EmployeeAttributes.employee_rule_errors(profile, business_id: business_id, include_uniqueness: false)
    end

    def verification_checks(profile, today:)
      EmployeeDataRequests::VerificationChecks.for(profile, today: today)
    end
  end
end
