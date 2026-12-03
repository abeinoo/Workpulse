module Inventory
  # Inventory & Purchasing implementation of the Organization & Access
  # OrganizationAccess::BranchProvisioning contract (registered in
  # config/initializers/organization_access_branch_provisioning.rb).
  #
  # Locations redesign (2026-12-03): warehouses are never provisioned for, nor
  # deleted with, a location any more (provision! / release! retired). Only
  #   rename! — the warehouse a renamed location OWNS (legacy kind "branch")
  #             takes "<Location Name> – المخزن", through
  #             Inventory::WarehouseManager#rename_branch_warehouse, inside the
  #             location's transaction.
  # A refusal raises OrganizationAccess::BranchProvisioning::Failed so the
  # location change rolls back.
  module BranchWarehouseProvisioning
    module_function

    def rename!(branch:, actor:)
      result = WarehouseManager.new(actor: actor).rename_branch_warehouse(branch: branch)
      raise OrganizationAccess::BranchProvisioning::Failed, result.error unless result.ok?

      result.warehouse
    end
  end
end
