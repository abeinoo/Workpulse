require "rails_helper"

# Catalogue access (2026-11-29): View (read-only) and Manage, independently,
# for warehouses, products and suppliers — enforced server-side on every
# action, inside the user's business, and never reaching stock operations.
# view_inventory / manage_inventory keep their former catalogue reach
# (compatibility: no existing role gains or loses anything).
RSpec.describe "Catalogue View / Manage permissions", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Store", kind: "central") }
  let!(:annex)   { business.warehouses.create!(name: "Annex Store", kind: "central") }
  let!(:product) { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 12) }
  let!(:archived) do
    business.products.create!(name: "Old Soap", sku: "OS-1", initial_cost_price: 3, average_cost_price: 3)
            .tap { _1.update!(active: false, archived_at: Time.current) }
  end
  let!(:supplier) { business.suppliers.create!(name: "Acme Supplies") }
  let!(:brand)    { business.brands.create!(name: "Acme") }

  let(:other)          { create(:business) }
  let!(:other_house)   { other.warehouses.create!(name: "Foreign Store", kind: "central") }
  let!(:other_product) { other.products.create!(name: "Foreign", sku: "FX-1", initial_cost_price: 1, average_cost_price: 1) }
  let!(:other_supplier) { other.suppliers.create!(name: "Foreign Supplier") }

  def user(*perms, warehouses: [ main ]) = user_with_stock_permissions(business, *perms, warehouses: warehouses)
  def refused! = expect(response).to(redirect_to(root_path))

  # Operational inventory screens a catalogue permission must never open.
  def expect_no_operations!
    [ inventory_stock_issues_path, inventory_stock_transfers_path, inventory_stock_adjustments_path,
      inventory_goods_receipts_path, inventory_purchase_requests_path, inventory_stock_counts_path ].each do |path|
      get path
      expect(response).to redirect_to(root_path), path
    end
  end

  describe "warehouses" do
    it "View Warehouses: lists and shows the warehouses of its own scope, read-only" do
      sign_in user(:view_warehouses)
      get inventory_warehouses_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Main Store")
      expect(response.body).not_to include("Annex Store", "Foreign Store")
      expect(response.body).not_to include("/inventory/warehouses/new")
      get inventory_warehouse_path(main)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(edit_inventory_warehouse_path(main))
      expect(response.body).to include("warehouse-products-tab") # its availability list is part of the warehouse (read-only)
      get inventory_warehouse_path(annex)
      expect(response).to have_http_status(:not_found)
      get inventory_warehouse_path(other_house)
      expect(response).to have_http_status(:not_found)
    end

    it "View Warehouses cannot create, edit or delete" do
      sign_in user(:view_warehouses)
      get edit_inventory_warehouse_path(main)
      refused!
      patch inventory_warehouse_path(main), params: { warehouse: { name: "Renamed" } }
      refused!
      expect(main.reload.name).to eq("Main Store")
      expect { delete inventory_warehouse_path(main) }.not_to change(Warehouse, :count)
      refused!
      expect_no_operations!
      # No independent creation for anyone (2026-12-03). Last: the unmatched route ends the session.
      expect { post "/inventory/warehouses", params: { warehouse: { name: "New" } } }.not_to change(Warehouse, :count)
      expect(response).to have_http_status(:not_found)
    end

    # Creation is only from a Location (2026-12-03): warehouse_creation_from_location_spec.rb.
    it "Manage Warehouses: edits and deletes inside its own scope only, creates nothing here — and opens no stock operation" do
      sign_in user(:view_warehouses, :manage_warehouses)
      patch inventory_warehouse_path(main), params: { warehouse: { name: "Main Renamed" } }
      expect(main.reload.name).to eq("Main Renamed")
      expect(AuditLog.where(auditable_type: "Warehouse", auditable_id: main.id, action: "update")).to exist
      patch inventory_warehouse_path(annex), params: { warehouse: { name: "Hijacked" } }
      expect(response).to have_http_status(:not_found) # outside its scope: not even visible
      expect(annex.reload.name).to eq("Annex Store")
      expect { delete inventory_warehouse_path(main) }.not_to change(Warehouse, :count) # a reason is required
      expect(flash[:alert]).to eq(I18n.t("inventory.warehouses.errors.reason_required"))
      expect { delete inventory_warehouse_path(main), params: { reason: "Closed" } }.to change(Warehouse, :count).by(-1)
      expect(AuditLog.where(auditable_type: "Warehouse", auditable_id: main.id, action: "destroy")).to exist
      expect_no_operations!
      expect { post "/inventory/warehouses", params: { warehouse: { name: "Depot 3" } } }.not_to change(Warehouse, :count)
      expect(response).to have_http_status(:not_found)
    end

    it "Manage Warehouses never reaches another business's warehouse" do
      sign_in user(:view_warehouses, :manage_warehouses)
      patch inventory_warehouse_path(other_house), params: { warehouse: { name: "Hijacked" } }
      expect(response).to have_http_status(:not_found)
      expect(other_house.reload.name).to eq("Foreign Store")
    end
  end

  describe "products" do
    def stock!(item, warehouse, quantity)
      InventoryMovement.create!(business: item.business, product: item, warehouse: warehouse, direction: :in,
                                reason: :opening_balance, quantity: quantity, unit_cost: item.average_cost_price,
                                occurred_on: Date.current)
    end

    def stock_cell(doc, item) = doc.at_css("##{ActionView::RecordIdentifier.dom_id(item, :stock)}")

    it "View Products: the catalogue with available stock of its own warehouse scope — never value or cost" do
      stock!(product, main, 5)
      stock!(product, annex, 7)
      stock!(other_product, other_house, 9)
      sign_in user(:view_products) # scoped to Main only
      get inventory_products_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Shampoo")
      expect(response.body).not_to include("Foreign")
      doc = Nokogiri::HTML(response.body)
      expect(stock_cell(doc, product).text).to include("5")       # Main only
      expect(stock_cell(doc, product).text).not_to include("12")  # never Annex's 7 added
      expect(doc.at_css("[data-testid='warehouse-select']").css("option").map(&:text)).to include("Main Store")
      expect(doc.at_css("[data-testid='warehouse-select']").css("option").map(&:text)).not_to include("Annex Store", "Foreign Store")
      %w[summary-low-stock summary-out-of-stock stock-status-filter].each { expect(doc.at_css("[data-testid='#{_1}']")).to be_present, _1 }
      expect(doc.at_css("[data-testid='summary-stock-value']")).to be_nil
      expect(doc.at_css(".products-table__cost")).to be_nil # no average cost
      expect(response.body).not_to include(%(href="#{new_inventory_product_path}"))
      expect(doc.at_css("[data-camera-scanner-new-product-url-value]")["data-camera-scanner-new-product-url-value"]).to be_blank

      get inventory_products_path(warehouse_id: main.id)
      expect(stock_cell(Nokogiri::HTML(response.body), product).text).to include("5")
      get inventory_products_path(warehouse_id: annex.id) # outside its scope
      refused!
      get inventory_products_path(warehouse_id: other_house.id) # another business
      refused!

      get inventory_product_path(product)
      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("[data-testid='product-show-stats']")).to be_nil # value / cost / movements stay with the inventory view
      expect(doc.at_css("[data-testid='product-show-details']")).to be_present
      expect(response.body).not_to include(edit_inventory_product_path(product))
      get inventory_product_path(other_product)
      expect(response).to have_http_status(:not_found)
      get inventory_brands_path
      expect(response).to have_http_status(:ok)
      get inventory_product_categories_path
      expect(response).to have_http_status(:ok)
    end

    it "View Products with an empty scope shows the catalogue with no stock reached" do
      stock!(product, main, 5)
      sign_in user(:view_products, warehouses: [])
      get inventory_products_path
      expect(response).to have_http_status(:ok)
      expect(stock_cell(Nokogiri::HTML(response.body), product).text).not_to include("5")
    end

    it "shows stock, value and average cost to a stock-valuation viewer" do
      stock!(product, main, 5)
      sign_in user(:view_products, :view_stock_valuation)
      get inventory_products_path
      doc = Nokogiri::HTML(response.body)
      expect(stock_cell(doc, product).text).to include("5")
      expect(doc.at_css("[data-testid='summary-stock-value']")).to be_present
      expect(doc.at_css(".products-table__cost")).to be_present
    end

    it "View Products cannot create, edit, archive or delete products, brands or categories" do
      sign_in user(:view_products)
      get new_inventory_product_path
      refused!
      expect { post inventory_products_path, params: { product: { name: "P", sku: "P-1", initial_cost_price: 1 } } }.not_to change(Product, :count)
      refused!
      patch inventory_product_path(product), params: { product: { name: "Renamed" } }
      refused!
      expect(product.reload.name).to eq("Shampoo")
      patch archive_inventory_product_path(product)
      refused!
      expect(product.reload).to be_active
      expect { delete inventory_product_path(archived) }.not_to change(Product, :count)
      refused!
      expect { post inventory_brands_path, params: { brand: { name: "B2" } } }.not_to change(Brand, :count)
      expect { post inventory_product_categories_path, params: { product_category: { name: "C2" } } }.not_to change(ProductCategory, :count)
      expect_no_operations!
    end

    it "Manage Products: creates, edits, archives and deletes products, brands and categories — no stock" do
      sign_in user(:view_products, :manage_products)
      expect { post inventory_products_path, params: { product: { name: "Conditioner", sku: "CO-1", initial_cost_price: 4 } } }
        .to change(Product, :count).by(1)
      patch inventory_product_path(product), params: { product: { name: "Shampoo Plus" } }
      expect(product.reload.name).to eq("Shampoo Plus")
      patch archive_inventory_product_path(product)
      expect(product.reload).not_to be_active
      expect { delete inventory_product_path(archived) }.to change(Product, :count).by(-1)
      expect { post inventory_brands_path, params: { brand: { name: "B2" } } }.to change(Brand, :count).by(1)
      expect { post inventory_product_categories_path, params: { product_category: { name: "C2" } } }.to change(ProductCategory, :count).by(1)
      expect(InventoryMovement.where(product: product)).to be_empty
      get inventory_product_path(product)
      expect(Nokogiri::HTML(response.body).at_css("[data-testid='product-show-stats']")).to be_nil # still no stock view
      expect_no_operations!
    end

    it "Manage Products never reaches another business's product" do
      sign_in user(:view_products, :manage_products)
      patch inventory_product_path(other_product), params: { product: { name: "Hijacked" } }
      expect(response).to have_http_status(:not_found)
      expect(other_product.reload.name).to eq("Foreign")
    end
  end

  describe "suppliers" do
    it "View Suppliers: list and details, read-only" do
      sign_in user(:view_suppliers)
      get inventory_suppliers_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Acme Supplies")
      expect(response.body).not_to include("Foreign Supplier", new_inventory_supplier_path)
      get inventory_supplier_path(supplier)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(edit_inventory_supplier_path(supplier))
      get inventory_supplier_path(other_supplier)
      expect(response).to have_http_status(:not_found)
    end

    it "View Suppliers cannot create, edit or delete" do
      sign_in user(:view_suppliers)
      get new_inventory_supplier_path
      refused!
      expect { post inventory_suppliers_path, params: { supplier: { name: "New" } } }.not_to change(Supplier, :count)
      refused!
      patch inventory_supplier_path(supplier), params: { supplier: { name: "Renamed" } }
      refused!
      expect(supplier.reload.name).to eq("Acme Supplies")
      expect { delete inventory_supplier_path(supplier) }.not_to change(Supplier, :count)
      refused!
      expect_no_operations!
    end

    it "Manage Suppliers: creates, edits and deletes — no purchasing, receiving or payments" do
      sign_in user(:view_suppliers, :manage_suppliers)
      expect { post inventory_suppliers_path, params: { supplier: { name: "Beta Supplies" } } }.to change(Supplier, :count).by(1)
      patch inventory_supplier_path(supplier), params: { supplier: { name: "Acme Renamed" } }
      expect(supplier.reload.name).to eq("Acme Renamed")
      expect { delete inventory_supplier_path(supplier) }.to change(Supplier, :count).by(-1)
      patch inventory_supplier_path(other_supplier), params: { supplier: { name: "Hijacked" } }
      expect(response).to have_http_status(:not_found)
      expect(other_supplier.reload.name).to eq("Foreign Supplier")
      expect_no_operations!
    end
  end

  describe "independence" do
    it "each View opens only its own resource" do
      sign_in user(:view_products)
      get inventory_suppliers_path
      refused!
      get inventory_warehouses_path
      refused!
    end

    it "shows each catalogue section in the Inventory navigation only to its viewers" do
      sign_in user(:view_suppliers)
      get inventory_suppliers_path
      expect(response.body).to include(inventory_suppliers_path)
      expect(response.body).not_to include(%(href="#{inventory_products_path}"))
      expect(response.body).not_to include(%(href="#{inventory_warehouses_path}"))
    end
  end

  describe "the retired view_inventory (2026-11-29)" do
    it "opens nothing — an uncleaned role holding it gets no catalogue, stock or warehouse page" do
      role = inventory_role!(business, name: "Uncleaned", permissions: %w[view_products], warehouses: [ main ])
      role.update_column(:permissions, %w[view_inventory]) # as an old role may still store it until the cleanup
      holder = create(:user, business: business).tap { _1.update_column(:permission_role_id, role.id) }
      expect(User.find(holder.id).can?(:view_inventory)).to be(false)
      sign_in holder
      [ inventory_products_path, inventory_suppliers_path, inventory_warehouses_path ].each do |path|
        get path
        expect(response).to redirect_to(root_path), path
      end
    end

    it "manage_inventory still administers warehouses, products and suppliers" do
      sign_in user(:manage_inventory)
      patch inventory_warehouse_path(main), params: { warehouse: { name: "Depot 9" } }
      expect(main.reload.name).to eq("Depot 9")
      expect { post inventory_suppliers_path, params: { supplier: { name: "Gamma" } } }.to change(Supplier, :count).by(1)
      patch inventory_product_path(product), params: { product: { name: "Shampoo X" } }
      expect(product.reload.name).to eq("Shampoo X")
    end

    it "keeps a saved role that held Manage Products / Suppliers before the View permissions existed (grandfathered)" do
      role = inventory_role!(business, name: "Legacy cataloguers", permissions: %w[view_products view_suppliers manage_products manage_suppliers],
                                       warehouses: [ main ])
      role.update_column(:permissions, %w[manage_products manage_suppliers]) # as saved before 2026-11-29
      role.reload.name = "Legacy cataloguers (renamed)"
      expect(role).to be_valid
      role.save!
      expect(role.reload.permissions).to contain_exactly("manage_products", "manage_suppliers")

      fresh = business.permission_roles.new(name: "New", permissions: %w[manage_products])
      expect(fresh).not_to be_valid
      expect(fresh.errors[:permissions].join).to include("view_products")
    end

    it "adds no warehouse administration or warehouse view to any preset" do
      PermissionRole::DEFAULT_PERMISSIONS_BY_ROLE_TYPE.each_value { expect(_1 & %w[view_warehouses manage_warehouses manage_products manage_suppliers]).to be_empty }
      PermissionRole::DEFAULT_PERMISSIONS_BY_ROLE_TYPE.each_value { expect(_1 & %w[view_inventory manage_product_availability]).to be_empty }
    end
  end

  describe "the catalogue definition" do
    it "scopes warehouses and View Products (its stock) to warehouses; Manage Products only optionally (Exclude); suppliers are business-wide" do
      expect(PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS).to include("view_warehouses", "manage_warehouses", "view_products")
      expect(PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS & %w[view_suppliers manage_suppliers]).to be_empty
      # 2026-12-01: manage_products' scope is optional and limits only the
      # product exclusion; the catalogue itself stays business-wide.
      expect(PermissionRole::OPTIONAL_WAREHOUSE_SCOPE_PERMISSIONS).to eq(%w[manage_products])
      expect(PermissionRole::REQUIRED_WAREHOUSE_SCOPE_PERMISSIONS).not_to include("manage_products")
      expect(Inventory::WarehousePermissions::PRODUCT_EXCLUSION).to eq(%w[manage_warehouses manage_products])
      expect(Inventory::WarehousePermissions::PRODUCT_STOCK).to eq(%w[view_products manage_inventory])
      expect(PermissionRole::PERMISSION_DEPENDENCIES.values_at("manage_warehouses", "manage_products", "manage_suppliers"))
        .to eq([ %w[view_warehouses], %w[view_products], %w[view_suppliers] ])
      %w[view_warehouses view_products view_suppliers].each { expect(PermissionRole::PERMISSION_DEPENDENCIES[_1]).to be_nil }
      expect(Inventory::WarehousePermissions.constants).not_to include(:VIEW_INVENTORY) # retired with view_inventory
    end

    it "shows every Access & Catalogue permission in exactly one Role Edit group (Manage Inventory apart)" do
      grouped = PermissionRolesHelper::INVENTORY_CATALOGUE_GROUPS.values.flatten
      expect(grouped.size).to eq(grouped.uniq.size)
      expect(grouped).to match_array(PermissionRolesHelper::INVENTORY_DISPLAY_SECTIONS[:access_catalogue] -
                                     PermissionRolesHelper::INVENTORY_BROAD_PERMISSIONS)
    end
  end
end
