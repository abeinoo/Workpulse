require "rails_helper"

# Per-warehouse low-stock alert exclusion (2026-12-02). A threshold of 0 takes
# part in detection (stock at 0 alerts); leaving a pair out is the explicit
# exclude_from_low_stock_alerts flag. One rule
# (ProductWarehouseSetting#low_stock_at?) is read by every detection path:
# LowStockQuery (alerts, Low Stock report, dashboards, purchasing picker,
# products badge), AvailabilityFigures (warehouse Products tab, product card)
# and TransferReplenishment (Get Low-Stock Products).
RSpec.describe "Low-stock alert exclusion" do
  let(:business) { create(:business) }
  let!(:main)    { business.warehouses.create!(name: "Main", kind: "central") }
  let!(:branch)  { business.warehouses.create!(name: "Branch") }

  def product(name = "P-#{SecureRandom.hex(3)}")
    business.products.create!(name: name, sku: name.upcase, initial_cost_price: 1, average_cost_price: 1)
  end

  def configure(item, warehouse, low:, excluded: false)
    ProductWarehouseSetting.create!(product: item, warehouse: warehouse, business: business, low_stock_level: low,
                                    reorder_quantity: 0, exclude_from_low_stock_alerts: excluded)
  end

  def stock(item, warehouse, qty)
    return if qty.zero?

    InventoryMovement.create!(business: business, product: item, warehouse: warehouse, direction: :in, reason: :opening_balance,
                              quantity: qty, unit_cost: 1, occurred_on: Date.new(2026, 1, 1))
  end

  def alert_pairs = Inventory::LowStockQuery.new(business).alerts.map { |a| [ a.product.id, a.warehouse_id ] }
  def report_pairs = Inventory::Reports::LowStock.new(business).rows.map { |r| [ r.product.id, r.warehouse_id ] }

  def figures_low?(item, warehouse)
    setting = ProductWarehouseSetting.find_by(product: item, warehouse: warehouse)
    Inventory::AvailabilityFigures.build([ [ item, warehouse, setting ] ]).first.low_stock?
  end

  def replenishment_ids(destination)
    Inventory::TransferReplenishment.new(business: business, source_warehouse_id: main.id, destination_warehouse_id: destination.id)
                                    .suggestions.map { |s| s.product.id }
  end

  # Every detection path, for one pair: all must agree.
  def detected_everywhere?(item, warehouse)
    results = {
      alerts: alert_pairs.include?([ item.id, warehouse.id ]),
      report: report_pairs.include?([ item.id, warehouse.id ]),
      figures: figures_low?(item, warehouse),
      replenishment: replenishment_ids(warehouse).include?(item.id)
    }
    expect(results.values.uniq.size).to eq(1), "detection paths disagree: #{results.inspect}"
    results.values.first
  end

  describe "the rule, through every detection path" do
    [
      { low: 0, on_hand: 0, excluded: false, low_stock: true,  name: "threshold 0, stock 0, not excluded → appears" },
      { low: 0, on_hand: 1, excluded: false, low_stock: false, name: "threshold 0, stock 1, not excluded → does not appear" },
      { low: 5, on_hand: 3, excluded: false, low_stock: true,  name: "threshold 5, stock 3, not excluded → appears" },
      { low: 5, on_hand: 3, excluded: true,  low_stock: false, name: "threshold 5, stock 3, excluded → does not appear" },
      { low: 0, on_hand: 0, excluded: true,  low_stock: false, name: "threshold 0, stock 0, excluded → does not appear" }
    ].each do |example|
      it example[:name] do
        item = product
        configure(item, branch, low: example[:low], excluded: example[:excluded])
        stock(item, branch, example[:on_hand])

        expect(detected_everywhere?(item, branch)).to eq(example[:low_stock])
      end
    end
  end

  it "an exclusion in one warehouse does not affect the same product in another warehouse" do
    item = product
    configure(item, main,   low: 5, excluded: true)
    configure(item, branch, low: 5, excluded: false)
    stock(item, main, 3)
    stock(item, branch, 3)

    expect(alert_pairs).to eq([ [ item.id, branch.id ] ])
    expect(figures_low?(item, main)).to be(false)
    expect(figures_low?(item, branch)).to be(true)
  end

  it "is independent of the notification switch: detected pairs stay detected, excluded ones never notify" do
    quiet = product("quiet")
    configure(quiet, branch, low: 5).update!(receive_low_stock_notification: false)
    excluded = product("excluded")
    configure(excluded, branch, low: 5, excluded: true)

    alerts = Inventory::LowStockQuery.new(business).alerts
    expect(alerts.map(&:product)).to eq([ quiet ])          # detected (reports, pickers)
    expect(alerts.select(&:notifiable?)).to be_empty        # dashboard notification surfaces
  end

  it "is independent of the warehouse exclusion: an Inactive pair never alerts, and its flag is kept" do
    item = product
    row = configure(item, branch, low: 5, excluded: true)
    row.update!(status: "inactive", status_changed_at: Time.current)
    expect(alert_pairs).to be_empty
    expect(row.reload.exclude_from_low_stock_alerts).to be(true)
  end

  it "counts in the dashboard KPIs only when not excluded" do
    counted = product("counted")
    configure(counted, branch, low: 0)
    configure(product("excluded"), branch, low: 0, excluded: true)

    overview = Inventory::Reports::Overview.new(business)
    expect(overview.low_stock_alerts.map(&:product)).to eq([ counted ])
  end

  describe "existing rows after the migration" do
    it "the column defaults to false and is NOT NULL, so every existing row stays included" do
      column = ProductWarehouseSetting.columns_hash["exclude_from_low_stock_alerts"]
      expect(column.default).to eq("false")
      expect(column.null).to be(false)
    end

    it "a row stored without the flag (as before the migration) keeps alerting by its threshold" do
      item = product
      row = configure(item, branch, low: 5)
      ProductWarehouseSetting.connection.execute(
        "UPDATE product_warehouse_settings SET exclude_from_low_stock_alerts = DEFAULT WHERE id = #{row.id}"
      )
      stock(item, branch, 2)
      expect(row.reload.exclude_from_low_stock_alerts).to be(false)
      expect(detected_everywhere?(item, branch)).to be(true)
    end
  end
end
