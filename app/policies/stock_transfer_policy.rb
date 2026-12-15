# Screen-level gates for Stock Transfers. The operation permissions come from
# Inventory::StockTransferAuthorization — the same rule every workflow service
# enforces itself — so a screen can never allow what its service refuses.
# Every write also needs the warehouses it acts on (checked here for an
# instance and again by the service — Inventory::WarehouseReach): both ends
# for creating, approving, editing, rejecting, cancelling and resolving; the
# SOURCE to dispatch; the DESTINATION to receive. Visibility (Scope) needs
# either end. `record` may be the class itself for a bare permission check, so
# status and warehouse guards only apply to an actual instance.
class StockTransferPolicy < ApplicationPolicy
  def index?  = permits?(:view)
  def show?   = index?

  # Create / edit / submit a draft.
  def create? = permits?(:create)
  def new?    = create?
  # Creating (owner decision 2026-11-29): the destination inside the create
  # scope; the source any operational warehouse of the business.
  def update? = create? && create_check { record.draft? && !record.voided? }
  def edit?   = update?
  def submit? = update?

  # Approval: the destination in the approve scope (both ends for a direct
  # transfer) — Inventory::StockTransferWorkflow.approval_ends (2026-11-29).
  def approve?      = permits?(:approve)      && approval_check { pending? }
  def edit_pending? = permits?(:edit_pending) && instance_check(:edit_pending) { pending? }
  def reject?       = permits?(:reject)       && instance_check(:reject) { pending? }
  def cancel?       = permits?(:cancel)       && instance_check(:cancel) { record.cancellable? }

  def dispatch? = permits?(:dispatch) && side_check(:source, :dispatch) { record.awaiting_dispatch? }
  def receive?  = permits?(:receive)  && side_check(:destination, :receive) { record.in_transit? }
  def resolve?  = permits?(:resolve)  && instance_check(:resolve) { record.discrepancy? }

  # The Transfers in Transit / Receiving workspace: anyone who dispatches,
  # receives or resolves (each list there is filtered by its own reach rule).
  def receiving? = permits?(:dispatch) || permits?(:receive) || permits?(:resolve)

  # The Transfer Approvals queue: approve_stock_transfers only (legacy broad
  # permissions never grant it). Which transfers it lists — both warehouses
  # reachable — is Inventory::PendingStockTransferApprovals.
  def approvals? = permits?(:approve)

  # Live source/destination figures for a transfer form or a pending transfer.
  def availability? = create? || permits?(:edit_pending) || permits?(:approve)

  # Drafts are cancelled, never deleted (audit-first).
  def destroy? = false

  # Voiding posts movements into BOTH warehouses (out of the destination, back
  # into the source), so the user must have access to both — not just to the
  # one endpoint that made the transfer visible to them (see Scope). The rule
  # is unchanged by the approval workflow (manage_inventory /
  # manage_stock_transfers); only an approved (posted) transfer has movements
  # to reverse. The class gate (record is the StockTransfer class) checks the
  # permission only.
  def void?
    return false unless Inventory::StockTransferAuthorization.permits_void?(user)
    return true unless record.is_a?(StockTransfer)

    record.approved? && both_warehouses_accessible?(Inventory::WarehousePermissions.transfer_void)
  end

  class Scope < ApplicationPolicy::Scope
    def resolve = resolve_for(Inventory::WarehousePermissions.transfers_visible)

    # The transfers with EITHER end inside `permissions`' own warehouse scopes
    # — the lookup of one action (Inventory::WarehousePermissions.lookup, P2);
    # the operation's policy then checks the ends it needs.
    def resolve_for(permissions)
      relation = scope.for_business(user.business)
      ids = user.inventory_warehouse_ids(*permissions)
      return relation if ids.nil?

      # A scoped user sees a transfer if EITHER endpoint is one of their warehouses.
      relation.where(source_warehouse_id: ids).or(relation.where(destination_warehouse_id: ids))
    end
  end

  private

  def permits?(operation) = Inventory::StockTransferAuthorization.permits?(user, operation)

  def pending? = record.pending_approval? && !record.voided?

  # Both ends reached for the operation's own permissions (configured
  # warehouse scopes of exactly those permissions decide — 2026-11-26).
  def instance_check(operation)
    return true unless record.is_a?(StockTransfer)

    both_warehouses_accessible?(Inventory::WarehousePermissions.transfer(operation)) && yield
  end

  def approval_check
    return true unless record.is_a?(StockTransfer)

    Inventory::StockTransferWorkflow.approves?(user, record) &&
      Inventory::StockTransferAuthorization.may_approve_own?(user, record) && yield
  end

  # Draft editing / submitting: StockTransferWorkflow.create_reaches? on the
  # stored ends (destination reached, source of the business).
  def create_check
    return true unless record.is_a?(StockTransfer)
    return false unless record.business_id == user.business_id

    Inventory::StockTransferWorkflow.create_reaches?(user, record.source_warehouse_id, record.destination_warehouse_id) && yield
  end

  # One end only: :source (dispatch) or :destination (receipt).
  def side_check(side, operation)
    return true unless record.is_a?(StockTransfer)
    return false unless record.business_id == user.business_id

    ids = user.inventory_warehouse_ids(*Inventory::WarehousePermissions.transfer(operation))
    warehouse_id = side == :source ? record.source_warehouse_id : record.destination_warehouse_id
    (ids.nil? || ids.include?(warehouse_id)) && yield
  end

  # Both endpoints inside the scope of ONE of `permissions` (P5.1, owner
  # decision 2026-11-28): the scopes of different permissions are never
  # combined to cover the two ends. nil from inventory_warehouse_ids = the
  # owner, every warehouse of their business.
  def both_warehouses_accessible?(permissions)
    return false unless record.business_id == user.business_id

    Array(permissions).uniq.any? do |permission|
      ids = user.inventory_warehouse_ids(permission)
      ids.nil? || (ids.include?(record.source_warehouse_id) && ids.include?(record.destination_warehouse_id))
    end
  end
end
