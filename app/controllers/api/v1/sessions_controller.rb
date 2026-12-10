module Api
  module V1
    class SessionsController < BaseController
      skip_before_action :authenticate_user!, only: [:create]
      skip_api_authorization_check :create, :destroy,
                                   reason: "authentication flow: signs the caller's own session in or out; no record access"

      # Brute-force protection (docs/api/conventions.md → "Rate limiting").
      # Per login identifier (hashed, so no email/phone lands in cache keys) and
      # a looser per-IP cap sized for a whole salon behind one Wi-Fi address.
      rate_limit to: 10, within: 5.minutes, only: :create, name: "login-identifier",
                 by:    :login_rate_limit_key,
                 with:  -> { render_rate_limited(retry_after: 5.minutes) },
                 store: Api::RateLimitStore
      rate_limit to: 60, within: 1.minute, only: :create, name: "login-ip",
                 with:  -> { render_rate_limited(retry_after: 1.minute) },
                 store: Api::RateLimitStore

      def create
        user = find_user(session_params[:login].to_s.strip)

        if user&.active? && user.valid_password?(session_params[:password])
          sign_in(user)
          render_success(user_payload(user))
        else
          render_error("Invalid credentials", status: :unauthorized)
        end
      end

      def destroy
        sign_out(current_user)
        render_success({ message: "Logged out successfully" })
      end

      private

      def find_user(login)
        if login.include?("@")
          User.find_by("LOWER(email) = ?", login.downcase)
        else
          User.find_by_phone_login(login)
        end
      end

      def login_rate_limit_key
        session_param = params[:session]
        login = (session_param.respond_to?(:key?) ? session_param[:login] : nil).to_s.strip.downcase
        # Equivalent phone formats reach the same account, so they share one
        # bucket — rotating "01…" / "+20…" / "20…" must not reset the limit.
        login = PhoneNumber.comparison_key(login) || login unless login.include?("@")
        "#{request.remote_ip}:#{Digest::SHA256.hexdigest(login)}"
      end

      def session_params
        params.require(:session).permit(:login, :password)
      end

      def user_payload(user)
        {
          id:             user.id,
          first_name:     user.first_name,
          last_name:      user.last_name,
          email:          user.email,
          phone_number:   user.phone_number,
          role:           user.owner? ? "owner" : "staff",
          # Extra admin/management capabilities granted via PermissionRole.
          # An empty array does NOT mean no access — all authenticated users
          # have the self_service capabilities listed below by default.
          permissions:    OrganizationAccess::Authorization.granted_permissions(user),
          # Kept for existing mobile clients (contract unchanged): branch and
          # area manager assignments were removed on 2026-12-06 — branch access
          # now comes only from Permission Role branch scopes — so both are
          # always false. Do not remove or rename them.
          manages_area:   false,
          manages_branch: false,
          business_id:    user.business_id,
          # Self-service capabilities available to every authenticated employee.
          # These are always true regardless of PermissionRole assignment.
          self_service: {
            can_create_requests:     true,
            can_view_own_attendance: true,
            can_view_own_payroll:    true,
            can_check_in:            user.allow_mobile_attendance?
          },
          checkin_branch_ids: ShiftAssignment.current
                                             .where(user: user)
                                             .pluck(:branch_id)
                                             .compact
                                             .uniq
        }
      end
    end
  end
end
