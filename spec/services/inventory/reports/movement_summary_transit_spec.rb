require "rails_helper"

# BUG-077: the Inventory dashboard's movement summary must add up to the
# ledger's net movement for via-transit transfers too. The ledger legs:
#
#   dispatch   transfer_out (source)  + transit_in  (transit)
#   receipt    transit_out  (transit) + transfer_in (destination)
#   return     transit_out  (transit) + transfer_return (source)
#   write-off  transfer_loss (transit)
#
# Physical warehouses: transfer_out → Transfers out; transfer_in and
# transfer_return → Transfers in. Transit legs → the signed "In transit"
# bucket (the change in goods in transit), shown only to a viewer of every
# warehouse — the transit warehouse is never in a scoped viewer's warehouses.
RSpec.describe Inventory::Reports::MovementSummary, "via-transit transfers (BUG-077)", type: :model do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:central) { business.warehouses.create!(name: "Central", kind: "central") }
  let!(:shoubra) { business.warehouses.create!(name: "Shoubra") }
  let!(:shampoo) { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10) }
  let!(:wax)     { business.products.create!(name: "Wax", sku: "WX-1", initial_cost_price: 4, average_cost_price: 4) }
  let(:today)    { BusinessDay.current(context: business) }

  before do
    opening(shampoo, central, 100, on: today - 60)
    opening(shampoo, shoubra, 20, on: today - 60)
    opening(wax, central, 50, on: today - 60)
  end

  def opening(product, warehouse, qty, on:)
    InventoryMovement.create!(business: business, product: product, warehouse: warehouse, direction: :in, reason: :opening_balance,
                              quantity: qty, unit_cost: product.average_cost_price, occurred_on: on)
  end

  def svc(klass, transfer, **args)
    klass.new(stock_transfer_id: transfer.id, actor: owner, **args).call.tap { |r| raise r.error.to_s unless r.ok? }
  end

  def approved_transfer(lines, from: central, to: shoubra)
    items = lines.each_with_index.to_h { |(product, qty), i| [ i.to_s, { product_id: product.id, quantity: qty } ] }
    t = Inventory::StockTransferDraftService.new(actor: owner, attributes: {
      source_warehouse_id: from.id, destination_warehouse_id: to.id, items_attributes: items
    }).call.transfer
    svc(Inventory::StockTransferSubmission, t)
    svc(Inventory::StockTransferApproval, t)
    t.reload
  end

  def dispatched_transfer(lines, **opts) = approved_transfer(lines, **opts).tap { |t| svc(Inventory::StockTransferDispatch, t) }.reload

  def item_for(transfer, product) = transfer.items.find_by!(product: product)

  def period(key = "30d", **opts) = Inventory::Reports::Period.new(business, key: key, **opts)

  def summary(warehouse_ids: nil, at: period) = described_class.new(business, period: at, warehouse_ids: warehouse_ids)

  def ledger_net(warehouse_ids: nil, at: period)
    rel = InventoryMovement.where(business: business, occurred_on: at.range)
    rel = rel.where(warehouse_id: warehouse_ids) if warehouse_ids
    rel.sum(Arel.sql(Inventory::StockLevels::SIGNED))
  end

  def ledger_value(warehouse_ids: nil, at: period)
    rel = InventoryMovement.where(business: business, occurred_on: at.range)
    rel = rel.where(warehouse_id: warehouse_ids) if warehouse_ids
    rel.sum(Arel.sql("CASE WHEN direction = 'in' THEN quantity * unit_cost ELSE -(quantity * unit_cost) END"))
  end

  def on_hand(warehouse) = InventoryMovement.where(business: business, warehouse: warehouse, product: shampoo).sum(Arel.sql(Inventory::StockLevels::SIGNED))

  def transit = Inventory::TransitWarehouse.find_for(business)

  def quantities(s) = s.totals.transform_values(&:quantity)

  def expect_reconciled(warehouse_ids: nil, at: period)
    s = summary(warehouse_ids: warehouse_ids, at: at)
    expect(s.net.quantity).to eq(ledger_net(warehouse_ids: warehouse_ids, at: at))
    expect(s.net.value).to eq(ledger_value(warehouse_ids: warehouse_ids, at: at))
    s
  end

  describe "the buckets add up to the ledger's net movement (the reported reproduction)" do
    it "for a viewer of every warehouse: dispatch 30, receive 26, return 3, write off 1" do
      t = dispatched_transfer([ [ shampoo, 30 ] ])
      item = item_for(t, shampoo)
      svc(Inventory::StockTransferReceiving, t, quantities: { item.id => 26 }, close_shortfall: true)
      svc(Inventory::StockTransferDiscrepancyResolution, t.reload, entries: { item.id => { "return_to_source" => 3 } }, reason: "back")
      svc(Inventory::StockTransferDiscrepancyResolution, t.reload, entries: { item.id => { "write_off" => 1 } }, reason: "lost")

      s = expect_reconciled
      expect(s.net.quantity).to eq(-1) # only the write-off left the business
      expect(quantities(s)).to include(transfers_out: 30, transfers_in: 29, in_transit: 0)
      expect([ s.transit_losses.quantity, s.transit_losses.value ]).to eq([ 1, 10 ])
    end

    it "for a viewer of the source warehouse only: the returned 3 are a transfer in" do
      t = dispatched_transfer([ [ shampoo, 30 ] ])
      item = item_for(t, shampoo)
      svc(Inventory::StockTransferReceiving, t, quantities: { item.id => 26 }, close_shortfall: true)
      svc(Inventory::StockTransferDiscrepancyResolution, t.reload, entries: { item.id => { "return_to_source" => 3 } }, reason: "back")
      svc(Inventory::StockTransferDiscrepancyResolution, t.reload, entries: { item.id => { "write_off" => 1 } }, reason: "lost")

      s = expect_reconciled(warehouse_ids: [ central.id ])
      expect(quantities(s)).to include(transfers_out: 30, transfers_in: 3, in_transit: 0)
      expect(s.net.quantity).to eq(-27)
      expect(s.net.quantity).to eq(on_hand(central) - 100) # 100 shampoo opened before the period
    end
  end

  describe "the transfer lifecycle, for a viewer of every warehouse" do
    it "moves nothing while drafted, approved (reserved) or cancelled before dispatch" do
      t = approved_transfer([ [ shampoo, 30 ] ])
      expect(summary.movement_count).to eq(0)
      svc(Inventory::StockTransferCancellation, t, reason: "not needed")
      s = expect_reconciled
      expect(s.totals.values.map(&:quantity)).to all(eq(0))
      expect(s.transit_losses.quantity).to eq(0)
    end

    it "keeps dispatched stock in the business: out of the source, into transit, in neither warehouse" do
      dispatched_transfer([ [ shampoo, 30 ] ])
      s = expect_reconciled
      expect(quantities(s)).to include(transfers_out: 30, transfers_in: 0, in_transit: 30)
      expect([ s.net.quantity, s.net.value ]).to eq([ 0, 0 ])
      expect([ on_hand(central), on_hand(shoubra), on_hand(transit) ]).to eq([ 70, 20, 30 ])
    end

    it "moves a full receipt from transit into the destination" do
      t = dispatched_transfer([ [ shampoo, 30 ] ])
      svc(Inventory::StockTransferReceiving, t, quantities: { item_for(t, shampoo).id => 30 })
      s = expect_reconciled
      expect(quantities(s)).to include(transfers_out: 30, transfers_in: 30, in_transit: 0)
      expect(s.net.quantity).to eq(0)
      expect([ on_hand(central), on_hand(shoubra), on_hand(transit) ]).to eq([ 70, 50, 0 ])
    end

    it "leaves the unreceived remainder of a partial receipt in transit" do
      t = dispatched_transfer([ [ shampoo, 30 ] ])
      svc(Inventory::StockTransferReceiving, t, quantities: { item_for(t, shampoo).id => 12 })
      s = expect_reconciled
      expect(quantities(s)).to include(transfers_out: 30, transfers_in: 12, in_transit: 18)
      expect(s.net.quantity).to eq(0)
      expect(on_hand(transit)).to eq(18)
    end

    it "refuses a receipt beyond what is in transit and changes nothing" do
      t = dispatched_transfer([ [ shampoo, 30 ] ])
      before = quantities(summary)
      result = Inventory::StockTransferReceiving.new(stock_transfer_id: t.id, actor: owner,
                                                     quantities: { item_for(t, shampoo).id => 31 }).call
      expect(result).not_to be_ok
      expect(quantities(expect_reconciled)).to eq(before)
    end

    it "refuses a second return of an already resolved shortfall and changes nothing" do
      t = dispatched_transfer([ [ shampoo, 30 ] ])
      item = item_for(t, shampoo)
      svc(Inventory::StockTransferReceiving, t, quantities: { item.id => 25 }, close_shortfall: true)
      svc(Inventory::StockTransferDiscrepancyResolution, t.reload, entries: { item.id => { "return_to_source" => 5 } }, reason: "back")
      before = quantities(summary)
      again = Inventory::StockTransferDiscrepancyResolution.new(stock_transfer_id: t.id, actor: owner,
                                                                entries: { item.id => { "return_to_source" => 5 } }, reason: "again").call
      expect(again).not_to be_ok
      expect(quantities(expect_reconciled)).to eq(before)
      expect(before).to include(transfers_out: 30, transfers_in: 30, in_transit: 0)
    end

    it "adds several products and several transfers without counting any leg twice" do
      a = dispatched_transfer([ [ shampoo, 10 ], [ wax, 20 ] ])
      b = dispatched_transfer([ [ shampoo, 5 ] ])
      dispatched_transfer([ [ shampoo, 4 ] ], from: shoubra, to: central)
      svc(Inventory::StockTransferReceiving, a, quantities: { item_for(a, shampoo).id => 10, item_for(a, wax).id => 15 })
      svc(Inventory::StockTransferReceiving, b, quantities: { item_for(b, shampoo).id => 5 })

      s = expect_reconciled
      expect(quantities(s)).to include(transfers_out: 39, transfers_in: 30, in_transit: 9) # 5 wax + 4 shampoo on the way
      expect(s.totals[:in_transit].value).to eq((5 * 4) + (4 * 10))
      expect(s.net.quantity).to eq(0)
      expect(InventoryMovement.where(business: business, warehouse: transit).sum(Arel.sql(Inventory::StockLevels::SIGNED))).to eq(9)
    end
  end

  describe "reporting periods" do
    it "shows a dispatch in one period and its receipt in the next as transit filling, then emptying" do
      t = travel_to(5.days.ago) { dispatched_transfer([ [ shampoo, 30 ] ]) }
      svc(Inventory::StockTransferReceiving, t, quantities: { item_for(t, shampoo).id => 30 })

      earlier = period("custom", from: (today - 10).iso8601, to: (today - 1).iso8601)
      today_only = period("today")
      expect(quantities(expect_reconciled(at: earlier))).to include(transfers_out: 30, transfers_in: 0, in_transit: 30)
      expect(quantities(expect_reconciled(at: today_only))).to include(transfers_out: 0, transfers_in: 30, in_transit: -30)
      expect(quantities(expect_reconciled)).to include(transfers_out: 30, transfers_in: 30, in_transit: 0)
    end
  end

  describe "warehouse scope and business isolation" do
    before do
      t = dispatched_transfer([ [ shampoo, 30 ] ])
      svc(Inventory::StockTransferReceiving, t, quantities: { item_for(t, shampoo).id => 20 }, close_shortfall: true)
      svc(Inventory::StockTransferDiscrepancyResolution, t.reload, entries: { item_for(t, shampoo).id => { "write_off" => 10 } }, reason: "lost")
    end

    it "never shows transit to a viewer limited to some warehouses (not even both ends of the transfer)" do
      [ [ central.id ], [ shoubra.id ], [ central.id, shoubra.id ] ].each do |ids|
        s = expect_reconciled(warehouse_ids: ids)
        expect(s).not_to be_transit_visible
        expect(s.totals[:in_transit].quantity).to eq(0)
        expect(s.transit_losses.quantity).to eq(0)
      end
      expect(quantities(summary(warehouse_ids: [ shoubra.id ]))).to include(transfers_in: 20, transfers_out: 0)
      expect(summary).to be_transit_visible
      expect(summary.transit_losses.quantity).to eq(10)
    end

    it "ignores another business's transfers" do
      other = create(:business)
      other_owner = create(:user, :owner, business: other)
      src = other.warehouses.create!(name: "Src", kind: "central")
      dst = other.warehouses.create!(name: "Dst")
      p = other.products.create!(name: "X", sku: "X-1", initial_cost_price: 1, average_cost_price: 1)
      InventoryMovement.create!(business: other, product: p, warehouse: src, direction: :in, reason: :opening_balance,
                                quantity: 500, unit_cost: 1, occurred_on: today)
      t = Inventory::StockTransferDraftService.new(actor: other_owner, attributes: {
        source_warehouse_id: src.id, destination_warehouse_id: dst.id, items_attributes: { "0" => { product_id: p.id, quantity: 400 } }
      }).call.transfer
      [ Inventory::StockTransferSubmission, Inventory::StockTransferApproval, Inventory::StockTransferDispatch ].each do |k|
        k.new(stock_transfer_id: t.id, actor: other_owner).call.tap { |r| raise r.error.to_s unless r.ok? }
      end

      s = expect_reconciled
      expect(quantities(s)).to include(transfers_out: 30, transfers_in: 20, in_transit: 0)
      expect(s.transit_losses.quantity).to eq(10)
    end
  end
end
