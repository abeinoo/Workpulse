module OrganizationAccess
  # Organization & Access contract for what a renamed location needs from
  # downstream domains (Warehouse Architecture — PR 3; module-boundaries.md
  # §12.1).
  #
  # Locations redesign (2026-12-03): a location NEVER provisions, nor deletes,
  # a warehouse any more — provision! and release! are retired (the optional
  # association is OrganizationAccess::LocationWarehouse). What remains: a
  # warehouse a location already OWNS (legacy kind "branch") follows the
  # location's name. Warehouses are owned by Inventory & Purchasing, downstream
  # of Organization & Access, so Organization & Access defines WHEN
  # (OrganizationAccess::UpdateBranch) and Inventory & Purchasing implements
  # WHAT, registered at boot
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
  #   rename!(branch:, actor:)
  #     — the location was renamed: the warehouse it owns (if any) follows;
  #       actor is the user making the change (audit attribution).
  module BranchProvisioning
    OPERATIONS = %i[rename!].freeze

    # Raised when a rename needs the handler before one is registered.
    class NotRegistered < StandardError; end

    # Raised by the handler when the rename is refused.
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

      def rename!(branch:, actor:)
        handler.rename!(branch: branch, actor: actor)
      end
    end
  end
end
