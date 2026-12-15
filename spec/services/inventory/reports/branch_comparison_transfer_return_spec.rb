require "rails_helper"

# Branch Comparison's per-warehouse reconciliation (opening + flows = closing,
# checked against the Current Stock figure) with a via-transit transfer whose
# shortfall is partly RETURNED to the source warehouse (transfer_return IN) and
# partly written off (transfer_loss, in the transit warehouse — never an
# operational row).
RSpec.describe Inventory::Reports::BranchComparison, "transfer returns", type: :model do
  let(:business) { create(:business) }
  let!(:source)  { business.warehouses.create!(name: "Main", kind: "central") }
  let!(:dest)    { business.warehouses.create!(name: "Annex") }
  let!(:product) { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10) }
  let(:boss) do
    user_with_stock_permissions(business, :view_stock_transfers, :create_stock_transfers, :approve_stock_transfers,
                                :dispatch_stock_transfers, :receive_stock_transfers, :resolve_stock_transfer_discrepancies,
                                :self_approve_stock_transfers, name: "Boss")
  end
  let(:today) { BusinessDay.current(context: business) }

  before do
    InventoryMovement.create!(business: business, product: product, warehouse: source, direction: :in, reason: :opening_balance,
                              quantity: 100, unit_cost: 10, occurred_on: today - 30)

    attrs = { source_warehouse_id: source.id, destination_warehouse_id: dest.id,
              items_attributes: { "0" => { product_id: product.id, quantity: 30 } } }
    transfer = Inventory::StockTransferDraftService.new(actor: boss, attributes: attrs).call.tap { |r| raise r.error unless r.ok? }.transfer
    expect(Inventory::StockTransferSubmission.new(stock_transfer_id: transfer.id, actor: boss).call).to be_ok
    expect(Inventory::StockTransferApproval.new(stock_transfer_id: transfer.id, actor: boss).call).to be_ok
    expect(Inventory::StockTransferDispatch.new(stock_transfer_id: transfer.id, actor: boss).call).to be_ok
    line = transfer.items.sole
    expect(Inventory::StockTransferReceiving.new(stock_transfer_id: transfer.id, actor: boss, quantities: { line.id => 26 },
                                                 close_shortfall: true).call).to be_ok
    expect(Inventory::StockTransferDiscrepancyResolution.new(stock_transfer_id: transfer.id, actor: boss,
                                                             entries: { line.id => { "return_to_source" => 3, "write_off" => 1 } },
                                                             reason: "Damaged in delivery").call).to be_ok
  end

  def report = described_class.new(business, product_id: product.id, from: today - 7, to: today, today: today)
  def row(warehouse) = report.warehouse_rows.find { |r| r.warehouse == warehouse }

  it "the ledger is as expected: 100 − 30 + 3 at the source, 26 at the destination" do
    expect(product.stock_in(source)).to eq(73)
    expect(product.stock_in(dest)).to eq(26)
  end

  it "reconciles the source warehouse: the returned quantity is part of its flows" do
    source_row = row(source)

    expect(source_row.transfers_out).to eq(30)
    expect(source_row.closing).to eq(73)
    expect(source_row.current_stock).to eq(73)
    expect(source_row).to be_reconciles
  end

  it "reconciles the destination warehouse" do
    expect(row(dest)).to have_attributes(transfers_in: 26, closing: 26, current_stock: 26)
    expect(row(dest)).to be_reconciles
  end

  it "never shows the transit warehouse (the written-off unit stays there, out of every operational row)" do
    expect(report.warehouse_rows.map(&:warehouse)).to contain_exactly(source, dest)
  end
end
