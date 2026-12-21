module Api
  module V1
    # GET /api/v1/me — the signed-in user's own context, for clients (React Web,
    # React Native) to set up navigation and show the right actions.
    #
    # Everything here is RESOLVED by the backend exactly as authorization
    # resolves it — effective permissions (an owner holds every permission),
    # each scopable permission's own scope and the branches / warehouses it
    # reaches — so a client never re-derives access rules. It is a convenience
    # for the UI only: every action is still authorized by Rails.
    #
    # Contains only the user's own data and their business's display settings;
    # no secrets, no other users.
    class MeSerializer
      # session.realm by what identified the request (phone_otp_sign_in.md §8.7).
      REALMS = { "bearer" => "token", "phone_cookie" => "api_cookie" }.freeze

      def self.one(user, request_locale:, api_session: nil, credential_source: nil)
        new(user, request_locale: request_locale, api_session: api_session, credential_source: credential_source).as_json
      end

      def initialize(user, request_locale:, api_session:, credential_source:)
        @user           = user
        @business       = user.business
        @request_locale = request_locale
        @api_session    = api_session
        @realm          = REALMS.fetch(credential_source, "cookie")
      end

      def as_json
        {
          user:     user_json,
          employee: employee_json,
          business: business_json,
          access:   access_json,
          session:  session_json,
          features: features_json
        }
      end

      private

      attr_reader :user, :business

      def user_json
        {
          id:                  user.id,
          first_name:          user.first_name,
          last_name:           user.last_name,
          full_name:           user.full_name,
          email:               user.email,
          phone_number:        user.phone_number,
          email_status:        user.email_status,
          phone_number_status: user.phone_number_status,
          preferred_locale:    user.preferred_locale,
          active:              user.active?,
          owner:               user.owner?
        }
      end

      def employee_json
        current_branch = user.effective_branch_on(business_date)
        {
          employee_code:           user.employee_code,
          job_title:               user.job_title,
          department:              user.department && { id: user.department.id, name: user.department.name },
          hire_date:               user.hire_date&.iso8601,
          current_branch:          current_branch && { id: current_branch.id, name: current_branch.name },
          checkin_branch_ids:      user.shift_assignments.current.distinct.pluck(:branch_id).compact.sort,
          allow_mobile_attendance: user.allow_mobile_attendance?
        }
      end

      def business_json
        {
          id:                      business.id,
          name:                    business.name,
          timezone:                business.timezone,
          default_locale:          business.default_locale,
          currency:                business.currency,
          business_day_start_hour: business.business_day_start_hour,
          business_date:           business_date.iso8601
        }
      end

      # Resolved by OrganizationAccess::EffectiveAccess (the Organization & Access
      # interface), exactly as authorization resolves it.
      # permissions: effective permission names (sorted). scopes: for every held
      # scopable permission, its branch or warehouse reach. branches: every
      # branch any held branch-scoped permission reaches (id, name, active).
      def access_json
        {
          role:            user.owner? ? "owner" : "staff",
          assigned_role:   access.role,
          permissions:     access.permissions,
          scopes:          access.scopes,
          branches:        reachable_branches,
          self_service:    {
            can_create_requests:     true,
            can_view_own_attendance: true,
            can_view_own_payroll:    true,
            can_check_in:            user.allow_mobile_attendance?
          }
        }
      end

      def session_json
        {
          realm:          @realm,
          api_session_id: @api_session&.public_id,
          locale:         @request_locale.to_s
        }
      end

      # Read-only facts about what the backend has switched on for this
      # business; nothing here can be changed through the API.
      def features_json
        {
          api_tokens: OrganizationAccess::ApiTokens.enabled?,
          otp:        OrganizationAccess::Identity::Flags::FLOWS.index_with do |flow|
            OrganizationAccess::Identity::Flags.enabled?(flow, business: business)
          end
        }
      end

      def access
        @access ||= OrganizationAccess::EffectiveAccess.for(user)
      end

      def reachable_branches
        return [] unless access.any_branch_scoped_permission?

        ids = access.reachable_branch_ids
        scope = Branch.where(business_id: business.id)
        scope = scope.where(id: ids) unless ids == :all
        scope.order(:name).map { |branch| { id: branch.id, name: branch.name, active: branch.active? } }
      end

      def business_date
        @business_date ||= BusinessDay.current(context: business)
      end
    end
  end
end
