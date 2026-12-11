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
  module RegistrationProfile
    OPERATIONS = %i[assign!].freeze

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
    end
  end
end
