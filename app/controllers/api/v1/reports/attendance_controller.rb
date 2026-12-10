module Api
  module V1
    module Reports
      class AttendanceController < BaseController
        # Branch visibility for this report follows the caller's configured data
        # scope, most specific first (mirrors ShiftAssignmentsController's
        # scope resolution for employee pickers).
        SCOPE_PERMISSIONS = %i[view_attendance view_employees].freeze

        before_action :require_manager!
        # Gated by require_manager! + BranchAccess, not a policy. Known gap: the
        # gate admits view_employees without view_attendance (permissions audit
        # 2026-11-28 F2) — fixing it is a separate, approved change.
        skip_api_authorization_check :summary,
                                     reason: "permission gate require_manager! + BranchAccess branch scope (no policy; F2 open)"

        def summary
          branch     = resolve_branch
          start_date = Date.parse(params[:start_date])
          end_date   = Date.parse(params[:end_date])

          result = ::Reports::AttendanceSummary.call(
            business:   current_business,
            branch:     branch,
            branch_ids: branch ? nil : authorized_branch_ids,
            start_date: start_date,
            end_date:   end_date
          )
          render_success(result)
        rescue ArgumentError => e
          render_error("Invalid date parameter: #{e.message}")
        end

        private

        # A requested branch must be in the caller's business AND within their
        # authorized branches; anything else is a 404. business_id is never
        # read from params — the business is always current_business.
        def resolve_branch
          return nil if params[:branch_id].blank?

          branches = current_business.branches
          branches = branches.where(id: authorized_branch_ids) unless authorized_branch_ids.nil?
          # to_s: a non-scalar branch_id (e.g. branch_id[]=…) is a 404, never a multi-branch find.
          branches.find(params[:branch_id].to_s)
        end

        # nil when the caller reaches every branch (owner, or an All Branches
        # scope) — they keep the business-wide report. Otherwise the branch ids
        # of the first held SCOPE_PERMISSIONS permission's branch scope
        # (OrganizationAccess::BranchAccess); [] when unresolvable.
        def authorized_branch_ids
          return @authorized_branch_ids if defined?(@authorized_branch_ids)

          grant = current_user.branch_access(*SCOPE_PERMISSIONS)
          @authorized_branch_ids = grant.all? ? nil : grant.branch_ids
        end
      end
    end
  end
end
