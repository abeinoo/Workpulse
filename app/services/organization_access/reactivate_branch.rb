module OrganizationAccess
  # Reactivates a deactivated branch of the actor's business (BUG-026). The
  # business and then the branch row are locked (the order of every branch
  # lifecycle service) so a concurrent deactivation / reactivation decides on
  # committed state; the audit entry is fail-closed (log_audit!).
  #
  # A branch without a branch warehouse gets it here, in the same transaction
  # (OrganizationAccess::BranchProvisioning — inactive branches are never
  # provisioned before, 2026-12-02); if that is refused, the reactivation
  # rolls back.
  class ReactivateBranch
    include AuditLoggable

    Result = Struct.new(:ok, :record, :error, :message, keyword_init: true) { def ok? = ok }

    def initialize(branch_id, actor:, reason: nil)
      @branch_id = branch_id
      @actor     = actor
      @reason    = reason.to_s.strip.presence
    end

    def call
      ActiveRecord::Base.transaction do
        Business.where(id: @actor.business_id).lock(CreateBranch::LOCK).pick(:id)
        branch = Branch.where(business_id: @actor.business_id).lock(CreateBranch::LOCK).find(@branch_id)
        return Result.new(ok: false, record: branch, error: :not_authorized) unless BranchPolicy.new(@actor, branch).reactivate?
        return Result.new(ok: false, record: branch, error: :already_active) if branch.active?

        branch.update!(active: true)
        BranchProvisioning.provision!(branch: branch, actor: @actor)
        log_audit!(actor: @actor, auditable: branch, action: "reactivate",
                   changes: { active: [ false, true ] }, metadata: { reason: @reason, branch_name: branch.name }.compact)
        Result.new(ok: true, record: branch)
      end
    rescue BranchProvisioning::Failed => e
      Result.new(ok: false, error: :warehouse_provisioning_failed, message: e.message)
    rescue ActiveRecord::RecordInvalid, AuditLoggable::AuditWriteFailed => e
      Result.new(ok: false, error: :failed, record: e.try(:record))
    end
  end
end
