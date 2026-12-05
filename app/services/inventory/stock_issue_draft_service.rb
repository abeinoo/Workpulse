module Inventory
  # Saves a NEW draft stock issue and logs its "create" audit entry. Never
  # touches stock; that only happens at confirmation
  # (Inventory::StockIssueConfirmationService). Edits go through
  # Inventory::StockIssueEditor.
  #
  # Enforced here, whoever the caller (Stock Issue & Quick Issue
  # authorization): create_stock_issues (or the trusted Quick Issue context —
  # see Inventory::StockIssueAuthorization.step_permitted?) AND the warehouse:
  # an active warehouse of the actor's business that the actor is authorized
  # to use (Inventory::IssueWarehouseReach). The warehouse id comes from the
  # caller and is never trusted — it is re-checked here. In the Quick Issue
  # context the "create" audit entry is mandatory (log_audit!): if it cannot
  # be written, AuditLoggable::AuditWriteFailed propagates and the Quick
  # Issue's transaction rolls back.
  class StockIssueDraftService
    include AuditLoggable

    Result = Struct.new(:ok, :issue, keyword_init: true) do
      def ok? = ok
    end

    # attribution: the caller's IssueAttribution::PARAMS (beneficiary_branch_id,
    # unallocated, unallocated_reason) — never trusted, resolved here.
    # require_choice: a central issue must name its beneficiary now (the Quick
    # Issue and import paths, which submit at once); a draft may wait.
    def initialize(issue, actor:, context: nil, audit_metadata: {}, attribution: {}, require_choice: false)
      @issue          = issue
      @actor          = actor
      @context        = context
      @audit_metadata = audit_metadata
      @attribution    = attribution.to_h.symbolize_keys.slice(*IssueAttribution::PARAMS)
      @require_choice = require_choice
    end

    def call
      new_record = @issue.new_record?
      return refuse(StockIssueAuthorization.message) unless StockIssueAuthorization.step_permitted?(@actor, :create, context: @context)

      reach = IssueWarehouseReach.for(@actor, operation: @context ? :quick_issue : :create)
      return refuse(reach.message) unless reach.issuable?(@issue.warehouse_id)

      @issue.warehouse_source = "selected" if new_record
      # Cost attribution (Inventory::IssueAttribution): the source warehouse's
      # owner, or the beneficiary / Unallocated the caller chose.
      warehouse   = Warehouse.find_by(id: @issue.warehouse_id, business_id: @actor.business_id)
      attribution = IssueAttribution.resolve(actor: @actor, warehouse: warehouse, require_choice: @require_choice, **@attribution)
      return refuse(attribution.error) unless attribution.ok?

      @issue.assign_attributes(attribution.attributes)
      return Result.new(ok: false, issue: @issue) unless @issue.save

      metadata = @audit_metadata.merge(attribution.attributes.compact)
      audit = { actor: @actor, auditable: @issue, action: new_record ? "create" : "update", metadata: metadata }
      @context ? log_audit!(**audit) : log_audit(**audit)
      Result.new(ok: true, issue: @issue)
    end

    private

    def refuse(message)
      @issue.errors.add(:base, message)
      Result.new(ok: false, issue: @issue)
    end
  end
end
