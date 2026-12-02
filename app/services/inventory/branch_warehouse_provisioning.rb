module Inventory
  # Inventory & Purchasing implementation of the Organization & Access
  # OrganizationAccess::BranchProvisioning contract (registered in
  # config/initializers/organization_access_branch_provisioning.rb): the one
  # branch warehouse of every branch, whatever its type (2026-12-02),
  # "<Branch Name> – المخزن", through Inventory::WarehouseManager — the same
  # save and fail-closed audit path as every other warehouse change, inside the
  # branch's transaction. Any refusal raises
  # OrganizationAccess::BranchProvisioning::Failed so the branch change rolls
  # back.
  #
  #   provision! — create the warehouse when the branch has none (idempotent:
  #                an existing branch warehouse is kept as it is)
  #   rename!    — the renamed branch's warehouse takes the branch's new name
  #   release!   — a branch being deleted: its warehouse is deleted first, but
  #                only while it is empty (no stock, no inventory record of any
  #                kind); otherwise the deletion is refused
  #
  # The contract calls provision!(branch:, actor:) — the audit source is then
  # "branch_provisioning". Inventory's own backfill of existing branches
  # (Inventory::BranchWarehouseBackfill) passes source: "branch_backfill"; the
  # Organization & Access contract itself does not know about sources.
  module BranchWarehouseProvisioning
    module_function

    def provision!(branch:, actor:, source: "branch_provisioning")
      result = WarehouseManager.new(actor: actor).provision_branch_warehouse(branch: branch, source: source)
      raise OrganizationAccess::BranchProvisioning::Failed, result.error unless result.ok?

      result.warehouse
    end

    def rename!(branch:, actor:)
      result = WarehouseManager.new(actor: actor).rename_branch_warehouse(branch: branch)
      raise OrganizationAccess::BranchProvisioning::Failed, result.error unless result.ok?

      result.warehouse
    end

    def release!(branch:, actor:, reason:)
      result = WarehouseManager.new(actor: actor).release_branch_warehouse(branch: branch, reason: reason)
      raise OrganizationAccess::BranchProvisioning::Failed, result.error unless result.ok?

      result.warehouse
    end
  end
end
