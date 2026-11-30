# The counting screen's auto-save: one product's counted quantity per request
# (POST /inventory/stock_counts/:stock_count_id/submissions, JSON). Authorizes
# exactly like the count sheet (find_count(:manage) + StockCountPolicy#update?)
# and hands over to Inventory::StockCountSubmitter,
# which re-checks the warehouse reach, the count's status and the row under
# its locks. Always answers JSON — never a redirect — so the screen can never
# mistake a refused or failed save for a saved one.
#
#   200  saved (or replayed: the same request / quantity was already stored)
#   409  the row changed meanwhile (stale revision, conflict) — with the stored row
#   422  refused (invalid quantity, …)
#   403 / 404  not authorized / not found
#   500  the database refused the write (reported) — never shown as saved
class Inventory::StockCountSubmissionsController < Inventory::BaseController
  CONFLICTS = %i[stale conflict].freeze

  rescue_from Pundit::NotAuthorizedError do
    render json: { ok: false, code: "forbidden", error: t("flash.not_authorized") }, status: :forbidden
  end
  # A statement the database refused (e.g. a constraint the code does not
  # expect): still JSON, so the screen shows the row as not saved with a clear
  # message instead of "server unreachable"; reported, never swallowed silently.
  rescue_from ActiveRecord::StatementInvalid do |exception|
    Rails.error.report(exception, handled: true, context: { controller: self.class.name, stock_count_id: params[:stock_count_id] })
    render json: { ok: false, code: "save_failed", error: t("inventory.stock_counts.errors.save_failed") },
           status: :internal_server_error
  end
  rescue_from ActiveRecord::RecordNotFound do
    render json: { ok: false, code: "not_found", error: t("inventory.stock_counts.errors.unknown_row") }, status: :not_found
  end

  def create
    @stock_count = find_inventory_document(StockCount, :stock_count, :manage, id: params[:stock_count_id])
    authorize @stock_count, :update?

    outcome = Inventory::StockCountSubmitter.new(
      stock_count_id: @stock_count.id, actor: current_user,
      item_id: submission_params[:item_id], product_id: submission_params[:product_id],
      counted_quantity: submission_params[:counted_quantity],
      client_request_id: submission_params[:client_request_id],
      expected_revision: submission_params[:expected_revision]
    ).call

    render json: payload(outcome), status: status_for(outcome)
  end

  private

  # The count stays out of reach without its warehouse's counting scope; the
  # inventory view gate is the count screens' own.
  def admitted_without_inventory_view? = policy(StockCount).index?

  # The workspace gate, answered as JSON instead of a redirect.
  def require_inventory_access!
    return if admitted_without_inventory_view?
    return if current_user.can?(:manage_inventory) || current_user.can?(:view_inventory_reports)

    raise Pundit::NotAuthorizedError
  end

  def submission_params
    @submission_params ||= params.permit(:item_id, :product_id, :counted_quantity, :client_request_id, :expected_revision)
  end

  def status_for(outcome)
    return :ok if outcome.ok?

    CONFLICTS.include?(outcome.code) ? :conflict : :unprocessable_entity
  end

  def payload(outcome)
    body = { ok: outcome.ok?, replayed: outcome.replayed == true }
    body.merge!(code: outcome.code.to_s, error: outcome.error) unless outcome.ok?
    body[:item] = item_json(outcome.item, outcome.submission) if outcome.item
    body
  end

  def item_json(item, submission)
    submission ||= item.submissions.last
    {
      id: item.id, product_id: item.product_id, counted: item.counted?, physical: item.physical?,
      counted_quantity: helpers.inventory_quantity(item.counted_quantity),
      system_quantity: helpers.inventory_quantity(item.system_quantity),
      difference: item.difference&.then { |d| helpers.inventory_signed_quantity(d) },
      difference_sign: item.difference.nil? ? nil : item.difference.to_d <=> 0,
      revision: submission&.revision.to_i,
      counted_at: item.counted_at && l(item.counted_at, format: :long),
      counted_by: submission&.submitted_by&.full_name
    }
  end
end
