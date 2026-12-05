module OrganizationAccess
  # Organization & Access contract for which warehouses a user may reach for
  # ONE inventory permission (module-boundaries.md §12.1).
  #
  # User#inventory_warehouse_ids (Organization & Access) answers it for every
  # inventory policy, scope, service and page, from the explicit warehouse
  # scope of each permission on the user's role — the only source of
  # inventory warehouse access (approved 2026-11-27). Resolving a scope needs
  # warehouses and the selected-warehouse rows (Inventory & Purchasing data
  # downstream of Organization & Access), so Organization & Access defines
  # WHAT it needs here and Inventory & Purchasing implements it, registered at
  # boot (config/initializers/organization_access_warehouse_access_provider.rb).
  # This module names nothing from Inventory & Purchasing.
  #
  # A provider must respond to:
  #   scoped_warehouse_ids_for(user, permission:, scope:)
  #     — an Array (possibly empty — no warehouse) of warehouse ids of the
  #       user's own business that `scope` (PermissionRole::WAREHOUSE_SCOPE_OPTIONS)
  #       allows for `permission`. Never nil: there is no "every warehouse"
  #       answer (owners are decided by User before the provider is asked).
  module WarehouseAccessProvider
    OPERATIONS = %i[scoped_warehouse_ids_for].freeze

    # Raised when access is requested before any provider is registered —
    # warehouse access must never silently resolve to "everything".
    class NotRegistered < StandardError; end

    class << self
      def register(provider)
        missing = OPERATIONS.reject { |operation| provider.respond_to?(operation) }
        raise ArgumentError, "#{provider} does not implement #{missing.join(', ')}" if missing.any?

        @provider = provider
      end

      def provider
        @provider || raise(NotRegistered, "No OrganizationAccess::WarehouseAccessProvider is registered")
      end

      def scoped_warehouse_ids_for(user, permission:, scope:)
        provider.scoped_warehouse_ids_for(user, permission: permission, scope: scope)
      end
    end
  end
end
