module Api
  module V1
    # Branches (locations) of the caller's business — the Locations admin
    # screen's workflows (manage_branches, BranchPolicy). Every write goes
    # through the existing Organization & Access services, which lock, re-check
    # authorization and write the audit entries:
    #   create / update   OrganizationAccess::CreateBranch / UpdateBranch
    #   deactivate        OrganizationAccess::DeactivateBranch  (reason required)
    #   reactivate        OrganizationAccess::ReactivateBranch
    #   destroy           OrganizationAccess::DeleteBranch      (reason required;
    #                     never-used branches only — otherwise deactivate)
    # `active` is never a writable attribute: deactivation / reactivation have
    # their own actions. POS terminals and the location's associated warehouse
    # are managed on the web screens (not part of this API).
    class BranchesController < BaseController
      standard_api_contract!

      LIST_QUERY = Api::ListQuery.new(
        filters: {
          active:      { column: Branch.arel_table[:active], type: :boolean },
          branch_type: { column: Branch.arel_table[:branch_type], type: :enum, values: Branch.branch_types.values }
        },
        sorts: {
          "name"       => Branch.arel_table[:name],
          "created_at" => Branch.arel_table[:created_at]
        },
        default_sort: "name",
        tiebreaker:   Branch.arel_table[:id],
        search:       [ Branch.arel_table[:name] ]
      )

      ATTRIBUTES = %i[name address phone_number branch_type geolocation_enabled latitude longitude radius_meters].freeze

      # Lifecycle refusals: the code and status a client acts on.
      LIFECYCLE_ERRORS = {
        reason_required:    :validation_failed,
        already_active:     :conflict,
        already_inactive:   :conflict,
        last_active_branch: :business_rule_violation,
        has_history:        :business_rule_violation
      }.freeze

      before_action :set_branch, only: %i[show update destroy deactivate reactivate]

      def index
        authorize Branch
        branches = LIST_QUERY.apply(policy_scope(Branch), params)
        branches, pagination = paginate_if_requested(branches)
        render_api_success(BranchSerializer.many(branches), meta: pagination ? { pagination: pagination } : {})
      end

      def show
        authorize @branch
        render_api_success(BranchSerializer.one(@branch))
      end

      def create
        authorize Branch
        result = OrganizationAccess::CreateBranch.new(actor: current_user, attributes: branch_params.to_h).call
        respond_with(result, status: :created)
      end

      def update
        authorize @branch
        result = OrganizationAccess::UpdateBranch.new(@branch.id, actor: current_user, attributes: branch_params.to_h).call
        respond_with(result)
      end

      def deactivate
        authorize @branch
        respond_with(OrganizationAccess::DeactivateBranch.new(@branch.id, actor: current_user, reason: params[:reason]).call)
      end

      def reactivate
        authorize @branch
        respond_with(OrganizationAccess::ReactivateBranch.new(@branch.id, actor: current_user, reason: params[:reason]).call)
      end

      def destroy
        authorize @branch
        result = OrganizationAccess::DeleteBranch.new(@branch.id, actor: current_user, reason: params[:reason]).call
        return render_api_success({ id: @branch.id, deleted: true }) if result.ok?

        respond_with(result)
      end

      private

      def set_branch
        @branch = policy_scope(Branch).find(params[:id])
      end

      def branch_params
        params.require(:branch).permit(*ATTRIBUTES)
      end

      def respond_with(result, status: :ok)
        return render_api_success(BranchSerializer.one(result.record.reload), status: status) if result.ok?

        case result.error
        when :not_authorized then render_api_error(:forbidden)
        when :invalid        then render_validation_errors(result.record)
        else
          code = LIFECYCLE_ERRORS.fetch(result.error, :business_rule_violation)
          render_api_error(code, message: I18n.t("admin.branches.lifecycle.errors.#{result.error}",
                                                 reason: result.try(:message), default: nil))
        end
      end
    end
  end
end
