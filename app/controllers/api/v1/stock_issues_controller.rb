module Api
  module V1
    # Stock issues (read) — the Inventory → Stock Issues list and issue page.
    #
    # List: StockIssuePolicy#index? over StockIssuePolicy::Scope (the issue view
    # permissions, each in its own warehouse scope), without unfinished import
    # drafts, as the web list. Page: looked up like the web page — the view
    # permissions OR any issue operation's own permission, each in its own
    # warehouse scope (Inventory::WarehousePermissions.lookup) — then #show?.
    # Out-of-scope or another business's issue is a 404. Costs are shown as on
    # the web pages (effective cost per line; total). While the issue can still be
    # approved or confirmed, `availability` gives on-hand / reserved / available
    # per product — the figures the approval and confirmation services enforce.
    # Writes come in later slices through the existing services.
    class StockIssuesController < BaseController
      standard_api_contract!

      def index
        authorize StockIssue, :index?
        status = params[:workflow_status].presence
        return bad_request if status && !StockIssue.statuses.key?(status)
        return bad_request if params[:status].present? && %w[active voided].exclude?(params[:status])

        from = date_param(:from)
        to   = date_param(:to)
        return bad_request if from == :invalid || to == :invalid

        issues = policy_scope(StockIssue).excluding_incomplete_imports
                 .for_warehouse(params[:warehouse_id]).for_branch(params[:branch_id]).for_status(status)
                 .for_creator(params[:created_by_id]).for_approver(params[:approved_by_id]).for_issuer(params[:issued_by_id])
                 .on_or_after(from).on_or_before(to).search(params[:q])
                 .recent.includes(:warehouse, :branch, :created_by, items: :product)
        issues = issues.active if params[:status] == "active"
        issues = issues.voided if params[:status] == "voided"
        issues, pagination = paginate_if_requested(issues)

        render_api_success(issues.map { summary(_1) }, meta: pagination ? { pagination: pagination } : {})
      end

      def show
        permissions = ::Inventory::WarehousePermissions.lookup(:stock_issue, :show)
        issue = StockIssuePolicy::Scope.new(current_user, StockIssue).resolve_for(permissions)
                                       .includes(:warehouse, :branch, :created_by, :submitted_by, :approved_by, :rejected_by,
                                                 :issued_by, :cancelled_by, :voided_by, items: :product)
                                       .find(params[:id])
        authorize issue
        render_api_success(detail(issue))
      end

      private

      def bad_request = render_api_error(:bad_request, message: I18n.t("api.errors.bad_request"))

      def date_param(name)
        return nil if params[name].blank?

        Date.iso8601(params[name].to_s)
      rescue ArgumentError, Date::Error
        :invalid
      end

      def summary(issue)
        {
          id: issue.id, issue_number: issue.issue_number, issued_on: issue.issued_on.iso8601,
          status: issue.status, voided: issue.voided?, workflow: issue.workflow,
          warehouse: { id: issue.warehouse.id, name: issue.warehouse.name },
          branch: issue.branch && { id: issue.branch.id, name: issue.branch.name },
          issue_reason: issue.issue_reason, cost_attribution: issue.cost_attribution,
          created_by: person(issue.created_by), total_value: issue.total_value.to_d.to_s,
          created_at: issue.created_at.iso8601
        }
      end

      def detail(issue)
        summary(issue).merge(
          notes: issue.notes, issue_reason_note: issue.issue_reason_note, warehouse_source: issue.warehouse_source,
          submitted_by: person(issue.submitted_by), submitted_at: issue.submitted_at&.iso8601,
          approved_by: person(issue.approved_by), approved_at: issue.approved_at&.iso8601,
          rejected_by: person(issue.rejected_by), rejected_at: issue.rejected_at&.iso8601, rejection_reason: issue.rejection_reason,
          issued_by: person(issue.issued_by), issued_at: issue.issued_at&.iso8601,
          cancelled_by: person(issue.cancelled_by), cancelled_at: issue.cancelled_at&.iso8601,
          cancellation_reason: issue.cancellation_reason,
          voided_by: person(issue.voided_by), voided_at: issue.voided_at&.iso8601, void_reason: issue.void_reason,
          items: issue.items.sort_by(&:id).map do |item|
            { id: item.id, product: { id: item.product.id, name: item.product.name, sku: item.product.sku },
              quantity: item.quantity.to_d.to_s, unit_of_measure: item.unit_of_measure,
              entered_quantity: item.entered_quantity&.to_d&.to_s,
              unit_cost: item.effective_unit_cost&.to_d&.to_s, total_cost: item.effective_total_cost&.to_d&.to_s }
          end,
          availability: availability(issue)
        )
      end

      def availability(issue)
        return nil if issue.voided? || !(issue.draft? || issue.pending_approval? || issue.approved?)

        ::Inventory::StockAvailability.lines_for(issue).map do |line|
          { product: { id: line.product.id, name: line.product.name }, requested: line.requested.to_d.to_s,
            on_hand: line.on_hand.to_d.to_s, reserved: line.reserved.to_d.to_s, available: line.available.to_d.to_s,
            shortfall: line.shortfall? }
        end
      end

      def person(user) = user && { id: user.id, full_name: user.full_name }
    end
  end
end
