module OrganizationAccess
  # Updates a branch of the actor's business from the Branch form, in one
  # transaction with its branch warehouse (OrganizationAccess::
  # BranchProvisioning contract, every branch type — 2026-12-02):
  #   * an ACTIVE branch without a warehouse gets one (idempotent — a branch
  #     that has one is left as it is); an inactive branch is provisioned only
  #     when it is reactivated (OrganizationAccess::ReactivateBranch);
  #   * a renamed branch's warehouse ALWAYS takes the new name
  #     ("<Branch Name> – المخزن").
  # If either is refused (e.g. the new warehouse name is taken), the whole
  # update (type change, attributes, POS terminals) rolls back. A type change
  # never touches the warehouse (its stock, movements and identity stay).
  #
  # Lock order: business, then branch (both FOR NO KEY UPDATE), the same order
  # as the other branch lifecycle services; the branch's type is read only
  # after its lock, so it cannot change between this check and COMMIT.
  # Authorization: BranchPolicy#update?.
  class UpdateBranch
    Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

    LOCK = CreateBranch::LOCK

    # warehouse_option_id: as in CreateBranch — "" removes the association,
    # an id sets or replaces it, KEEP leaves it as it is.
    def initialize(branch_id, actor:, attributes:, terminal_rows: nil, warehouse_option_id: CreateBranch::KEEP)
      @branch_id     = branch_id
      @actor         = actor
      @attributes    = attributes
      @terminal_rows = terminal_rows
      @warehouse_option_id = warehouse_option_id
    end

    def call
      branch  = nil
      outcome = nil
      ActiveRecord::Base.transaction do
        business = Business.lock(LOCK).find(@actor.business_id)
        branch   = business.branches.lock(LOCK).find(@branch_id)
        next outcome = Result.new(ok: false, record: branch, error: :not_authorized) unless BranchPolicy.new(@actor, branch).update?

        # Captured under the lock, before the form is applied, for the
        # branch-manager lifecycle (audit + warehouse access revocation).
        previous  = { branch_manager_id: branch.branch_manager_id, active: branch.active, branch_type: branch.branch_type }
        next outcome = Result.new(ok: false, record: branch, error: :invalid) unless
          BranchFormAssignment.assign(branch: branch, attributes: @attributes, terminal_rows: @terminal_rows)

        unless branch.save
          outcome = Result.new(ok: false, record: branch, error: :invalid)
          raise ActiveRecord::Rollback
        end

        BranchProvisioning.provision!(branch: branch, actor: @actor) if branch.active?
        BranchProvisioning.rename!(branch: branch, actor: @actor) if branch.saved_change_to_name?
        unless @warehouse_option_id.equal?(CreateBranch::KEEP)
          LocationWarehouse.associate!(branch: branch, option_id: @warehouse_option_id, actor: @actor)
        end
        # Manager replaced / removed / assigned, or sales -> non-sales: audited
        # in this transaction (any failure rolls the edit back). Managing a
        # branch grants no warehouse access, so nothing is revoked.
        BranchManagerLifecycle.branch_changed!(branch: branch, actor: @actor, previous: previous)
        outcome = Result.new(ok: true, record: branch)
      end
      outcome
    rescue LocationWarehouse::Failed => e
      branch.errors.add(:base, e.message)
      Result.new(ok: false, record: branch, error: :invalid)
    rescue BranchProvisioning::Failed => e
      branch.errors.add(:base, I18n.t("admin.branches.warehouse_provisioning_failed", reason: e.message))
      Result.new(ok: false, record: branch, error: :warehouse_provisioning_failed)
    rescue AuditLoggable::AuditWriteFailed, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotDestroyed
      # The branch-manager audit or its warehouse-access revocation could not
      # be written: nothing was saved (the transaction rolled back).
      branch&.errors&.add(:base, I18n.t("admin.branches.manager_change_failed"))
      Result.new(ok: false, record: branch, error: :failed)
    end
  end
end
