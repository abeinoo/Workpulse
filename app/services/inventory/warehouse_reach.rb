module Inventory
  # Service-level warehouse authorization (Warehouse Access hardening, Phase
  # 2): the ONE rule every inventory service applies to its actor before it
  # writes, so a service called outside its controller (console, job, another
  # service) is never a bypass. It is the same rule the controllers apply
  # (Inventory::BaseController#ensure_warehouses_accessible! and the policy
  # scopes), so the two layers can never disagree:
  #
  #   * every warehouse is an operational warehouse of the actor's business
  #     (never the system transit warehouse), and
  #   * the actor can reach it for the permission(s) the check is about:
  #     User#inventory_warehouse_ids(*permissions) — only the explicit
  #     warehouse scopes of exactly those permissions on the actor's role
  #     (approved 2026-11-27); a missing scope reaches nothing.
  #
  # Business owners resolve to nil there, so they pass for every warehouse of
  # their own business — never another's. Operation permissions stay with the
  # policies; this decides WHERE only.
  #
  # permissions: (REQUIRED) an Inventory::WarehousePermissions list.
  module WarehouseReach
    class Denied < StandardError
      def initialize(msg = "warehouse outside the actor's reach") = super
    end

    module_function

    # warehouses: Warehouse records and/or ids (nils ignored). With nothing to
    # check, only an unrestricted actor passes when allow_none is true (a legacy
    # purchase request without any warehouse); otherwise nothing passes.
    # A check that names no permission is a programming error: raised, never
    # answered (it would skip a configured warehouse scope).
    def permits?(actor, *warehouses, permissions:, allow_none: false)
      raise ArgumentError, "WarehouseReach needs the permission(s) the check is about" if Array(permissions).empty?

      reachable?(actor, warehouses, Array(permissions), allow_none)
    end

    # P5.1 (owner decision, 2026-11-28): ONE permission of `permissions` must
    # reach ALL the warehouses on its own scope — e.g. both ends of a stock
    # transfer. The scopes of different permissions are never combined (a
    # create scope on the source plus a manage_inventory scope on the
    # destination authorizes nothing). For a single warehouse this is the same
    # answer as #permits?. Owners, business isolation and the operational
    # rule are exactly #permits?'s.
    def permits_together?(actor, *warehouses, permissions:)
      raise ArgumentError, "WarehouseReach needs the permission(s) the check is about" if Array(permissions).empty?

      Array(permissions).uniq.any? { |permission| reachable?(actor, warehouses, [ permission ], false) }
    end

    def reachable?(actor, warehouses, permissions, allow_none)
      return false if actor.nil?

      ids   = warehouses.flatten.compact.map { |w| w.respond_to?(:id) ? w.id : Integer(w) }.uniq
      reach = actor.inventory_warehouse_ids(*permissions)
      return allow_none && reach.nil? if ids.empty?
      # The system transit warehouse is never a warehouse an actor works in
      # (Warehouse.operational): transfer legs reach it only inside their own
      # workflow service, never through a caller-supplied id.
      return false unless Warehouse.operational.where(id: ids, business_id: actor.business_id).count == ids.size

      reach.nil? || (ids - reach).empty?
    rescue ArgumentError, TypeError
      false
    end

    private_class_method :reachable?

    def ensure!(actor, *warehouses, permissions:, allow_none: false)
      raise Denied unless permits?(actor, *warehouses, permissions: permissions, allow_none: allow_none)
    end

    def message = I18n.t("inventory.errors.warehouse_not_accessible")
  end
end
