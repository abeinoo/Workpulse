module OrganizationAccess
  # Organization & Access contract for the employee profile fields a
  # self-registration approval sets on the new account (OTP P6, D4;
  # docs/architecture/otp_verification_architecture.md §3).
  #
  # The account row (business, login identifier) is Organization & Access
  # data; first and last name are Workforce profile columns (module-boundaries
  # §3.2). Organization & Access cannot depend on Workforce, so it defines WHAT
  # it needs here and Workforce implements it, registered at boot
  # (config/initializers/organization_access_registration_profile.rb).
  #
  # A provider must respond to:
  #   assign!(user, first_name:, last_name:)
  #     — stage the registrant's profile fields on the unsaved account record;
  #       the caller saves it inside its own transaction.
  #   assign_employee_data!(user, profile:, hire_date:)
  #     — stage a directory applicant's employee data (a
  #       RegistrationRequestProfile: names, national ID, dates, address,
  #       emergency contact), the hire date the reviewer entered at approval,
  #       and copies of their ID photos on the unsaved
  #       account record. Never the login fields (the caller's) and never any
  #       employment configuration (branch, role, salary, shifts, payroll).
  #   employee_rule_errors(profile, business_id:)
  #     — the employee model's errors for that data, as [field, type, options],
  #       WITHOUT uniqueness errors (an applicant never learns whether an
  #       account exists, D7).
  #   verification_checks(profile, today:)
  #     — the reviewer's advisory consistency checks on that data.
  module RegistrationProfile
    OPERATIONS = %i[assign! assign_employee_data! employee_rule_errors verification_checks].freeze

    class NotRegistered < StandardError; end

    class << self
      def register(provider)
        missing = OPERATIONS.reject { |operation| provider.respond_to?(operation) }
        raise ArgumentError, "#{provider} does not implement #{missing.join(', ')}" if missing.any?

        @provider = provider
      end

      def provider
        @provider || raise(NotRegistered, "No OrganizationAccess::RegistrationProfile is registered")
      end

      def assign!(user, first_name:, last_name:)
        provider.assign!(user, first_name: first_name, last_name: last_name)
      end

      def assign_employee_data!(user, profile:, hire_date:)
        provider.assign_employee_data!(user, profile: profile, hire_date: hire_date)
      end

      def employee_rule_errors(profile, business_id:)
        provider.employee_rule_errors(profile, business_id: business_id)
      end

      def verification_checks(profile, today:)
        provider.verification_checks(profile, today: today)
      end
    end
  end
end
