module OrganizationAccess
  # Branch-manager responsibility changes, audited. Called INSIDE the
  # caller's transaction, after the branch / account change was saved, so the
  # change and its audit entry commit or roll back together:
  #
  #   OrganizationAccess::UpdateBranch      manager assigned / replaced / removed,
  #                                         branch reclassified sales -> non-sales
  #   OrganizationAccess::DeactivateBranch  branch deactivated
  #   User (account deactivation, set by OrganizationAccess::Accounts)
  #                                         manager's account deactivated
  #
  # Managing a branch gives no inventory warehouse access (that comes only
  # from the role's explicit warehouse scopes, 2026-11-27), so nothing is
  # granted or revoked here.
  #
  # Audit: one fail-closed "branch_manager_change" entry per change on the
  # branch (log_audit! — if it cannot be written the whole change rolls back),
  # with changes { branch_manager_id: [previous, new] } for a manager change and
  # metadata branch_id, branch_name, change_type, previous_manager_id and
  # new_manager_id. Branch deactivation and reclassification are recorded only
  # when the branch has a manager (their own audit entries already exist).
  class BranchManagerLifecycle
    include AuditLoggable

    ACTION = "branch_manager_change".freeze
    CHANGE_TYPES = %w[manager_assigned manager_replaced manager_removed
                      manager_deactivated branch_deactivated branch_reclassified].freeze

    # previous: the branch's { branch_manager_id:, active:, branch_type: }
    # captured under its lock BEFORE the change.
    def self.branch_changed!(branch:, actor:, previous:)
      new(actor).branch_changed!(branch, previous)
    end

    def self.manager_deactivated!(user:, actor:)
      new(actor).manager_deactivated!(user)
    end

    def initialize(actor)
      raise ArgumentError, "an actor is required for a branch-manager change" if actor.nil?

      @actor = actor
    end

    def branch_changed!(branch, previous)
      previous_manager = previous[:branch_manager_id]
      manager          = branch.branch_manager_id

      if previous_manager != manager
        type = if previous_manager.nil? then "manager_assigned"
        elsif manager.nil? then "manager_removed"
        else "manager_replaced"
        end
        record!(branch, type, previous_manager, manager)
      end

      if previous[:active] && !branch.active? && manager
        record!(branch, "branch_deactivated", manager, manager)
      end

      if previous[:branch_type].to_s == "sales" && branch.branch_type.to_s != "sales" && manager
        record!(branch, "branch_reclassified", manager, manager,
                extra: { previous_branch_type: previous[:branch_type].to_s, new_branch_type: branch.branch_type.to_s })
      end
    end

    # Every branch the (now inactive) user manages is recorded.
    # branches.branch_manager_id is not changed — replacing the manager stays
    # a separate, deliberate branch edit.
    def manager_deactivated!(user)
      Branch.where(business_id: user.business_id, branch_manager_id: user.id).order(:id).lock.each do |branch|
        record!(branch, "manager_deactivated", user.id, user.id)
      end
    end

    private

    def record!(branch, change_type, previous_manager_id, new_manager_id, extra: {})
      changes = previous_manager_id == new_manager_id ? {} : { branch_manager_id: [ previous_manager_id, new_manager_id ] }
      log_audit!(actor: @actor, auditable: branch, action: ACTION, changes: changes,
                 metadata: { branch_id: branch.id, branch_name: branch.name, change_type: change_type,
                             previous_manager_id: previous_manager_id, new_manager_id: new_manager_id }.merge(extra))
    end
  end
end
