module Inventory
  # Read-only: one product's availability across the warehouses a user can
  # reach — for the product Edit page's availability section (and its
  # standalone page) and the product page's "Manage availability" link.
  # Writes nothing: a sales branch without a row is shown as Included without
  # creating one.
  #
  # Warehouses come from WarehousePolicy::Scope and rows from
  # ProductWarehouseSettingPolicy::Scope (the single scope path), so a
  # warehouse-scoped user never sees another warehouse's pair. Listed:
  # every reachable warehouse a product is Included in by default
  # (Warehouse#availability_included_by_default?: active central
  # and active sales branch warehouses) — Included (no row, or Active) or Excluded
  # (Inactive row) — grouped for display only, plus any other reachable
  # warehouse that still has a row (an inactive or non-sales warehouse).
  # Also listed (2026-12-01): the warehouses in the user's exclusion reach
  # (WarehousePermissions::PRODUCT_EXCLUSION, each permission's own scope),
  # so a Manage Products user sees — and may exclude / include — exactly the
  # cards of the warehouses their manage_products scope names; nothing else
  # about those warehouses is opened.
  class ProductAvailabilityOverview
    attr_reader :product, :user

    def initialize(product, user:)
      @product = product
      @user    = user
    end

    def pairs
      @pairs ||= begin
        rows = reachable_rows.where(product_id: product.id).includes(:status_changed_by).index_by(&:warehouse_id)
        warehouses = reachable_warehouses.includes(:branch)
                                           .where("warehouses.id IN (?) OR warehouses.status = 'active'", rows.keys.presence || [ 0 ])
                                           .ordered.to_a
                                           .select { |w| rows.key?(w.id) || w.availability_included_by_default? }
        AvailabilityFigures.build(warehouses.map { |w| [ product, w, rows[w.id] ] })
                           .sort_by { |pair| [ group_order(pair), pair.warehouse.name.downcase ] }
      end
    end

    # Display groups only — every included-by-default card works the same way.
    def branch_pairs  = pairs.select { |pair| pair.included_by_default? && pair.warehouse.kind_branch? }
    def central_pairs = pairs.select { |pair| pair.included_by_default? && pair.warehouse.kind_central? }
    def other_pairs   = pairs - branch_pairs - central_pairs

    # An archived product's cards are read-only (it is out of operations).
    # manageable?: the card's settings (low-stock level / reorder quantity) —
    # ProductWarehouseSettingPolicy#manage?.
    def manageable?(warehouse) = allowed?(:manage?, warehouse)

    # The card's "Exclude this product from this warehouse" checkbox —
    # ProductWarehouseSettingPolicy#exclude? (the same gate the manager uses).
    def exclusion_manageable?(warehouse) = allowed?(:exclude?, warehouse)

    def any_manageable? = pairs.any? { |pair| manageable?(pair.warehouse) || exclusion_manageable?(pair.warehouse) }

    def product_active? = product.active?

    # The warehouses this section may show: WarehousePolicy::Scope (the single
    # warehouse scope path) plus the exclusion reach. Also the product-page
    # availability actions' warehouse lookup (404 outside it).
    def reachable_warehouses
      visible = WarehousePolicy::Scope.new(user, Warehouse).resolve
      return visible if exclusion_ids.nil? || exclusion_ids.empty?

      visible.or(Warehouse.for_business(user.business).operational.where(id: exclusion_ids))
    end

    # ProductWarehouseSettingPolicy::Scope plus the rows of the exclusion reach.
    def reachable_rows
      visible = ProductWarehouseSettingPolicy::Scope.new(user, ProductWarehouseSetting).resolve
      return visible if exclusion_ids.nil? || exclusion_ids.empty?

      visible.or(ProductWarehouseSetting.where(business_id: user.business_id, warehouse_id: exclusion_ids))
    end

    private

    # The warehouses in the user's exclusion reach (nil = every one: owner).
    def exclusion_ids
      return @exclusion_ids if defined?(@exclusion_ids)

      @exclusion_ids = user.inventory_warehouse_ids(*WarehousePermissions::PRODUCT_EXCLUSION)
    end

    def allowed?(question, warehouse)
      return false unless product.active?

      @allowed ||= {}
      @allowed.fetch([ question, warehouse.id ]) do
        @allowed[[ question, warehouse.id ]] = ProductWarehouseSettingPolicy.new(user, warehouse).public_send(question)
      end
    end

    def group_order(pair)
      return 0 if pair.included_by_default? && pair.warehouse.kind_branch?
      return 1 if pair.included_by_default? && pair.warehouse.kind_central?

      2
    end
  end
end
