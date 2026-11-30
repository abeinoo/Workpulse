require "rails_helper"

# P5.1 (owner decision 2026-11-28): a stock transfer operation that needs BOTH
# warehouses is authorized only when ONE qualifying permission covers both
# ends on its own scope. Scopes of different permissions are never combined
# (e.g. create_stock_transfers on the source + manage_inventory on the
# destination). Dispatch (source) and receive (destination) are unchanged.
# Creating is the exception since 2026-11-29: only the destination is checked
# (see the create block below).
# Every refusal is checked against the user who made the request and against
# unchanged transfers, statuses, stock and movements.
RSpec.describe "Stock transfers — one permission must cover both ends (P5.1)", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:other_owner) { create(:user, :owner, business: other) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:a)  { branch_warehouse_for(shubra, name: "WH A") }
  let!(:b)  { business.warehouses.create!(name: "WH B", kind: "central") }
  let!(:far) { create(:branch, business: other, name: "Far", branch_type: "sales") }
  let!(:f)  { branch_warehouse_for(far, name: "WH F") }
  let!(:f2) { other.warehouses.create!(name: "WH F2", kind: "central") }
  let!(:product)  { business.products.create!(name: "Gel", sku: "P51-1", initial_cost_price: 10, average_cost_price: 10) }
  let!(:fproduct) { other.products.create!(name: "Far Gel", sku: "P51-F", initial_cost_price: 10, average_cost_price: 10) }

  before do
    [ [ business, product, [ a, b ] ], [ other, fproduct, [ f, f2 ] ] ].each do |owning, item, warehouses|
      warehouses.each do |warehouse|
        receipt = owning.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
        receipt.items.build(product: item, quantity: 40, unit_cost: 10)
        expect(Inventory::GoodsReceiptPoster.new(receipt).call).to be_ok
      end
    end
  end

  # ── users: each permission gets its OWN warehouse list ────────────────────
  # grants: { permission => [warehouses] }
  def user_with(grants)
    perms = grants.keys.map(&:to_s)
    user_with_stock_permissions(business, *perms).tap do |user|
      grants.each { |permission, warehouses| select_warehouses!(user.permission_role, warehouses, permissions: [ permission.to_s ]) }
    end
  end

  def act_as(user)
    sign_out :user
    sign_in user
    get root_path
    expect(controller.current_user).to eq(user)
  end

  def request_as(user, verb, path, params = {})
    public_send(verb, path, params: params)
    expect(controller.current_user).to eq(user), "the request did not run as the intended user"
  end

  # ── transfers built by the owner through the real services ────────────────
  def draft(source = a, destination = b, owning: business, creator: owner, item: product)
    result = Inventory::StockTransferDraftService.new(actor: creator, attributes: {
      source_warehouse_id: source.id, destination_warehouse_id: destination.id,
      items_attributes: { "0" => { product_id: item.id, quantity: 4 } }
    }).call
    expect(result).to be_ok
    owning.stock_transfers.find(result.transfer.id)
  end

  def advance(transfer, *steps, creator: owner)
    steps.each do |step|
      result = case step
      when :submit   then Inventory::StockTransferSubmission.new(stock_transfer_id: transfer.id, actor: creator).call
      when :approve  then Inventory::StockTransferApproval.new(stock_transfer_id: transfer.id, actor: creator).call
      when :dispatch then Inventory::StockTransferDispatch.new(stock_transfer_id: transfer.id, actor: creator).call
      when :short    then Inventory::StockTransferReceiving.new(stock_transfer_id: transfer.id, actor: creator,
                                                                quantities: { transfer.items.first.id.to_s => "1" },
                                                                notes: nil, close_shortfall: "1").call
      end
      expect(result).to be_ok, "#{step}: #{result.error}"
    end
    transfer.reload
  end

  def pending(*ends, creator: owner, **opts)     = advance(draft(*ends, creator: creator, **opts), :submit, creator: creator)
  def awaiting(*ends, creator: owner, **opts)    = advance(draft(*ends, creator: creator, **opts), :submit, :approve, creator: creator)
  def in_transit(*ends, creator: owner, **opts)  = advance(draft(*ends, creator: creator, **opts), :submit, :approve, :dispatch, creator: creator)
  def discrepancy(*ends, creator: owner, **opts) = advance(draft(*ends, creator: creator, **opts), :submit, :approve, :dispatch, :short,
                                                           creator: creator)

  def direct_posted(source = a, destination = b, owning: business, item: product)
    t = owning.stock_transfers.build(source_warehouse: source, destination_warehouse: destination, transferred_on: Date.current)
    t.items.build(product: item, quantity: 2)
    save_stock_transfer_in_status!(t, :approved).reload
  end

  def snapshot(t = nil)
    rows = t ? [ StockTransfer.find(t.id).attributes.slice(*%w[status voided_at source_warehouse_id destination_warehouse_id notes]) ] : []
    rows + [ StockTransfer.count, InventoryMovement.count, product.stock_in(a), product.stock_in(b) ]
  end

  def create_params(source = a, destination = b)
    { stock_transfer: { source_warehouse_id: source.id, destination_warehouse_id: destination.id,
                        items_attributes: { "0" => { product_id: product.id, quantity: 2 } } } }
  end

  # The split arrangements of the two create-qualifying permissions.
  let(:split)         { user_with(view_stock_transfers: [ a, b ], create_stock_transfers: [ a ], manage_inventory: [ b ]) }
  let(:reverse_split) { user_with(view_stock_transfers: [ a, b ], create_stock_transfers: [ b ], manage_inventory: [ a ]) }
  # A create permission that reaches the SOURCE only.
  let(:source_only)   { user_with(view_stock_transfers: [ a, b ], create_stock_transfers: [ a ]) }

  # Owner decision 2026-11-29: creating / editing a draft / submitting needs
  # the DESTINATION inside a create permission's scope; the source may be any
  # operational warehouse of the business (StockTransferWorkflow.create_reaches?).
  # The one-permission rule (P5.1) still holds for every other both-ends operation.
  describe "create / edit draft / submit (create_stock_transfers, manage_inventory, manage_stock_transfers) — the destination decides" do
    it "creates A → B whenever ONE create permission reaches the destination B, whatever reaches the source" do
      [ split, reverse_split, source_only.tap { add_inventory_permissions!(_1, :manage_inventory, warehouses: [ b ]) },
        user_with(view_stock_transfers: [ a, b ], create_stock_transfers: [ a, b ]),
        user_with(view_stock_transfers: [ a, b ], manage_inventory: [ a, b ]),
        user_with(view_stock_transfers: [ b ], create_stock_transfers: [ b ]) ].each do |user|
        act_as user
        expect { request_as(user, :post, inventory_stock_transfers_path, create_params) }.to change(StockTransfer, :count).by(1)
      end
    end

    it "refuses A → B when no create permission reaches the destination B — creating nothing" do
      before = snapshot
      act_as source_only
      request_as(source_only, :post, inventory_stock_transfers_path, create_params)
      expect(response).to redirect_to(root_path)
      expect(snapshot).to eq(before)
    end

    it "refuses editing or submitting a draft whose destination the user's create scope does not reach" do
      t = draft(a, b)
      before = snapshot(t)
      act_as source_only
      request_as(source_only, :patch, inventory_stock_transfer_path(t), stock_transfer: { notes: "edit" })
      expect(snapshot(t)).to eq(before)
      request_as(source_only, :patch, submit_inventory_stock_transfer_path(t))
      expect(snapshot(t)).to eq(before)
    end

    it "is refused by the services themselves (draft, submission) when the destination is out of reach" do
      before = snapshot
      result = Inventory::StockTransferDraftService.new(actor: source_only, attributes: create_params[:stock_transfer]).call
      expect(result).not_to be_ok
      expect(snapshot).to eq(before)

      t = draft(a, b)
      t_before = snapshot(t)
      expect(Inventory::StockTransferSubmission.new(stock_transfer_id: t.id, actor: source_only).call).not_to be_ok
      expect(snapshot(t)).to eq(t_before)
    end

    # Owner approval 2026-11-29: while creating, the source's figures and the
    # low-stock suggestions follow the create rule (destination in scope,
    # source any warehouse of the business).
    it "serves the source's figures and replenishment whenever a create permission reaches the destination" do
      act_as split
      request_as(split, :get, availability_inventory_stock_transfers_path(source_warehouse_id: a.id, destination_warehouse_id: b.id,
                                                                          product_ids: [ product.id ]))
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to include("source_hidden" => false)
      expect(JSON.parse(response.body)["products"].first["source_on_hand"]).not_to be_nil
      request_as(split, :get, replenishment_inventory_stock_transfers_path(source_warehouse_id: a.id, destination_warehouse_id: b.id))
      expect(response).to have_http_status(:ok)

      act_as source_only # no create permission reaches B
      request_as(source_only, :get, replenishment_inventory_stock_transfers_path(source_warehouse_id: a.id, destination_warehouse_id: b.id))
      expect(response).to redirect_to(root_path)
      request_as(source_only, :get, availability_inventory_stock_transfers_path(source_warehouse_id: a.id, destination_warehouse_id: b.id,
                                                                                product_ids: [ product.id ]))
      expect(response).to redirect_to(root_path)
    end

    it "refuses a destination of another business even to a single covering permission" do
      user = user_with(view_stock_transfers: [ a, b ], create_stock_transfers: [ a, b ])
      before = snapshot
      act_as user
      request_as(user, :post, inventory_stock_transfers_path, create_params(a, f))
      expect(snapshot).to eq(before)
    end
  end

  describe "void (manage_inventory / manage_stock_transfers, older posted transfers)" do
    let!(:posted) { direct_posted }

    it "refuses manage_inventory on A + manage_stock_transfers on B (and the reverse) — by policy, request and service" do
      [ user_with(view_stock_transfers: [ a, b ], manage_inventory: [ a ], manage_stock_transfers: [ b ]),
        user_with(view_stock_transfers: [ a, b ], manage_inventory: [ b ], manage_stock_transfers: [ a ]) ].each do |user|
        before = snapshot(posted)
        expect(StockTransferPolicy.new(user, posted).void?).to be(false)
        act_as user
        request_as(user, :patch, void_inventory_stock_transfer_path(posted), void_reason: "Split")
        expect(snapshot(posted)).to eq(before)
        expect(Inventory::DocumentVoider.new(StockTransfer.find(posted.id), user: user, reason: "Split").call).not_to be_ok
        expect(snapshot(posted)).to eq(before)
      end
    end

    it "voids when one void permission covers both ends" do
      user = user_with(view_stock_transfers: [ a, b ], manage_stock_transfers: [ a, b ])
      act_as user
      request_as(user, :patch, void_inventory_stock_transfer_path(posted), void_reason: "Posted twice")
      expect(StockTransfer.find(posted.id).voided_at).to be_present
    end

    it "keeps the one-warehouse documents' void unchanged (a goods receipt in the void scope)" do
      receipt = business.goods_receipts.build(warehouse: a, received_on: Date.current, funding_source_kind: "supplier_credit", created_by: owner)
      receipt.items.build(product: product, quantity: 1, unit_cost: 5)
      receipt.save!
      receipt.update_columns(approval_status: "pending_approval")
      expect(Inventory::GoodsReceiptApproval.new(goods_receipt_id: receipt.id, actor: owner).approve!).to be_ok
      voider = user_with(view_goods_receipts: [ a ], void_goods_receipts: [ a ])
      expect(Inventory::GoodsReceiptVoider.new(goods_receipt_id: receipt.id, actor: voider, reason: "Wrong supplier").call).to be_ok
    end
  end

  describe "resolve discrepancy (resolve_stock_transfer_discrepancies only)" do
    let!(:transfer) { discrepancy }

    def resolve_params(t) = { resolve: { t.items.first.id => { write_off: "", return_to_source: "3" } }, resolution_reason: "Courier" }

    it "refuses resolve on A combined with another permission on B (manage_inventory, receive) — by request and service" do
      [ user_with(view_stock_transfers: [ a, b ], resolve_stock_transfer_discrepancies: [ a ], manage_inventory: [ b ]),
        user_with(view_stock_transfers: [ a, b ], resolve_stock_transfer_discrepancies: [ a ], receive_stock_transfers: [ b ]) ].each do |user|
        before = snapshot(transfer)
        act_as user
        request_as(user, :patch, resolve_inventory_stock_transfer_path(transfer), resolve_params(transfer))
        expect(snapshot(transfer)).to eq(before)
        result = Inventory::StockTransferDiscrepancyResolution.new(stock_transfer_id: transfer.id, actor: user,
                                                                   entries: { transfer.items.first.id.to_s => { "return_to_source" => "3" } },
                                                                   reason: "Courier").call
        expect(result).not_to be_ok
        expect(snapshot(transfer)).to eq(before)
      end
    end

    it "resolves when the resolve permission alone covers both ends" do
      user = user_with(view_stock_transfers: [ a, b ], resolve_stock_transfer_discrepancies: [ a, b ])
      act_as user
      request_as(user, :patch, resolve_inventory_stock_transfer_path(transfer), resolve_params(transfer))
      expect(StockTransfer.find(transfer.id)).to be_received
    end
  end

  describe "the other both-ends operations (approve, reject, cancel, edit pending)" do
    it "refuses each when its own permission covers one end and a different permission the other" do
      { approve_stock_transfers: ->(t) { approve_inventory_stock_transfer_path(t) },
        reject_stock_transfers: ->(t) { reject_inventory_stock_transfer_path(t) },
        cancel_stock_transfers: ->(t) { cancel_inventory_stock_transfer_path(t) } }.each do |permission, path|
        t = pending
        user = user_with(:view_stock_transfers => [ a, b ], permission => [ a ], :manage_inventory => [ b ])
        before = snapshot(t)
        act_as user
        request_as(user, :patch, instance_exec(t, &path), rejection_reason: "x", cancellation_reason: "x")
        expect(snapshot(t)).to eq(before), permission
      end

      t = pending
      editor = user_with(view_stock_transfers: [ a, b ], edit_pending_stock_transfers: [ a ], create_stock_transfers: [ b ])
      before = snapshot(t)
      act_as editor
      request_as(editor, :patch, inventory_stock_transfer_path(t),
                 stock_transfer: { notes: "x", items_attributes: { "0" => { id: t.items.first.id, product_id: product.id, quantity: 9 } } })
      expect(snapshot(t)).to eq(before)
      expect(StockTransfer.find(t.id).items.first.quantity.to_d).to eq(4)
    end

    it "approves when approve_stock_transfers alone covers both ends" do
      t = pending
      approver = user_with(view_stock_transfers: [ a, b ], approve_stock_transfers: [ a, b ])
      act_as approver
      request_as(approver, :patch, approve_inventory_stock_transfer_path(t))
      expect(StockTransfer.find(t.id)).to be_awaiting_dispatch
    end
  end

  describe "single-end operations are unchanged" do
    it "dispatches with the SOURCE only in scope, and receives with the DESTINATION only in scope" do
      t = awaiting
      dispatcher = user_with(view_stock_transfers: [ a ], dispatch_stock_transfers: [ a ])
      act_as dispatcher
      request_as(dispatcher, :patch, dispatch_goods_inventory_stock_transfer_path(t))
      expect(StockTransfer.find(t.id)).to be_in_transit

      receiver = user_with(view_stock_transfers: [ b ], receive_stock_transfers: [ b ])
      act_as receiver
      request_as(receiver, :patch, receive_inventory_stock_transfer_path(t), receive: { t.items.first.id => "4" })
      expect(StockTransfer.find(t.id)).to be_received
    end

    it "still refuses dispatch without the source, and receipt without the destination" do
      t = awaiting
      before = snapshot(t)
      wrong_side = user_with(view_stock_transfers: [ a, b ], dispatch_stock_transfers: [ b ])
      act_as wrong_side
      request_as(wrong_side, :patch, dispatch_goods_inventory_stock_transfer_path(t))
      expect(snapshot(t)).to eq(before)

      moving = in_transit
      moving_before = snapshot(moving)
      wrong_end = user_with(view_stock_transfers: [ a, b ], receive_stock_transfers: [ a ])
      act_as wrong_end
      request_as(wrong_end, :patch, receive_inventory_stock_transfer_path(moving), receive: { moving.items.first.id => "4" })
      expect(snapshot(moving)).to eq(moving_before)
    end
  end

  it "never reaches another business's transfer, whatever the scopes" do
    foreign = pending(f, f2, owning: other, creator: other_owner, item: fproduct)
    before = StockTransfer.find(foreign.id).attributes.slice("status")
    user = user_with(view_stock_transfers: [ a, b ], approve_stock_transfers: [ a, b ])
    act_as user
    request_as(user, :patch, approve_inventory_stock_transfer_path(foreign))
    expect(response).to have_http_status(:not_found)
    expect(StockTransfer.find(foreign.id).attributes.slice("status")).to eq(before)
  end

  it "keeps the owner unrestricted within the business" do
    t = pending
    act_as owner
    request_as(owner, :patch, approve_inventory_stock_transfer_path(t))
    expect(StockTransfer.find(t.id)).to be_awaiting_dispatch
  end

  describe Inventory::WarehouseReach, ".permits_together?" do
    it "needs one permission to reach every warehouse; equals permits? for one warehouse" do
      expect(described_class.permits_together?(split, a, b, permissions: %w[create_stock_transfers manage_inventory])).to be(false)
      expect(described_class.permits?(split, a, b, permissions: %w[create_stock_transfers manage_inventory])).to be(true) # the union permits? gives
      expect(described_class.permits_together?(split, a, permissions: %w[create_stock_transfers manage_inventory])).to be(true)
      expect(described_class.permits_together?(owner, a, b, permissions: %w[create_stock_transfers])).to be(true)
      expect { described_class.permits_together?(split, a, b, permissions: []) }.to raise_error(ArgumentError)
    end
  end
end
