require "rails_helper"

# P2 (owner decision D-1, option A, 2026-11-28): an inventory document is
# reached for an action through its view permissions OR that action's OWN
# operation permissions — each with its own warehouse scope
# (Inventory::WarehousePermissions.lookup). Reaching it authorizes nothing:
# the operation is still checked against its own permission and scope.
#
# The audit's case, per workflow: the view permission reaches B, the
# operation permission reaches A, the document is in A → the operation (and
# the document's own page) works. Every refusal below is checked against the
# authenticated user actually making the request (act_as) and the document's
# unchanged state — never a redirect alone.
RSpec.describe "Inventory document lookup — operation scopes (P2)", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:other_owner) { create(:user, :owner, business: other) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:a)  { branch_warehouse_for(shubra, name: "WH A") }
  let!(:a2) { business.warehouses.create!(name: "WH A2", kind: "central") }
  let!(:b)  { branch_warehouse_for(nasr, name: "WH B") }
  let!(:far) { create(:branch, business: other, name: "Far", branch_type: "sales") }
  let!(:f)  { branch_warehouse_for(far, name: "WH F") }
  let!(:f2) { other.warehouses.create!(name: "WH F2", kind: "central") }
  let!(:product)  { business.products.create!(name: "Gel", sku: "LK-1", initial_cost_price: 10, average_cost_price: 10) }
  let!(:fproduct) { other.products.create!(name: "Far Gel", sku: "LK-F", initial_cost_price: 10, average_cost_price: 10) }

  before do
    [ [ business, product, [ a, a2, b ], owner ], [ other, fproduct, [ f, f2 ], other_owner ] ].each do |owning, item, warehouses, _|
      warehouses.each do |warehouse|
        receipt = owning.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
        receipt.items.build(product: item, quantity: 40, unit_cost: 10)
        expect(Inventory::GoodsReceiptPoster.new(receipt).call).to be_ok
      end
    end
  end

  # ── fixtures (made by the owner of the document's business) ───────────────
  def sides(foreign) = foreign ? [ other, f, f2, far, fproduct, other_owner ] : [ business, a, a2, shubra, product, owner ]

  def goods_receipt(state, foreign: false)
    owning, wh, _, _, item, creator = sides(foreign)
    receipt = owning.goods_receipts.build(warehouse: wh, received_on: Date.current, funding_source_kind: "supplier_credit", created_by: creator)
    receipt.items.build(product: item, quantity: 1, unit_cost: 5)
    receipt.save!
    receipt.update_columns(approval_status: "pending_approval") if %i[pending approved].include?(state)
    expect(Inventory::GoodsReceiptApproval.new(goods_receipt_id: receipt.id, actor: creator).approve!).to be_ok if state == :approved
    receipt.reload
  end

  def stock_issue(state, foreign: false)
    owning, wh, _, branch, item, creator = sides(foreign)
    issue = owning.stock_issues.build(warehouse: wh, branch: branch, issued_on: Date.current, created_by: creator)
    issue.items.build(product: item, quantity: 1)
    save_stock_issue_in_status!(issue, state)
  end

  def stock_transfer(state, foreign: false)
    owning, wh, wh2, _, item, creator = sides(foreign)
    drafted = Inventory::StockTransferDraftService.new(actor: creator, attributes: {
      source_warehouse_id: wh.id, destination_warehouse_id: wh2.id, items_attributes: { "0" => { product_id: item.id, quantity: 1 } }
    }).call
    expect(drafted).to be_ok
    id = drafted.transfer.id
    steps = { pending_approval: [ Inventory::StockTransferSubmission ],
              awaiting_dispatch: [ Inventory::StockTransferSubmission, Inventory::StockTransferApproval ] }.fetch(state)
    steps.each { |service| expect(service.new(stock_transfer_id: id, actor: creator).call).to be_ok }
    owning.stock_transfers.find(id)
  end

  def stock_count(_state = :completed, foreign: false)
    owning, wh, _, _, item, creator = sides(foreign)
    record_stock_count!(business: owning, warehouse: wh, counter: creator, lines: [ [ item, 39 ] ], complete: true)
  end

  def stock_adjustment(_state = :posted, foreign: false)
    owning, wh, _, _, item, creator = sides(foreign)
    adjustment = owning.stock_adjustments.build(warehouse: wh, adjusted_on: Date.current, reason: "damaged", created_by: creator)
    adjustment.items.build(product: item, quantity_difference: -1)
    Inventory::AdjustmentPoster.new(adjustment).call.tap { expect(_1).to be_ok }.adjustment
  end

  def purchase_request(state, foreign: false)
    owning, wh, _, _, item, creator = sides(foreign)
    request = owning.purchase_requests.build(warehouse: wh, created_by: creator)
    request.items.build(product: item, quantity: 2, unit_price: 3)
    request.save!
    request.update_columns(status: state == :approved ? "approved" : "pending_approval", submitted_by_id: creator.id)
    request.reload
  end

  def state_of(record) = record.class.unscoped.find(record.id).attributes.slice(*%w[status approval_status voided_at cancelled_at])

  # The view permission reaches `view`; the operation permission(s) reach `op`.
  # An operation's own required View (e.g. void_goods_receipts → view_goods_receipts
  # in the "another operation" rows) is added with the `view` list.
  def user_with(view_permission, operation_permissions, view:, op:)
    ops   = Array(operation_permissions).map(&:to_s)
    views = ([ view_permission.to_s ] + ops.flat_map { PermissionRole::PERMISSION_DEPENDENCIES.fetch(_1, []) } - ops).uniq
    user_with_stock_permissions(business, *views, *ops).tap do |user|
      select_warehouses!(user.permission_role, view, permissions: views.select { PermissionRole.warehouse_scopable?(_1) })
      select_warehouses!(user.permission_role, op, permissions: Array(operation_permissions).map(&:to_s)) if Array(operation_permissions).any?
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

  REASONS = { reason: "Lookup", void_reason: "Lookup", rejection_reason: "Lookup", cancellation_reason: "Lookup" }.freeze

  # [label, document, state, view permission, operation permission, a different
  #  operation's permission, verb, operation path, show path]
  WORKFLOWS = [
    [ "goods receipt approve",   :goods_receipt,    :pending,           :view_goods_receipts,       :approve_goods_receipts,
      :confirm_goods_receipts,  :post,  ->(r) { approve_inventory_goods_receipt_path(r) },   ->(r) { inventory_goods_receipt_path(r) } ],
    [ "goods receipt confirm",   :goods_receipt,    :approved,          :view_goods_receipts,       :confirm_goods_receipts,
      :approve_goods_receipts,  :post,  ->(r) { confirm_inventory_goods_receipt_path(r) },   ->(r) { inventory_goods_receipt_path(r) } ],
    [ "goods receipt void",      :goods_receipt,    :approved,          :view_goods_receipts,       :void_goods_receipts,
      :confirm_goods_receipts,  :patch, ->(r) { void_inventory_goods_receipt_path(r) },      ->(r) { inventory_goods_receipt_path(r) } ],
    [ "stock issue approve",     :stock_issue,      :pending_approval,  :view_stock_issues,    :approve_stock_issues,
      :confirm_stock_issues,    :post,  ->(r) { approve_inventory_stock_issue_path(r) },     ->(r) { inventory_stock_issue_path(r) } ],
    [ "stock issue confirm",     :stock_issue,      :approved,          :view_stock_issues,    :confirm_stock_issues,
      :approve_stock_issues,    :post,  ->(r) { confirm_inventory_stock_issue_path(r) },     ->(r) { inventory_stock_issue_path(r) } ],
    [ "stock transfer approve",  :stock_transfer,   :pending_approval,  :view_stock_transfers, :approve_stock_transfers,
      :dispatch_stock_transfers, :patch, ->(r) { approve_inventory_stock_transfer_path(r) }, ->(r) { inventory_stock_transfer_path(r) } ],
    [ "stock transfer dispatch", :stock_transfer,   :awaiting_dispatch, :view_stock_transfers, :dispatch_stock_transfers,
      :approve_stock_transfers, :patch, ->(r) { dispatch_goods_inventory_stock_transfer_path(r) }, ->(r) { inventory_stock_transfer_path(r) } ],
    [ "stock count approve",     :stock_count,      :completed,         :view_stock_count_reports,       :post_stock_counts,
      :manage_stock_counts,     :patch, ->(r) { approve_inventory_stock_count_path(r) },     ->(r) { inventory_stock_count_path(r) } ],
    [ "stock adjustment void",   :stock_adjustment, :posted,            :view_stock_adjustments,       :manage_inventory,
      :void_goods_receipts,     :patch, ->(r) { void_inventory_stock_adjustment_path(r) },   ->(r) { inventory_stock_adjustment_path(r) } ],
    [ "purchase request approve", :purchase_request, :pending,          :view_purchase_requests,       :approve_purchase_requests,
      :create_purchase_requests, :post, ->(r) { approve_inventory_purchase_request_path(r) }, ->(r) { inventory_purchase_request_path(r) } ],
    [ "purchase request cancel", :purchase_request, :approved,          :view_purchase_requests,       :create_purchase_requests,
      :approve_purchase_requests, :post, ->(r) { cancel_inventory_purchase_request_path(r) }, ->(r) { inventory_purchase_request_path(r) } ]
  ].freeze

  WORKFLOWS.each do |label, document, state, view_perm, op_perm, other_op_perm, verb, op_path, show_path|
    describe label do
      let(:build) { ->(foreign: false) { public_send(document, state, foreign: foreign) } }
      def run(user, verb, path) = request_as(user, verb, path, REASONS)

      it "works when only the OPERATION scope reaches the document (view on B, #{op_perm} on A) — and its page opens" do
        record = build.call
        before = state_of(record)
        user = user_with(view_perm, op_perm, view: [ b ], op: [ a, a2 ])
        act_as user

        get instance_exec(record, &show_path)
        expect(controller.current_user).to eq(user)
        expect(response).to have_http_status(:ok)

        run(user, verb, instance_exec(record, &op_path))
        expect(state_of(record)).not_to eq(before), "#{label}: #{flash[:alert]}"
      end

      it "refuses: view on B only; #{op_perm} on B only; another operation (#{other_op_perm}) on A — nothing changes" do
        record = build.call
        before = state_of(record)
        [ user_with(view_perm, [], view: [ b ], op: []),
          user_with(view_perm, op_perm, view: [ b ], op: [ b ]),
          user_with(view_perm, other_op_perm, view: [ b ], op: [ a, a2 ]) ].each_with_index do |user, index|
          act_as user
          run(user, verb, instance_exec(record, &op_path))
          expect(state_of(record)).to eq(before), "#{label}: refusal case #{index} changed the document"
        end
      end

      it "never reaches another business's document" do
        foreign = build.call(foreign: true)
        before = state_of(foreign)
        user = user_with(view_perm, op_perm, view: [ a, a2 ], op: [ a, a2 ])
        act_as user
        get instance_exec(foreign, &show_path)
        expect(controller.current_user).to eq(user)
        expect(response).to have_http_status(:not_found)
        run(user, verb, instance_exec(foreign, &op_path))
        expect(state_of(foreign)).to eq(before)
      end

      it "stops at once when the operation permission is revoked or its scope moves away" do
        record = build.call
        before = state_of(record)
        user = user_with(view_perm, op_perm, view: [ b ], op: [ a, a2 ])
        act_as user
        select_warehouses!(user.permission_role, [ b ], permissions: [ op_perm.to_s ]) # scope moved
        run(user, verb, instance_exec(record, &op_path))
        expect(state_of(record)).to eq(before)

        role = user.permission_role
        role.update!(permissions: role.permissions - [ op_perm.to_s ], permission_scopes: role.permission_scopes.except(op_perm.to_s))
        run(user, verb, instance_exec(record, &op_path))
        expect(state_of(record)).to eq(before)
      end
    end
  end

  describe "what reaching a document for an operation does NOT do" do
    it "does not widen the lists: a document reached only through an operation scope is not listed" do
      receipt = goods_receipt(:pending)
      user = user_with(:view_goods_receipts, :approve_goods_receipts, view: [ b ], op: [ a ])
      act_as user
      get inventory_goods_receipts_path
      expect(controller.current_user).to eq(user)
      expect(response.body).not_to include(receipt.receipt_number)
    end

    it "does not let an operation scope reach another document type (approve receipts on A ≠ stock issues on A)" do
      issue = stock_issue(:pending_approval)
      user = user_with_stock_permissions(business, :view_stock_issues, :view_goods_receipts, :approve_goods_receipts).tap do |u|
        select_warehouses!(u.permission_role, [ b ], permissions: %w[view_stock_issues view_goods_receipts])
        select_warehouses!(u.permission_role, [ a ], permissions: %w[approve_goods_receipts])
      end
      act_as user
      get inventory_stock_issue_path(issue)
      expect(controller.current_user).to eq(user)
      expect(response).to have_http_status(:not_found)
    end

    it "after a successful create, opens the creator's own new receipt (the audit's 404)" do
      user = user_with(:view_goods_receipts, :create_goods_receipts, view: [ b ], op: [ a ])
      act_as user
      post inventory_goods_receipts_path, params: { goods_receipt: {
        warehouse_id: a.id, received_on: Date.current, funding_source_kind: "supplier_credit",
        items_attributes: { "0" => { product_id: product.id, quantity: 1, unit_cost: 5 } }
      } }
      expect(controller.current_user).to eq(user)
      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(business.goods_receipts.order(:id).last.receipt_number)
    end

    it "refuses forged ids: a settlement route naming another warehouse's receipt, a transfer availability excluding a foreign transfer" do
      receipt_b = goods_receipt(:approved).tap { _1.update_columns(warehouse_id: b.id) }
      user = user_with(:view_goods_receipts, :approve_goods_receipts, view: [ b ], op: [ a ])
      act_as user
      before = receipt_b.reload.remaining_settlement_amount
      post inventory_goods_receipt_settlements_path(receipt_b), params: { settlement: { source_kind: "company_cash", amount: "1" } }
      expect(controller.current_user).to eq(user)
      # Reached through view_goods_receipts (B), refused by settle? (approve reaches A only).
      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq(I18n.t("flash.not_authorized"))
      expect(receipt_b.reload.remaining_settlement_amount).to eq(before) # nothing paid

      foreign_transfer = stock_transfer(:pending_approval, foreign: true)
      creator = user_with(:view_stock_transfers, :create_stock_transfers, view: [ a, a2 ], op: [ a, a2 ])
      act_as creator
      get availability_inventory_stock_transfers_path(source_warehouse_id: a.id, destination_warehouse_id: a2.id,
                                                      product_ids: [ product.id ], stock_transfer_id: foreign_transfer.id)
      expect(controller.current_user).to eq(creator)
      expect(response).to have_http_status(:not_found)
    end

    it "keeps the owner unrestricted within their business" do
      receipt = goods_receipt(:pending)
      act_as owner
      post approve_inventory_goods_receipt_path(receipt)
      expect(receipt.reload.approval_status).to eq("approved")
    end
  end
end
