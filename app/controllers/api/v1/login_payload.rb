module Api
  module V1
    # The signed-in user payload shared by the cookie login (/auth/login) and the
    # token sign-in (/auth/tokens). Moved verbatim from SessionsController; the
    # contract is pinned by the API characterization specs.
    module LoginPayload
      private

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
