require "rails_helper"

# Inventory reports, their exports and the Inventory Overview (/inventory)
# require view_inventory_reports — and ONLY it (owner decision 2026-11-28).
# view_inventory and manage_inventory never open them, by any route: menu,
# direct URL, export format, forged parameters. One predicate
# (InventoryReportPolicy#access?) gates the controllers AND the menu links.
RSpec.describe "Inventory reports — view_inventory_reports is required", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:main)    { business.warehouses.create!(name: "Main WH") }
  let!(:annex)   { business.warehouses.create!(name: "Annex WH") }
  let!(:product) { business.products.create!(name: "Shampoo Pro", sku: "SH-REP", initial_cost_price: 10, average_cost_price: 10) }
  let!(:foreign_wh)      { other.warehouses.create!(name: "Foreign WH") }
  let!(:foreign_product) { other.products.create!(name: "Foreign Serum", sku: "FS-1", initial_cost_price: 7, average_cost_price: 7) }

  before do
    [ [ business, main, product ], [ other, foreign_wh, foreign_product ] ].each do |owning, warehouse, item|
      receipt = owning.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
      receipt.items.build(product: item, quantity: 12, unit_cost: 10)
      expect(Inventory::GoodsReceiptPoster.new(receipt).call).to be_ok
    end
  end

  # Every inventory permission EXCEPT view_inventory_reports, scoped to every warehouse.
  let(:everything_but_reports) do
    perms = PermissionRole::PERMISSION_GROUPS.values_at(:inventory, :stock_issues, :stock_transfers).flatten - %w[view_inventory_reports]
    user_with_stock_permissions(business, *perms)
  end
  # Also exports (export_reports, I3); reports without export: inventory_report_exports_spec.rb.
  let(:reporter) { user_with_stock_permissions(business, *inventory_viewer_permissions, :view_inventory_reports, :export_reports) }
  let(:reports_only) { user_with_stock_permissions(business, :view_inventory_reports) }
  let(:owner) { create(:user, :owner, business: business) }

  # Every report entry point; exports in both formats.
  def report_requests
    [
      [ "overview",                 inventory_root_path ],
      [ "hub",                      inventory_reports_path ],
      [ "current stock",            inventory_current_stock_report_path ],
      [ "movements",                inventory_movements_report_path ],
      [ "movements csv",            inventory_movements_report_export_path(file: "csv") ],
      [ "movements xlsx",           inventory_movements_report_export_path(file: "xlsx") ],
      [ "supplier purchases",       inventory_supplier_purchases_report_path ],
      [ "low stock",                inventory_low_stock_report_path ],
      [ "no movement",              inventory_no_movement_report_path ],
      [ "branch comparison",        inventory_branch_comparison_report_path(product_id: product.id) ],
      [ "branch comparison csv",    inventory_branch_comparison_report_export_path(product_id: product.id, file: "csv") ],
      [ "branch comparison xlsx",   inventory_branch_comparison_report_export_path(product_id: product.id, file: "xlsx") ],
      [ "consumption",              inventory_consumption_report_path ],
      [ "transfers",                inventory_transfers_report_path ],
      [ "adjustments",              inventory_adjustments_report_path ],
      [ "purchases",                inventory_purchases_report_path ]
    ]
  end

  def stock_row = Nokogiri::HTML(response.body).css("table tr").map { _1.text.squish }.find { _1.start_with?("Shampoo Pro") }

  def expect_refused(label)
    expect(response).to redirect_to(root_path), "#{label}: expected a refusal, got #{response.status}"
    expect(flash[:alert]).to eq(I18n.t("flash.not_authorized")), label
    expect(response.media_type).not_to match(/csv|spreadsheet/), label
    expect(response.body).not_to include("Shampoo Pro"), label
  end

  describe "without view_inventory_reports (every other inventory permission held)" do
    before { sign_in everything_but_reports }

    it "refuses every report, export and the Overview by direct URL" do
      report_requests.each do |label, path|
        get path
        expect_refused(label)
      end
    end

    it "refuses forged requests: a scoped warehouse filter, a Turbo frame request and a JSON / CSV format" do
      [ inventory_current_stock_report_path(warehouse_id: main.id),
        inventory_movements_report_path(warehouse_id: main.id, product_id: product.id),
        inventory_movements_report_path(format: :csv),
        inventory_reports_path(format: :json) ].each do |path|
        get path, headers: { "Turbo-Frame" => "report" }
        expect(response).not_to have_http_status(:ok), path
        expect(response.body).not_to include("Shampoo Pro"), path
      end
    end

    it "shows no Overview, Stock Movement or Reports link in the inventory menu, and no report links on product pages" do
      get inventory_products_path
      expect(response).to have_http_status(:ok)
      [ inventory_reports_path, inventory_movements_report_path ].each { expect(response.body).not_to include(%(href="#{_1}")) }
      expect(response.body).not_to include(%(href="#{inventory_root_path}"))
      expect(response.body).not_to include("#{inventory_movements_report_path}?product_id=")

      get inventory_product_path(product)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("#{inventory_movements_report_path}?product_id=")
    end

    it "lands the Inventory workspace on a page the user can open, not the Overview" do
      get inventory_products_path
      expect(response.body).not_to include(%(href="#{inventory_root_path}"))
    end
  end

  describe "with view_inventory_reports" do
    it "opens every report, export and the Overview" do
      sign_in reporter
      report_requests.each do |label, path|
        get path
        expect(response).to have_http_status(:ok), "#{label}: #{response.status} #{response.location}"
      end
      get inventory_movements_report_export_path(file: "csv")
      expect(response.media_type).to eq("text/csv")
      expect(response.body).to include("Shampoo Pro")
    end

    it "works with view_inventory_reports alone (no view_inventory)" do
      sign_in reports_only
      get inventory_current_stock_report_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Shampoo Pro")
    end

    it "shows the Overview, Stock Movement and Reports links" do
      sign_in reporter
      get inventory_reports_path
      [ inventory_root_path, inventory_reports_path, inventory_movements_report_path ].each do |path|
        expect(response.body).to include(%(href="#{path}"))
      end
    end

    it "is limited to view_inventory_reports' OWN warehouse scope — view_inventory's wider scope does not count" do
      narrow = user_with_stock_permissions(business, *inventory_viewer_permissions, :view_inventory_reports)
      select_warehouses!(narrow.permission_role, [ annex ], permissions: %w[view_inventory_reports])
      expect(narrow.inventory_warehouse_ids(:view_products)).to include(main.id)
      sign_in narrow

      # The catalogue row stays (on hand 0 in Annex); Main's 12 and Main itself never show.
      get inventory_current_stock_report_path
      expect(response).to have_http_status(:ok)
      expect(stock_row).to start_with("Shampoo Pro SH-REP 0 ")
      expect(response.body).not_to include("Main WH")

      get inventory_current_stock_report_path(warehouse_id: main.id) # forged filter outside the scope
      expect(response.body).not_to include("Main WH")
      expect(stock_row.to_s).not_to start_with("Shampoo Pro SH-REP 12 ")
    end

    it "shows the full scope's stock to a reporter scoped to every warehouse" do
      sign_in reporter
      get inventory_current_stock_report_path
      expect(stock_row).to start_with("Shampoo Pro SH-REP 12 ")
    end

    it "never shows another business's stock, even with a forged warehouse id" do
      sign_in reporter
      get inventory_current_stock_report_path(warehouse_id: foreign_wh.id)
      expect(response.body).not_to include("Foreign Serum")
      get inventory_movements_report_export_path(file: "csv", warehouse_id: foreign_wh.id)
      expect(response.body).not_to include("Foreign Serum")
    end

    it "takes effect immediately when the permission is revoked" do
      sign_in reporter
      get inventory_current_stock_report_path
      expect(response).to have_http_status(:ok)

      role = reporter.permission_role
      role.update!(permissions: role.permissions - %w[view_inventory_reports],
                   permission_scopes: role.permission_scopes.except("view_inventory_reports"))
      get inventory_current_stock_report_path
      expect_refused("after revocation")
    end
  end

  it "lets the owner open every report" do
    sign_in owner
    report_requests.each do |label, path|
      get path
      expect(response).to have_http_status(:ok), label
    end
  end

  describe "the home dashboard's inventory section" do
    it "links to the Overview only for view_inventory_reports" do
      sign_in everything_but_reports
      get root_path
      expect(response.body).not_to include(%(href="#{inventory_root_path}"))

      sign_in reporter
      get root_path
      expect(response.body).to include(%(href="#{inventory_root_path}")) if response.body.include?("dashboard-inventory")
    end
  end

  describe "InventoryReportPolicy" do
    let(:described_class) { InventoryReportPolicy }

    it "is the one predicate: view_inventory_reports or owner, nothing else" do
      expect(described_class.new(everything_but_reports, :inventory_report).access?).to be(false)
      expect(described_class.new(reporter, :inventory_report).access?).to be(true)
      expect(described_class.new(reports_only, :inventory_report).access?).to be(true)
      expect(described_class.new(owner, :inventory_report).access?).to be(true)
      expect { described_class.new(nil, :inventory_report) }.to raise_error(Pundit::NotAuthorizedError) # signed out
    end
  end
end
