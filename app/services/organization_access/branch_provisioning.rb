module OrganizationAccess
  # Organization & Access contract for what a branch needs from downstream
  # domains (Warehouse Architecture — PR 3; module-boundaries.md §12.1).
  #
  # Every branch — whatever its type (2026-12-02) — has exactly one branch
  # warehouse. Warehouses are owned by Inventory & Purchasing, which sits
  # downstream of Organization & Access, so Organization & Access must not
  # create, rename or delete them. Organization & Access defines WHEN each
  # step happens (OrganizationAccess::CreateBranch / UpdateBranch /
  # ReactivateBranch / DeleteBranch); Inventory & Purchasing implements WHAT
  # happens and registers the implementation at boot
  # (config/initializers/organization_access_branch_provisioning.rb). This
  # module names nothing from Inventory & Purchasing.
  #
  # Called inside the caller's transaction, after the caller has locked
  # business -> branch: whatever the handler writes commits or rolls back with
  # the branch change. The handler does not open its own outer transaction.
  # Authorization stays with the caller (BranchPolicy, manage_branches).
  #
  # A handler must respond to (each raises
  # OrganizationAccess::BranchProvisioning::Failed, with a translated message,
  # when refused; the caller rolls back):
  #   provision!(branch:, actor:)
  #     — branch is the persisted, locked, active branch; actor is the user
  #       making the branch change (audit attribution). Idempotent: a branch
  #       already provisioned is left as it is.
  #   rename!(branch:, actor:)
  #     — the branch was renamed: its provisioned counterpart follows.
  #   release!(branch:, actor:, reason:)
  #     — the branch is about to be deleted: its provisioned counterpart goes
  #       first, and only when it holds nothing; otherwise the deletion is
  #       refused (never cascaded).
  module BranchProvisioning
    OPERATIONS = %i[provision! rename! release!].freeze

    # Raised when a branch needs provisioning before any handler is registered
    # — a branch is never committed without it.
    class NotRegistered < StandardError; end

    # Raised by the handler when provisioning is refused.
    class Failed < StandardError; end

    class << self
      def register(handler)
        missing = OPERATIONS.reject { |operation| handler.respond_to?(operation) }
        raise ArgumentError, "#{handler} does not implement #{missing.join(', ')}" if missing.any?

        @handler = handler
      end

      def handler
        @handler || raise(NotRegistered, "No OrganizationAccess::BranchProvisioning handler is registered")
      end

      def provision!(branch:, actor:)
        handler.provision!(branch: branch, actor: actor)
      end

      def rename!(branch:, actor:)
        handler.rename!(branch: branch, actor: actor)
      end

      def release!(branch:, actor:, reason:)
        handler.release!(branch: branch, actor: actor, reason: reason)
      end
    end
  end
end
