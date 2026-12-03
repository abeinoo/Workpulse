module Inventory
  # The single entry point for a warehouse's own lifecycle: create a
  # warehouse FOR A LOCATION (the only way a warehouse is created, 2026-12-03 —
  # never independently; the transit warehouse is the system's own,
  # Inventory::TransitWarehouse), keep an OWNED (legacy kind "branch") warehouse's name in step
  # with its location, classify an unclassified one, update its descriptive
  # attributes, and delete a genuinely empty one. A location never provisions
  # or deletes a warehouse (Locations redesign, 2026-12-03); the optional
  # association is Inventory::LocationWarehouseAssociation's. Every operation
  # is authorized (WarehousePolicy; the rename by the location lifecycle's
  # BranchPolicy — records are loaded
  # inside the actor's business), runs in one transaction and writes a
  # fail-closed audit entry (log_audit!) in that same transaction — so an
  # entry can never claim a change that rolled back, and a change whose audit
  # cannot be written does not happen.
  #
  # Structural identity (business, kind, owning branch) is set once and never
  # changed: classify only fills a NULL kind, update only accepts name /
  # description / status, and the model refuses any other structural change
  # (Warehouse#structural_identity_unchanged).
  #
  #   manager = Inventory::WarehouseManager.new(actor: user)
  #   manager.create_for_location(location: branch, name: "Main")  # LocationWarehouseAssociation only
  #   manager.rename_branch_warehouse(branch: branch)     # branch rename only
  #   manager.classify(warehouse_id: 1, kind: "branch", branch_id: 3, reason: "…")  # kind NULL only
  #   manager.update(warehouse_id: 7, name: "Renamed")
  #   manager.destroy(warehouse_id: 7, reason: "Created by mistake")
  class WarehouseManager
    include AuditLoggable

    Result = Struct.new(:ok, :warehouse, :error, :code, :blockers, keyword_init: true) do
      def ok? = ok
    end

    # Everything that keeps a warehouse: one entry per foreign key that
    # references warehouses (all Inventory & Purchasing tables). Coverage is
    # pinned by spec — a new reference to warehouses fails it until listed.
    # stock_issues also covers reservations (an approved issue reserves stock).
    REFERENCES = {
      inventory_movements:        ->(id) { InventoryMovement.where(warehouse_id: id) },
      stock_issues:               ->(id) { StockIssue.where(warehouse_id: id) },
      goods_receipts:             ->(id) { GoodsReceipt.where(warehouse_id: id) },
      stock_adjustments:          ->(id) { StockAdjustment.where(warehouse_id: id) },
      stock_counts:               ->(id) { StockCount.where(warehouse_id: id) },
      stock_count_submissions:    ->(id) { StockCountSubmission.where(warehouse_id: id) },
      stock_transfers:            ->(id) { StockTransfer.where(source_warehouse_id: id).or(StockTransfer.where(destination_warehouse_id: id)) },
      stock_issue_import_batches: ->(id) { StockIssueImportBatch.where(warehouse_id: id) },
      purchase_requests:          ->(id) { PurchaseRequest.where(warehouse_id: id) },
      purchase_request_items:     ->(id) { PurchaseRequestItem.where(source_warehouse_id: id) },
      product_warehouse_settings: ->(id) { ProductWarehouseSetting.where(warehouse_id: id) },
      # Retired employee warehouse assignments (no model since 2026-11-27): the
      # table and its foreign key stay until the prepared drop migration is
      # applied, so a warehouse it still references is not deletable.
      warehouse_assignments:      ->(id) { retained_history("warehouse_assignments", id) },
      # Retired warehouse → branch supply links (no model since 2026-12-02):
      # kept as history, so a warehouse they reference is not deletable.
      warehouse_branch_supplies:  ->(id) { retained_history("warehouse_branch_supplies", id) },
      # Retired packaging / unit-conversion history: the tables (and their
      # foreign keys to warehouses) are kept as history with no model, so they
      # are checked directly — a warehouse they reference is never deletable.
      inventory_packaging_entries:     ->(id) { retained_history("inventory_packaging_entries", id) },
      inventory_unit_conversion_lines: ->(id) { retained_history("inventory_unit_conversion_lines", id) }
    }.freeze

    # Referencing tables that a deletion clears instead of being blocked by:
    # a role's Selected Warehouses row (removing it only narrows that scope).
    CLEARED_ON_DELETE = %w[permission_role_warehouse_scopes].freeze

    # Rows of a model-less history table that reference warehouse `id`.
    def self.retained_history(table_name, id)
      table = Arel::Table.new(table_name)
      Warehouse.unscoped.from(table).where(table[:warehouse_id].eq(id))
    end

    UPDATABLE = %i[name description status].freeze
    # The row locks every branch-lifecycle warehouse operation (re)takes, in
    # this order: business, then branch (OrganizationAccess::CreateBranch::LOCK).
    BRANCH_LIFECYCLE_LOCK = "FOR NO KEY UPDATE".freeze
    # The kind of a warehouse created for a location: central, i.e. NOT owned
    # (kind "branch" + branch_id). Ownership drives Stock Issue attribution and
    # the Sales-only branch_warehouse access scope, so an owned warehouse would
    # grant access automatically; the location gets it by association only.
    CREATED_KIND = "central".freeze
    # The classification reason's limit (the same as other audit reasons, e.g.
    # DepositResponsibilityTransfer::REJECTION_REASON_MAX_LENGTH).
    CLASSIFICATION_REASON_MAX_LENGTH = 500
    KEEP = Object.new.freeze
    private_constant :KEEP

    def initialize(actor:)
      @actor = actor
    end

    # Creates a warehouse for a location — the only creation path (no warehouse
    # exists independently of a location, 2026-12-03). Called solely by
    # Inventory::LocationWarehouseAssociation, inside its transaction after it
    # has locked business -> location and checked BranchPolicy#update?; the
    # caller associates the new warehouse with the location in that same
    # transaction, so a warehouse never commits without its location.
    #
    # Kind central (CREATED_KIND), status active, no owning branch: creating
    # grants nobody access (role warehouse scopes decide, as for any warehouse).
    # Authorization: WarehousePolicy#create? (a warehouse-management
    # permission), re-checked here. A blank name takes the approved
    # "<Location Name> – المخزن". A savepoint (requires_new): a refusal rolls
    # back only this warehouse and its fail-closed "create" audit entry.
    def create_for_location(location:, name: nil, description: nil)
      return failure(:location_required) unless Warehouse.connection.transaction_open?
      return failure(:location_required) unless location&.persisted? && location.business_id == @actor.business_id
      return failure(:not_authorized) unless WarehousePolicy.new(@actor, Warehouse).create?

      warehouse = Warehouse.new(business_id: @actor.business_id, kind: CREATED_KIND, status: "active",
                                name: name.to_s.strip.presence || self.class.branch_warehouse_name(location),
                                description: description.to_s.strip.presence)
      Warehouse.transaction(requires_new: true) do
        persist_new!(warehouse, source: "location", location: location)
      end
      Result.new(ok: true, warehouse: warehouse)
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, AuditLoggable::AuditWriteFailed => e
      creation_failure(e, warehouse)
    end

    # The approved branch warehouse name: "<Branch Name> – المخزن".
    def self.branch_warehouse_name(branch) = "#{branch.name} – المخزن"

    # A renamed branch's warehouse takes the branch's new name, always
    # ("<Branch Name> – المخزن", 2026-12-02) — called by the branch rename
    # (OrganizationAccess::UpdateBranch through the contract's rename!), in the
    # caller's transaction under the business -> branch locks the location
    # lifecycle holds. The name is read from the locked branch row.
    # No branch warehouse yet, or already the right name: nothing is written.
    # A name another warehouse already uses fails (:name_taken) — the caller
    # rolls the rename back. Audited fail-closed ("rename", source
    # "branch_rename").
    def rename_branch_warehouse(branch:)
      return failure(:provisioning_outside_transaction) unless Warehouse.connection.transaction_open?
      return failure(:branch_not_found) unless branch&.persisted? && branch.business_id == @actor.business_id
      return failure(:branch_not_found) unless lock_branch_lifecycle(branch)

      warehouse = Warehouse.where(business_id: branch.business_id, branch_id: branch.id).lock.first
      return Result.new(ok: true, warehouse: nil) if warehouse.nil?
      return failure(:branch_warehouse_inconsistent, warehouse: warehouse) unless warehouse.kind_branch?

      name = self.class.branch_warehouse_name(Branch.find(branch.id))
      return Result.new(ok: true, warehouse: warehouse) if warehouse.name == name

      before = warehouse.name
      Warehouse.transaction(requires_new: true) do
        warehouse.update!(name: name)
        log_audit!(actor: @actor, auditable: warehouse, action: "rename", changes: { name: [ before, name ] },
                   metadata: identity(warehouse).merge(source: "branch_rename"))
      end
      Result.new(ok: true, warehouse: warehouse)
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, AuditLoggable::AuditWriteFailed => e
      creation_failure(e, warehouse).tap { warehouse&.restore_attributes } # the message names the refused name
    end

    # Classifies an existing UNCLASSIFIED warehouse (kind NULL) — the explicit,
    # audited decision the Warehouse model leaves open. Creates nothing and
    # touches no stock, movement or document; only kind (and, for a branch
    # warehouse, branch_id) change. Once classified, kind and branch are fixed
    # (Warehouse#structural_identity_unchanged).
    #
    #   kind "central" — no branch.
    #   kind "branch"  — an active branch (any type) of the actor's business
    #                    that has no branch warehouse yet.
    # reason — required (at most CLASSIFICATION_REASON_MAX_LENGTH characters);
    # recorded in the audit entry with the actor and the old / new kind and branch.
    #
    # Lock order business -> branch -> warehouse (every branch lifecycle
    # service takes business before branch). For a branch: the business row
    # FOR NO KEY UPDATE (serializes with the location lifecycle and other
    # classifications in this business) and the branch FOR SHARE (UpdateBranch
    # / DeactivateBranch cannot change its type or active flag before COMMIT).
    # Then the warehouse FOR UPDATE, and its kind is re-checked under that
    # lock. A savepoint (requires_new): a refusal or a failed audit rolls back
    # only this classification. The unique branch index stays the final guard.
    def classify(warehouse_id:, kind:, reason:, branch_id: nil)
      kind   = kind.to_s
      reason = reason.to_s.strip
      return failure(:not_authorized) unless WarehousePolicy.new(@actor, Warehouse).classify?
      return failure(:classification_kind_invalid) unless Warehouse::KINDS.include?(kind)
      return failure(:branch_required) if kind == "branch" && branch_id.blank?
      return failure(:central_without_branch) if kind == "central" && branch_id.present?
      return failure(:classification_reason_required) if reason.empty?
      if reason.length > CLASSIFICATION_REASON_MAX_LENGTH
        return Result.new(ok: false, code: :classification_reason_too_long,
                          error: I18n.t("inventory.warehouses.errors.classification_reason_too_long",
                                        count: CLASSIFICATION_REASON_MAX_LENGTH))
      end

      warehouse = nil
      Warehouse.transaction(requires_new: true) do
        branch = nil
        if kind == "branch"
          Business.where(id: @actor.business_id).lock("FOR NO KEY UPDATE").pick(:id)
          branch = Branch.where(business_id: @actor.business_id).lock("FOR SHARE").find_by(id: branch_id)
          next failure(:branch_not_found) unless branch
          next failure(:branch_inactive) unless branch.active?
          next failure(:branch_already_has_warehouse) if Warehouse.exists?(branch_id: branch.id)
        end

        warehouse = scoped.lock.find_by(id: warehouse_id)
        next failure(:not_found) unless warehouse
        next failure(:not_authorized, warehouse: warehouse) unless WarehousePolicy.new(@actor, warehouse).classify?
        next failure(:already_classified, warehouse: warehouse) unless warehouse.kind.nil?

        warehouse.assign_attributes(kind: kind, branch: branch)
        warehouse.save!
        log_audit!(actor: @actor, auditable: warehouse, action: "classify",
                   changes: { kind: [ nil, kind ], branch_id: [ nil, branch&.id ] },
                   metadata: identity(warehouse).merge(name: warehouse.name, reason: reason))
        Result.new(ok: true, warehouse: warehouse)
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, AuditLoggable::AuditWriteFailed => e
      creation_failure(e, warehouse)
    end

    # The branches an unclassified warehouse may be classified to: active
    # branches (any type) of the actor's business without a branch warehouse.
    # Read-only (the form's choices; #classify re-checks everything under lock).
    def classifiable_branches
      Branch.where(business_id: @actor.business_id, active: true)
            .where.not(id: Warehouse.where.not(branch_id: nil).select(:branch_id))
            .order(:name)
    end

    # Only the given attributes change; structural attributes are not accepted.
    def update(warehouse_id:, name: KEEP, description: KEEP, status: KEEP)
      attributes = { name: name, description: description, status: status }.reject { |_, v| v.equal?(KEEP) }
      return failure(:status_invalid) if attributes.key?(:status) && !Warehouse::STATUSES.include?(attributes[:status].to_s)

      warehouse = nil
      Warehouse.transaction do
        warehouse = scoped.lock.find_by(id: warehouse_id)
        next failure(:not_found) unless warehouse
        next failure(:not_authorized, warehouse: warehouse) unless WarehousePolicy.new(@actor, warehouse).update?

        warehouse.assign_attributes(attributes)
        changes = warehouse.changes_to_save.slice(*UPDATABLE.map(&:to_s))
        next Result.new(ok: true, warehouse: warehouse) if changes.empty?

        warehouse.save!
        log_audit!(actor: @actor, auditable: warehouse, action: "update", changes: changes,
                   metadata: identity(warehouse))
        Result.new(ok: true, warehouse: warehouse)
      end
    rescue ActiveRecord::RecordInvalid => e
      invalid(e.record)
    rescue AuditLoggable::AuditWriteFailed
      failure(:audit_failed, warehouse: warehouse)
    end

    # Deletes a warehouse only when nothing references it. The row is locked
    # (FOR UPDATE) before the checks: a concurrent write that references the
    # warehouse needs a key-share lock on it, so it either committed before
    # the checks (and is seen) or waits and then fails its foreign key once
    # the row is gone. The foreign keys (no ON DELETE) stay the final guard.
    def destroy(warehouse_id:, reason:)
      reason = reason.to_s.strip
      return failure(:reason_required) if reason.empty?

      warehouse = nil
      Warehouse.transaction do
        warehouse = scoped.lock.find_by(id: warehouse_id)
        next failure(:not_found) unless warehouse
        next failure(:not_authorized, warehouse: warehouse) unless WarehousePolicy.new(@actor, warehouse).destroy?

        blockers = blockers_for(warehouse.id)
        next in_use(warehouse, blockers) if blockers.any?

        # A deleted warehouse leaves every role's Selected Warehouses list it was
        # on (2026-11-27): that only narrows those scopes — a list it emptied
        # reaches nothing — and the removed (role, permission) pairs are kept
        # in this audit entry.
        selections = PermissionRoleWarehouseScope.where(warehouse_id: warehouse.id)
        removed    = selections.order(:permission_role_id, :permission).pluck(:permission_role_id, :permission)
        snapshot = identity(warehouse).merge(name: warehouse.name, description: warehouse.description,
                                             status: warehouse.status, reason: reason,
                                             removed_role_warehouse_scopes: removed.map { |role_id, permission| { role_id: role_id, permission: permission } })
        selections.delete_all
        warehouse.destroy!
        log_audit!(actor: @actor, auditable: warehouse, action: "destroy", metadata: snapshot)
        Result.new(ok: true, warehouse: warehouse)
      end
    rescue ActiveRecord::InvalidForeignKey, ActiveRecord::RecordNotDestroyed
      # The database (or a restrict association) refused: re-read what holds it
      # now that the transaction has rolled back.
      in_use(warehouse, warehouse ? blockers_for(warehouse.id) : [])
    rescue AuditLoggable::AuditWriteFailed
      failure(:audit_failed, warehouse: warehouse)
    end

    # The reasons a warehouse cannot be deleted, as reference keys (stock on
    # hand first, then every referencing table). Empty = deletable.
    def blockers_for(warehouse_id)
      blockers = []
      blockers << :stock_on_hand if stock_on_hand?(warehouse_id)
      blockers + REFERENCES.select { |_, relation| relation.call(warehouse_id).exists? }.keys
    end

    private

    # The warehouses the actor reaches as catalogue (VIEW_WAREHOUSES); each
    # change then checks its own WarehousePolicy rule (manage permission + scope).
    def scoped
      WarehousePolicy::CatalogScope.new(@actor, Warehouse).resolve
    end

    def stock_on_hand?(warehouse_id)
      InventoryMovement.where(warehouse_id: warehouse_id).group(:product_id)
                       .having(Arel.sql("#{StockLevels::SIGNED_SUM} <> 0")).exists?
    end

    # Business, then branch, FOR NO KEY UPDATE — the lock order of every branch
    # lifecycle service (a no-op when the caller already holds them). false
    # when the branch is gone.
    def lock_branch_lifecycle(branch)
      Business.where(id: branch.business_id).lock(BRANCH_LIFECYCLE_LOCK).pick(:id)
      Branch.where(id: branch.id, business_id: branch.business_id).lock(BRANCH_LIFECYCLE_LOCK).pick(:id).present?
    end

    def persist_new!(warehouse, source: nil, location: nil)
      warehouse.save!
      metadata = identity(warehouse)
      metadata[:source] = source if source
      metadata.merge!(location_id: location.id, location_name: location.name) if location
      log_audit!(actor: @actor, auditable: warehouse, action: "create",
                 changes: { name: [ nil, warehouse.name ], kind: [ nil, warehouse.kind ],
                            branch_id: [ nil, warehouse.branch_id ], status: [ nil, warehouse.status ] },
                 metadata: metadata)
    end

    def creation_failure(error, warehouse)
      case error
      when ActiveRecord::RecordNotUnique
        # Lost a race for the branch: the unique index decided (PR 1).
        failure(:branch_already_has_warehouse, warehouse: warehouse)
      when AuditLoggable::AuditWriteFailed
        failure(:audit_failed, warehouse: warehouse)
      else
        record = error.record
        if record.errors.of_kind?(:branch_id, :taken)
          failure(:branch_already_has_warehouse, warehouse: record)
        elsif record.errors.of_kind?(:name, :taken)
          Result.new(ok: false, warehouse: record, code: :name_taken,
                     error: I18n.t("inventory.warehouses.errors.name_taken", name: record.name))
        else
          invalid(record)
        end
      end
    end

    def identity(warehouse)
      { business_id: warehouse.business_id, kind: warehouse.kind, branch_id: warehouse.branch_id }
    end

    def in_use(warehouse, blockers)
      blockers = [ :other_records ] if blockers.empty?
      labels   = blockers.map { |key| I18n.t("inventory.warehouses.references.#{key}") }
      Result.new(ok: false, warehouse: warehouse, code: :in_use, blockers: blockers,
                 error: I18n.t("inventory.warehouses.errors.in_use", references: labels.to_sentence))
    end

    def invalid(record)
      Result.new(ok: false, warehouse: record, code: :invalid, error: record.errors.full_messages.to_sentence)
    end

    def failure(code, warehouse: nil)
      Result.new(ok: false, warehouse: warehouse, code: code, error: I18n.t("inventory.warehouses.errors.#{code}"))
    end
  end
end
