module Inventory
  # Which permissions a warehouse check is ABOUT (permission-level warehouse
  # scopes — the only source of inventory warehouse access, approved
  # 2026-11-27). Every inventory warehouse check passes one of these lists to
  # User#inventory_warehouse_ids / Inventory::WarehouseReach, and only the
  # explicit warehouse scopes of exactly those permissions decide WHERE.
  #
  # A list holds only the permissions that each authorize THAT SAME check on
  # their own (an operation permission and its transitional umbrella, e.g.
  # approve_goods_receipts or manage_inventory; a screen's view permissions,
  # as its policy's index?/show? accepts them). A scope is never borrowed
  # from a permission that authorizes something else: a view scope never
  # widens an operation, and an approve scope never widens a list.
  module WarehousePermissions
    UMBRELLA = "manage_inventory".freeze


    RECEIPTS = {
      create:  %w[create_goods_receipts manage_inventory],
      approve: %w[approve_goods_receipts manage_inventory],
      confirm: %w[confirm_goods_receipts manage_inventory],
      void:    %w[void_goods_receipts manage_inventory]
    }.freeze
    RECEIPTS_VISIBLE = %w[view_goods_receipts manage_inventory].freeze # GoodsReceiptPolicy#index?

    ADJUSTMENTS = %w[manage_inventory].freeze
    ADJUSTMENTS_VISIBLE = %w[view_stock_adjustments manage_inventory].freeze # StockAdjustmentPolicy#index?

    COUNTS = {
      manage:  %w[manage_stock_counts manage_inventory],
      approve: %w[post_stock_counts manage_inventory]
    }.freeze
    COUNTS_VISIBLE = %w[view_stock_count_reports manage_inventory].freeze # StockCountPolicy#index?

    PURCHASE_REQUESTS = {
      create:  %w[create_purchase_requests manage_inventory],
      approve: %w[approve_purchase_requests manage_inventory],
      receive: %w[create_goods_receipts manage_inventory],
      # Purchase request advances (PurchaseRequestAdvancePolicy).
      record_advance:  %w[manage_purchase_request_advances],
      cancel_advance:  %w[manage_purchase_request_advances confirm_purchase_request_advances],
      reverse_advance: %w[confirm_purchase_request_advances]
    }.freeze
    PURCHASE_REQUESTS_VISIBLE = %w[view_purchase_requests manage_inventory].freeze # PurchaseRequestPolicy#index?

    # Product availability per warehouse (ProductWarehouseSettingPolicy):
    # managed by Manage Warehouses in its own scope (2026-11-29).
    # manage_inventory never manages it (narrow operation).
    PRODUCT_AVAILABILITY = %w[manage_warehouses].freeze
    # Excluding a product from a warehouse and including it again — the
    # product Edit page's "Exclude this product from this warehouse"
    # (ProductWarehouseSettingPolicy#exclude?, 2026-12-01): Manage Warehouses
    # or Manage Products, each in ITS OWN warehouse scope (manage_products'
    # scope is optional and limits only this operation). Never
    # manage_inventory, never a view scope.
    PRODUCT_EXCLUSION = %w[manage_warehouses manage_products].freeze
    # Who sees a warehouse's availability list (the warehouse Products tab).
    AVAILABILITY_VISIBLE = %w[view_warehouses manage_warehouses manage_inventory].freeze
    # Opening stock on product import / the product form: a stock movement,
    # so manage_inventory's scope (manage_products is catalogue-only and has
    # no warehouse).
    PRODUCT_IMPORT = %w[manage_inventory].freeze
    BRANCH_SUPPLY = %w[manage_inventory].freeze
    BRANCH_SUPPLY_VISIBLE = %w[view_warehouses manage_inventory].freeze # WarehouseBranchSupplyPolicy#index?
    # Classifying, editing, deleting one warehouse (WarehousePolicy).
    # Warehouse catalogue (2026-11-29): which warehouses a user sees on the
    # Warehouses pages, and may edit / delete — each permission in its own
    # warehouse scope. Operational screens never use these lists.
    VIEW_WAREHOUSES   = %w[view_warehouses manage_inventory].freeze
    # Products page stock quantities (read-only): view_products shows the
    # available stock of its own warehouse scope; never stock value or cost.
    PRODUCT_STOCK     = %w[view_products manage_inventory].freeze
    # Stock valuation and history (2026-11-29): stock value, average cost,
    # last purchase price, purchase history, consumption and movements on the
    # Products pages — never through view_products.
    STOCK_VALUATION   = %w[view_stock_valuation manage_inventory].freeze
    MANAGE_WAREHOUSES = %w[manage_warehouses manage_inventory].freeze
    # Laundry material consumption (LaundryBatchPolicy#record_consumption?).
    LAUNDRY_CONSUMPTION = %w[record_batch_consumption].freeze
    # Inventory reports, their exports and the Overview (InventoryReportPolicy):
    # view_inventory_reports' own warehouse scope.
    REPORTS = %w[view_inventory_reports].freeze

    module_function

    def issue(operation)
      [ StockIssueAuthorization::PERMISSIONS.fetch(operation), StockIssueAuthorization::TRANSITIONAL_UMBRELLA ]
    end

    # StockIssuePolicy#index? (permits?(:view)).
    def issues_visible = issue(:view)

    def transfer(operation)
      [ StockTransferAuthorization::PERMISSIONS.fetch(operation),
        *StockTransferAuthorization::LEGACY_PERMISSIONS.fetch(operation, []) ].uniq
    end

    def transfer_void = StockTransferAuthorization::VOID_PERMISSIONS

    # StockTransferPolicy#index? (permits?(:view)).
    def transfers_visible = transfer(:view)

    # ── Document lookup (P2, owner decision D-1 option A, 2026-11-28) ─────────
    # Through which permissions a document may be LOOKED UP for an action: its
    # view permissions OR the action's OWN operation permissions — each with
    # its own warehouse scope, never another's. Reaching a document authorizes
    # nothing: the policy and the workflow service still check the operation
    # and its own scope. :show is the document's own page, where its
    # operations are performed — reached through any of its operations.
    # Index lists are not lookups: they stay on the view permissions.
    #
    #   document     operations (each an existing permission list above)
    def document_operations(document)
      case document
      when :goods_receipt    then RECEIPTS
      when :stock_issue      then %i[create approve confirm cancel void].to_h { [ _1, issue(_1) ] }
      when :stock_transfer   then %i[create edit_pending approve reject cancel dispatch receive resolve].to_h { [ _1, transfer(_1) ] }
                                    .merge(void: transfer_void)
      when :stock_count      then COUNTS
      when :stock_adjustment then { void: ADJUSTMENTS }
      when :purchase_request then PURCHASE_REQUESTS
      else raise ArgumentError, "unknown inventory document #{document.inspect}"
      end
    end

    def document_visible(document)
      case document
      when :goods_receipt    then RECEIPTS_VISIBLE
      when :stock_issue      then issues_visible
      when :stock_transfer   then transfers_visible
      when :stock_count      then COUNTS_VISIBLE
      when :stock_adjustment then ADJUSTMENTS_VISIBLE
      when :purchase_request then PURCHASE_REQUESTS_VISIBLE
      else raise ArgumentError, "unknown inventory document #{document.inspect}"
      end
    end

    # The lookup list of `document` for `operations` (:show = all of them).
    # An unknown operation raises: every action declares its own.
    def lookup(document, *operations)
      raise ArgumentError, "name the operation(s) the lookup is for" if operations.empty?

      table = document_operations(document)
      lists = operations.flat_map { |operation| operation == :show ? table.values : [ table.fetch(operation) ] }
      (document_visible(document) + lists.flatten).uniq
    end
  end
end
