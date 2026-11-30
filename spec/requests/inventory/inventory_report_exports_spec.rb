require "rails_helper"

# I3 (owner decision 2026-11-28): the inventory REPORT exports — Stock Movement
# and Branch Comparison, CSV and XLSX — need view_inventory_reports AND
# export_reports (InventoryReportPolicy#export?), server-side and in the UI.
# They cover the screen's rows: view_inventory_reports' own warehouse scope.
# Viewing the reports needs no export permission. The Stock Count CSV is an
# operational worksheet, not a report export: it keeps its own gate
# (StockCountPolicy#show? + the count's warehouse scope), never export_reports.
RSpec.describe "Inventory report exports (I3)", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main WH") }
  let!(:annex)   { business.warehouses.create!(name: "Annex WH") }
  let!(:shampoo) { business.products.create!(name: "Shampoo Pro", sku: "SH-EXP", initial_cost_price: 10, average_cost_price: 10) }
  let!(:towel)   { business.products.create!(name: "Annex Towel", sku: "TW-EXP", initial_cost_price: 4, average_cost_price: 4) }
  let!(:foreign_wh) { other.warehouses.create!(name: "Foreign WH") }
  let!(:serum)      { other.products.create!(name: "Foreign Serum", sku: "FS-EXP", initial_cost_price: 7, average_cost_price: 7) }

  before do
    [ [ business, main, shampoo ], [ business, annex, towel ], [ other, foreign_wh, serum ] ].each do |owning, warehouse, item|
      receipt = owning.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
      receipt.items.build(product: item, quantity: 12, unit_cost: 10)
      expect(Inventory::GoodsReceiptPoster.new(receipt).call).to be_ok
    end
  end

  let(:viewer)   { user_with_stock_permissions(business, *inventory_viewer_permissions, :view_inventory_reports) }
  let(:exporter) { user_with_stock_permissions(business, *inventory_viewer_permissions, :view_inventory_reports, :export_reports) }
  let(:export_only) { user_with_stock_permissions(business, *inventory_viewer_permissions, :export_reports) }

  def exports(product: shampoo)
    { "movements csv" => inventory_movements_report_export_path(file: "csv"),
      "movements xlsx" => inventory_movements_report_export_path(file: "xlsx"),
      "branch comparison csv" => inventory_branch_comparison_report_export_path(product_id: product.id, file: "csv"),
      "branch comparison xlsx" => inventory_branch_comparison_report_export_path(product_id: product.id, file: "xlsx") }
  end

  def expect_refused(label)
    expect(response).to redirect_to(root_path), "#{label}: #{response.status}"
    expect(flash[:alert]).to eq(I18n.t("flash.not_authorized")), label
    expect(response.media_type).not_to match(/csv|spreadsheet/), label
  end

  def file_text
    return response.body unless response.media_type.include?("spreadsheet")

    Roo::Excelx.new(StringIO.new(response.body)).then { |x| x.sheets.flat_map { |s| x.sheet(s).to_a.flatten.compact.map(&:to_s) }.join(" ") }
  end

  it "lets view_inventory_reports + export_reports download every export, in CSV and XLSX" do
    sign_in exporter
    exports.each do |label, path|
      get path
      expect(response).to have_http_status(:ok), label
      expect(response.media_type).to(label.end_with?("csv") ? eq("text/csv") : include("spreadsheet"))
      expect(response.headers["Content-Disposition"]).to include("attachment"), label
    end
    get inventory_movements_report_export_path(file: "csv")
    expect(response.body).to include("Shampoo Pro", "Annex Towel")
  end

  it "refuses every export without export_reports — while the reports themselves stay open" do
    sign_in viewer
    exports.each do |label, path|
      get path
      expect_refused(label)
    end
    get inventory_movements_report_path
    expect(response).to have_http_status(:ok)
    get inventory_branch_comparison_report_path(product_id: shampoo.id)
    expect(response).to have_http_status(:ok)
  end

  it "refuses every export to export_reports without view_inventory_reports" do
    sign_in export_only
    exports.each do |label, path|
      get path
      expect_refused(label)
    end
  end

  it "refuses forged formats and parameters (no file param, unknown file, .csv/.json, Turbo frame)" do
    sign_in viewer
    [ inventory_movements_report_export_path, inventory_movements_report_export_path(file: "pdf"),
      inventory_movements_report_export_path(format: :csv), inventory_movements_report_export_path(format: :json),
      inventory_branch_comparison_report_export_path(product_id: shampoo.id, file: "csv", export: "1") ].each do |path|
      get path, headers: { "Turbo-Frame" => "report" }
      expect(response).not_to have_http_status(:ok), path
      expect(response.body).not_to include("Shampoo Pro"), path
    end
  end

  it "shows the export links only to holders of both permissions, on every report page that offers them" do
    sign_in viewer
    [ inventory_reports_path, inventory_movements_report_path, inventory_branch_comparison_report_path(product_id: shampoo.id) ].each do |path|
      get path
      expect(response.body).not_to include(inventory_movements_report_export_path, inventory_branch_comparison_report_export_path), path
    end

    sign_in exporter
    get inventory_movements_report_path
    expect(response.body).to include(inventory_movements_report_export_path)
    get inventory_branch_comparison_report_path(product_id: shampoo.id)
    expect(response.body).to include(inventory_branch_comparison_report_export_path)
    get inventory_reports_path
    expect(response.body).to include(inventory_movements_report_export_path)
  end

  it "exports only view_inventory_reports' own warehouse scope — never view_inventory's, never a forged filter" do
    narrow = user_with_stock_permissions(business, *inventory_viewer_permissions, :view_inventory_reports, :export_reports)
    select_warehouses!(narrow.permission_role, [ main ], permissions: %w[view_inventory_reports])
    expect(narrow.inventory_warehouse_ids(:view_products)).to include(annex.id)
    sign_in narrow

    %w[csv xlsx].each do |file|
      get inventory_movements_report_export_path(file: file)
      expect(file_text).to include("Shampoo Pro")
      expect(file_text).not_to include("Annex Towel")

      get inventory_movements_report_export_path(file: file, warehouse_id: annex.id) # forged: outside the scope
      expect(file_text).not_to include("Annex Towel")
    end
  end

  it "never exports another business's data, even with forged ids" do
    sign_in exporter
    get inventory_movements_report_export_path(file: "csv", warehouse_id: foreign_wh.id, product_id: serum.id)
    expect(response.body).not_to include("Foreign Serum")
    get inventory_branch_comparison_report_export_path(product_id: serum.id, file: "csv")
    expect(response.body).not_to include("Foreign Serum")
  end

  it "takes effect immediately when export_reports is revoked" do
    sign_in exporter
    get inventory_movements_report_export_path(file: "csv")
    expect(response).to have_http_status(:ok)

    role = exporter.permission_role
    role.update!(permissions: role.permissions - %w[export_reports])
    get inventory_movements_report_export_path(file: "csv")
    expect_refused("after revocation")
    get inventory_movements_report_path
    expect(response).to have_http_status(:ok)
  end

  it "lets the owner export everything" do
    sign_in owner
    exports.each do |label, path|
      get path
      expect(response).to have_http_status(:ok), label
    end
  end

  describe "the Stock Count CSV (operational worksheet, not a report export)" do
    let(:count) do
      record_stock_count!(business: business, warehouse: main, counter: owner, lines: [ [ shampoo, 12 ] ], complete: true)
    end

    it "needs no export_reports: a count viewer of that warehouse downloads it" do
      counter_viewer = user_with_stock_permissions(business, *inventory_viewer_permissions, warehouses: [ main ])
      expect(counter_viewer.can?(:export_reports)).to be(false)
      sign_in counter_viewer
      get export_inventory_stock_count_path(count)
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/csv")
    end

    it "keeps its own gate: refused outside the viewer's warehouse scope and without a count view permission, even with export_reports" do
      sign_in user_with_stock_permissions(business, *inventory_viewer_permissions, :export_reports, warehouses: [ annex ])
      get export_inventory_stock_count_path(count)
      expect(response).not_to have_http_status(:ok)
      expect(response.media_type).not_to eq("text/csv")

      sign_in user_with_stock_permissions(business, :view_inventory_reports, :export_reports)
      get export_inventory_stock_count_path(count)
      expect(response).not_to have_http_status(:ok)
    end
  end
end
