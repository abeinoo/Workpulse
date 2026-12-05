module OrganizationAccess
  # Organization & Access contract for a Location's optional associated
  # warehouse (Locations redesign — docs/architecture/location-warehouse-association.md;
  # module-boundaries.md §12.1). Warehouses belong to Inventory & Purchasing,
  # downstream of Organization & Access, so the Location form and lifecycle
  # reach them only through this contract; Inventory & Purchasing implements
  # it and registers the implementation at boot
  # (config/initializers/organization_access_location_warehouse.rb).
  #
  # Association is NOT ownership and grants NO access: it never changes who
  # may see or use the warehouse. It is IMMUTABLE once set (decision R-e):
  # never cleared, moved or replaced, and the Location form never offers an
  # existing warehouse.
  #
  # A handler must respond to:
  #   current_for(branch:)          -> Option or nil — the Location's warehouse.
  #   associate!(branch:, option_id:, actor:, new_warehouse_name: nil)
  #       — the Location form's choice. Blank (or not sent): no change, never
  #       an unlink. NEW_OPTION: create a new warehouse for a Location that
  #       has none (named new_warehouse_name, or a default) — the only way a
  #       warehouse is created (2026-12-03). Anything else (a warehouse id) is
  #       refused. Called inside the caller's transaction, after it has locked
  #       business -> branch. Raises Failed (translated message) when refused;
  #       the caller rolls back.
  #   creatable_by?(actor:)         -> whether the form may offer NEW_OPTION
  #       to this actor (associate! re-checks).
  #   creation_blocker_for(branch:) -> String or nil — why this Location can
  #       get no new warehouse now (it has one, or still owns an unlinked
  #       legacy warehouse that must be linked first).
  #   blocker_for(branch:)          -> String or nil — why the location cannot
  #       be deleted on the inventory side (it owns or is associated with a
  #       warehouse), or nil.
  module LocationWarehouse
    OPERATIONS = %i[current_for associate! creatable_by? creation_blocker_for blocker_for].freeze

    # The form's option for "create a new warehouse for this location".
    NEW_OPTION = "new".freeze

    Option = Struct.new(:id, :name, keyword_init: true)

    class NotRegistered < StandardError; end
    class Failed < StandardError; end

    class << self
      def register(handler)
        missing = OPERATIONS.reject { |operation| handler.respond_to?(operation) }
        raise ArgumentError, "#{handler} does not implement #{missing.join(', ')}" if missing.any?

        @handler = handler
      end

      def handler
        @handler || raise(NotRegistered, "No OrganizationAccess::LocationWarehouse handler is registered")
      end

      def current_for(branch:) = handler.current_for(branch: branch)
      def associate!(branch:, option_id:, actor:, new_warehouse_name: nil)
        handler.associate!(branch: branch, option_id: option_id, actor: actor, new_warehouse_name: new_warehouse_name)
      end

      def creatable_by?(actor:) = handler.creatable_by?(actor: actor)
      def creation_blocker_for(branch:) = handler.creation_blocker_for(branch: branch)
      def blocker_for(branch:) = handler.blocker_for(branch: branch)
    end
  end
end
