require "rails_helper"

# I7 — the inventory authorization regression matrix (2026-11-28).
#
# One table per kind of entry point, taken from config/routes.rb (no invented
# operation). Every entry runs the same checks, so a new screen or action is
# one row:
#   READ  (GET): the minimal permissions → 200; the same role WITHOUT the key
#         permission (the last one listed) → refused; a document in a
#         warehouse outside the holder's scope → refused and not shown; a
#         document of another business → refused; the owner → 200.
#   WRITE (state change): without the key permission → refused, unchanged;
#         on an out-of-scope document → refused, unchanged; on another
#         business's document → refused; (positive: true) the holder's
#         in-scope change happens.
# Holders' roles select warehouses A + A2 for every warehouse-scoped
# permission; B + B2 are outside, F is another business's.
# Plus cross-cutting checks: forged formats, revocation, menu = server.
# Focused specs keep the detailed behaviour; this matrix pins the boundary.
RSpec.describe "Inventory authorization matrix (I7)", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:a)  { branch_warehouse_for(shubra, name: "WH A") }
  let!(:a2) { business.warehouses.create!(name: "WH A2", kind: "central") }
  let!(:b)  { branch_warehouse_for(nasr, name: "WH B") }
  let!(:b2) { business.warehouses.create!(name: "WH B2", kind: "central") }
  let!(:other_branch) { create(:branch, business: other, name: "Far", branch_type: "sales") }
  let!(:f)  { branch_warehouse_for(other_branch, name: "WH F") }
  let!(:f2) { other.warehouses.create!(name: "WH F2", kind: "central") }
  let!(:other_owner) { create(:user, :owner, business: other) }
  let!(:product)  { business.products.create!(name: "Matrix Gel", sku: "MX-1", initial_cost_price: 10, average_cost_price: 10) }
  let!(:fproduct) { other.products.create!(name: "Far Gel", sku: "MX-F", initial_cost_price: 10, average_cost_price: 10) }

  before do
    [ [ business, product, [ a, a2, b, b2 ] ], [ other, fproduct, [ f, f2 ] ] ].each do |owning, item, warehouses|
      warehouses.each do |warehouse|
        receipt = owning.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
        receipt.items.build(product: item, quantity: 40, unit_cost: 10)
        expect(Inventory::GoodsReceiptPoster.new(receipt).call).to be_ok
      end
    end
  end

  # ── document builders: (scope) :in → A side, :out → B side, :foreign → F ──
  def sides(scope) = { in: [ business, a, a2, shubra, product, owner ], out: [ business, b, b2, nasr, product, owner ],
                       foreign: [ other, f, f2, other_branch, fproduct, other_owner ] }.fetch(scope)

  def goods_receipt(scope, state = :draft)
    owning, wh, _, _, item, creator = sides(scope)
    receipt = owning.goods_receipts.build(warehouse: wh, received_on: Date.current, funding_source_kind: "supplier_credit", created_by: creator)
    receipt.items.build(product: item, quantity: 1, unit_cost: 5)
    receipt.save!
    receipt.update_columns(approval_status: "pending_approval") if %i[pending approved].include?(state)
    if state == :approved
      expect(Inventory::GoodsReceiptApproval.new(goods_receipt_id: receipt.id, actor: creator).approve!).to be_ok
    end
    receipt.reload
  end

  def stock_issue(scope, state = :draft)
    owning, wh, _, branch, item, creator = sides(scope)
    issue = owning.stock_issues.build(warehouse: wh, branch: branch, issued_on: Date.current, created_by: creator)
    issue.items.build(product: item, quantity: 1)
    save_stock_issue_in_status!(issue, state)
  end

  # :awaiting_dispatch / :in_transit go through the real approval and
  # dispatch services (the owner acts), like the transit workflow.
  def stock_transfer(scope, state = :draft)
    owning, wh, wh2, _, item, creator = sides(scope)
    transfer = owning.stock_transfers.build(source_warehouse: wh, destination_warehouse: wh2, transferred_on: Date.current, created_by: creator)
    transfer.items.build(product: item, quantity: 1)
    return save_stock_transfer_in_status!(transfer, state, actor: creator) unless %i[awaiting_dispatch in_transit].include?(state)

    drafted = Inventory::StockTransferDraftService.new(actor: creator, attributes: {
      source_warehouse_id: wh.id, destination_warehouse_id: wh2.id, items_attributes: { "0" => { product_id: item.id, quantity: 1 } }
    }).call
    expect(drafted).to be_ok, drafted.try(:error).to_s
    id = drafted.transfer.id
    [ Inventory::StockTransferSubmission, Inventory::StockTransferApproval ].each do |service|
      result = service.new(stock_transfer_id: id, actor: creator).call
      expect(result).to be_ok, "#{service}: #{result.error}"
    end
    if state == :in_transit
      result = Inventory::StockTransferDispatch.new(stock_transfer_id: id, actor: creator).call
      expect(result).to be_ok, "dispatch: #{result.error}"
    end
    owning.stock_transfers.find(id)
  end

  def stock_adjustment(scope)
    owning, wh, _, _, item, creator = sides(scope)
    adjustment = owning.stock_adjustments.build(warehouse: wh, adjusted_on: Date.current, reason: "damaged", created_by: creator)
    adjustment.items.build(product: item, quantity_difference: -1)
    Inventory::AdjustmentPoster.new(adjustment).call.tap { expect(_1).to be_ok }.adjustment
  end

  def stock_count(scope, complete: true)
    owning, wh, _, _, item, creator = sides(scope)
    record_stock_count!(business: owning, warehouse: wh, counter: creator, lines: complete ? [ [ item, 39 ] ] : [], complete: complete)
  end

  def purchase_request(scope, state = :pending)
    owning, wh, _, _, item, creator = sides(scope)
    request = owning.purchase_requests.build(warehouse: wh, created_by: creator)
    request.items.build(product: item, quantity: 2, unit_price: 3)
    request.save!
    request.update_columns(status: state == :approved ? "approved" : "pending_approval", submitted_by_id: creator.id)
    request.reload
  end

  def warehouse(scope) = sides(scope)[1]

  def number_of(record)
    %i[receipt_number issue_number transfer_number adjustment_number count_number request_number name]
      .find { record.respond_to?(_1) }.then { record.public_send(_1) }
  end

  def state_of(record)
    record.reload.attributes.slice(*%w[status approval_status voided_at cancelled_at name])
  end

  def holder(perms) = user_with_stock_permissions(business, *perms, warehouses: [ a, a2 ])

  # Signs in and settles the session with one harmless request: a Devise test
  # sign-in only takes hold once a request completes normally, so a first
  # request answered 404 would otherwise run as the PREVIOUS user.
  def act_as(user)
    sign_out :user
    sign_in user
    get root_path
  end

  def refused? = response.redirect? || response.status.in?([ 403, 404, 422 ])

  REASONS = { reason: "Matrix", void_reason: "Matrix", rejection_reason: "Matrix", cancellation_reason: "Matrix" }.freeze

  # ── READ entry points ───────────────────────────────────────────────────────
  # [label, permissions (key permission LAST), document builder or nil, path]
  READS = [
    # Warehouses: View Warehouses only (View Inventory no longer opens them, 2026-11-29).
    [ "warehouses index",           %w[view_warehouses],                             nil,                ->(_) { inventory_warehouses_path } ],
    [ "warehouse show",             %w[view_warehouses],                             :warehouse,         ->(r) { inventory_warehouse_path(r) } ],
    [ "warehouse products tab",     %w[view_warehouses],                             :warehouse,         ->(r) { inventory_warehouse_product_availabilities_path(r) } ],
    [ "products index",             %w[view_products],                              nil,                ->(_) { inventory_products_path } ],
    [ "suppliers index",            %w[view_suppliers],                              nil,                ->(_) { inventory_suppliers_path } ],
    [ "inventory settings",         %w[view_products],                              nil,                ->(_) { inventory_settings_path } ],
    [ "warehouse supplies",         %w[view_warehouses],                              nil,                ->(_) { inventory_warehouse_supplies_path } ],
    [ "goods receipts index",       %w[view_goods_receipts],                              nil,                ->(_) { inventory_goods_receipts_path } ],
    [ "goods receipt show",         %w[view_goods_receipts],                              :goods_receipt,     ->(r) { inventory_goods_receipt_path(r) } ],
    [ "goods receipt new",          %w[view_goods_receipts create_goods_receipts],        nil,                ->(_) { new_inventory_goods_receipt_path } ],
    [ "goods receipt edit",         %w[view_goods_receipts create_goods_receipts],        :goods_receipt,     ->(r) { edit_inventory_goods_receipt_path(r) } ],
    [ "stock issues index",         %w[view_stock_issues],                           nil,                ->(_) { inventory_stock_issues_path } ],
    [ "stock issue show",           %w[view_stock_issues],                           :stock_issue,       ->(r) { inventory_stock_issue_path(r) } ],
    [ "stock issue new",            %w[view_stock_issues create_stock_issues],       nil,                ->(_) { new_inventory_stock_issue_path } ],
    [ "stock transfers index",      %w[view_stock_transfers],                        nil,                ->(_) { inventory_stock_transfers_path } ],
    [ "stock transfer show",        %w[view_stock_transfers],                        :stock_transfer,    ->(r) { inventory_stock_transfer_path(r) } ],
    [ "stock transfer new",         %w[view_stock_transfers create_stock_transfers], nil,                ->(_) { new_inventory_stock_transfer_path } ],
    [ "transfers in transit",       %w[view_stock_transfers dispatch_stock_transfers], nil,              ->(_) { inventory_transfers_in_transit_index_path } ],
    [ "transfer approvals queue",   %w[view_stock_transfers approve_stock_transfers], nil,               ->(_) { inventory_stock_transfer_approvals_path } ],
    [ "stock adjustments index",    %w[view_stock_adjustments],                              nil,                ->(_) { inventory_stock_adjustments_path } ],
    [ "stock adjustment show",      %w[view_stock_adjustments],                              :stock_adjustment,  ->(r) { inventory_stock_adjustment_path(r) } ],
    [ "stock adjustment new",       %w[view_stock_adjustments manage_inventory],             nil,                ->(_) { new_inventory_stock_adjustment_path } ],
    [ "stock counts index",         %w[view_stock_count_reports],                              nil,                ->(_) { inventory_stock_counts_path } ],
    [ "stock count show",           %w[view_stock_count_reports],                              :stock_count,       ->(r) { inventory_stock_count_path(r) } ],
    [ "stock count CSV worksheet",  %w[view_stock_count_reports],                              :stock_count,       ->(r) { export_inventory_stock_count_path(r) } ],
    [ "stock count new",            %w[view_stock_count_reports manage_stock_counts],          nil,                ->(_) { new_inventory_stock_count_path } ],
    [ "purchase requests index",    %w[view_purchase_requests],                              nil,                ->(_) { inventory_purchase_requests_path } ],
    [ "purchase request show",      %w[view_purchase_requests],                              :purchase_request,  ->(r) { inventory_purchase_request_path(r) } ],
    [ "purchase request new",       %w[view_purchase_requests create_purchase_requests],     nil,                ->(_) { new_inventory_purchase_request_path } ],
    [ "inventory overview",         %w[view_inventory_reports],                      nil,                ->(_) { inventory_root_path } ],
    [ "current stock report",       %w[view_inventory_reports],                      nil,                ->(_) { inventory_current_stock_report_path } ],
    [ "stock movement report",      %w[view_inventory_reports],                      nil,                ->(_) { inventory_movements_report_path } ],
    [ "stock movement export",      %w[view_inventory_reports export_reports],       nil,                ->(_) { inventory_movements_report_export_path(file: "csv") } ]
  ].freeze

  describe "read entry points" do
    READS.each do |label, perms, doc, path|
      it "#{label}: #{perms.join(' + ')}", :aggregate_failures do
        record  = doc && public_send(doc, :in)
        request = -> { get instance_exec(record, &path) }

        act_as holder(perms)
        request.call
        expect(response).to have_http_status(:ok), "#{label}: holder got #{response.status} #{response.location}"

        act_as holder(perms[0...-1]) if perms.size > 1
        act_as create(:user, business: business) if perms.size == 1 # no inventory permission at all
        request.call
        expect(refused?).to be(true), "#{label}: without #{perms.last} got #{response.status}"

        if doc
          out = public_send(doc, :out)
          act_as holder(perms)
          get instance_exec(out, &path)
          expect(refused?).to be(true), "#{label}: out-of-scope document got #{response.status}"
          expect(response.body).not_to include(number_of(out).to_s) if number_of(out).present?

          foreign = public_send(doc, :foreign)
          get instance_exec(foreign, &path)
          expect(refused?).to be(true), "#{label}: another business's document got #{response.status}"
        end

        act_as owner
        request.call
        expect(response).to have_http_status(:ok), "#{label}: owner got #{response.status}"
      end
    end
  end

  # ── WRITE operations (state changes) ───────────────────────────────────────
  # [label, permissions (key LAST), builder, state, http verb, path, positive?]
  WRITES = [
    [ "goods receipt submit",   %w[view_goods_receipts create_goods_receipts],         :goods_receipt,    :draft,            :post,  ->(r) { submit_inventory_goods_receipt_path(r) },  true ],
    [ "goods receipt approve",  %w[view_goods_receipts approve_goods_receipts],        :goods_receipt,    :pending,          :post,  ->(r) { approve_inventory_goods_receipt_path(r) }, true ],
    [ "goods receipt reject",   %w[view_goods_receipts approve_goods_receipts],        :goods_receipt,    :pending,          :post,  ->(r) { reject_inventory_goods_receipt_path(r) },  true ],
    [ "goods receipt confirm",  %w[view_goods_receipts confirm_goods_receipts],        :goods_receipt,    :approved,         :post,  ->(r) { confirm_inventory_goods_receipt_path(r) }, true ],
    [ "goods receipt void",     %w[view_goods_receipts void_goods_receipts],           :goods_receipt,    :approved,         :patch, ->(r) { void_inventory_goods_receipt_path(r) },    true ],
    [ "goods receipt cancel",   %w[view_goods_receipts create_goods_receipts],         :goods_receipt,    :draft,            :patch, ->(r) { cancel_inventory_goods_receipt_path(r) },  true ],
    [ "stock issue submit",     %w[view_stock_issues create_stock_issues],        :stock_issue,      :draft,            :post,  ->(r) { submit_inventory_stock_issue_path(r) },    true ],
    [ "stock issue approve",    %w[view_stock_issues approve_stock_issues],       :stock_issue,      :pending_approval, :post,  ->(r) { approve_inventory_stock_issue_path(r) },   true ],
    [ "stock issue reject",     %w[view_stock_issues approve_stock_issues],       :stock_issue,      :pending_approval, :post,  ->(r) { reject_inventory_stock_issue_path(r) },    true ],
    [ "stock issue confirm",    %w[view_stock_issues confirm_stock_issues],       :stock_issue,      :approved,         :post,  ->(r) { confirm_inventory_stock_issue_path(r) },   true ],
    [ "stock issue cancel",     %w[view_stock_issues cancel_stock_issues],        :stock_issue,      :draft,            :patch, ->(r) { cancel_inventory_stock_issue_path(r) },    true ],
    [ "stock transfer submit",  %w[view_stock_transfers create_stock_transfers],  :stock_transfer,   :draft,            :patch, ->(r) { submit_inventory_stock_transfer_path(r) }, true ],
    [ "stock transfer approve", %w[view_stock_transfers approve_stock_transfers], :stock_transfer,   :pending_approval, :patch, ->(r) { approve_inventory_stock_transfer_path(r) }, true ],
    [ "stock transfer reject",  %w[view_stock_transfers reject_stock_transfers],  :stock_transfer,   :pending_approval, :patch, ->(r) { reject_inventory_stock_transfer_path(r) },  true ],
    [ "stock transfer cancel",  %w[view_stock_transfers cancel_stock_transfers],  :stock_transfer,   :pending_approval, :patch, ->(r) { cancel_inventory_stock_transfer_path(r) },  true ],
    [ "stock transfer dispatch", %w[view_stock_transfers dispatch_stock_transfers], :stock_transfer, :awaiting_dispatch, :patch, ->(r) { dispatch_goods_inventory_stock_transfer_path(r) }, true ],
    # receive's positive path needs per-line quantities: stock_transfer_transit_flow_spec.rb
    [ "stock transfer receive", %w[view_stock_transfers receive_stock_transfers], :stock_transfer,   :in_transit,       :patch, ->(r) { receive_inventory_stock_transfer_path(r) }, false ],
    [ "stock adjustment void",  %w[view_stock_adjustments manage_inventory],              :stock_adjustment, nil,               :patch, ->(r) { void_inventory_stock_adjustment_path(r) }, true ],
    [ "stock count approve",    %w[view_stock_count_reports post_stock_counts],             :stock_count,      nil,               :patch, ->(r) { approve_inventory_stock_count_path(r) },   true ],
    [ "purchase request approve", %w[view_purchase_requests approve_purchase_requests],   :purchase_request, :pending,               :post,  ->(r) { approve_inventory_purchase_request_path(r) }, true ],
    [ "purchase request reject", %w[view_purchase_requests approve_purchase_requests],    :purchase_request, :pending,               :post,  ->(r) { reject_inventory_purchase_request_path(r) },  true ],
    [ "purchase request cancel", %w[view_purchase_requests create_purchase_requests],     :purchase_request, :approved,               :post,  ->(r) { cancel_inventory_purchase_request_path(r) },  true ],
    [ "warehouse update",       %w[view_warehouses manage_inventory],              :warehouse,        nil,               :patch, ->(r) { inventory_warehouse_path(r) },             false ]
  ].freeze

  describe "write operations" do
    WRITES.each do |label, perms, doc, state, verb, path, positive|
      it "#{label}: #{perms.join(' + ')}", :aggregate_failures do
        build = ->(scope) { state ? public_send(doc, scope, state) : public_send(doc, scope) }
        send_request = lambda do |record|
          params = REASONS.merge(warehouse: { name: "Renamed by matrix" })
          public_send(verb, instance_exec(record, &path), params: params)
        end

        record = build.call(:in)
        before = state_of(record)
        act_as holder(perms[0...-1])
        send_request.call(record)
        expect(state_of(record)).to eq(before), "#{label}: changed without #{perms.last}"

        out = build.call(:out)
        out_before = state_of(out)
        act_as holder(perms)
        send_request.call(out)
        expect(state_of(out)).to eq(out_before), "#{label}: changed an out-of-scope document"

        foreign = build.call(:foreign)
        foreign_before = state_of(foreign)
        send_request.call(foreign)
        expect(state_of(foreign)).to eq(foreign_before), "#{label}: changed another business's document"

        if positive
          send_request.call(record)
          expect(state_of(record)).not_to eq(before), "#{label}: holder's in-scope change did not happen (#{flash[:alert]})"
        end
      end
    end
  end

  # ── cross-cutting ──────────────────────────────────────────────────────────
  describe "forged formats" do
    it "never serves data to a user without the permission through .json / .csv / a Turbo frame" do
      receipt = goods_receipt(:in)
      act_as create(:user, business: business)
      [ inventory_goods_receipts_path(format: :json), inventory_goods_receipt_path(receipt, format: :json),
        inventory_stock_transfers_path(format: :csv), inventory_current_stock_report_path(format: :json),
        inventory_stock_counts_path(format: :json) ].each do |forged|
        get forged, headers: { "Turbo-Frame" => "main" }
        expect(response).not_to have_http_status(:ok), forged
        expect(response.body).not_to include(receipt.receipt_number), forged
      end
    end
  end

  describe "revocation" do
    it "takes effect on the next request — a warehouse removed from the only scope that reaches it, then a permission removed" do
      receipt = goods_receipt(:in)

      viewer = holder(%w[view_goods_receipts])
      act_as viewer
      get inventory_goods_receipt_path(receipt)
      expect(response).to have_http_status(:ok)
      select_warehouses!(viewer.permission_role, [ a2 ], permissions: %w[view_goods_receipts]) # A leaves view_inventory's scope
      get inventory_goods_receipt_path(receipt)
      expect(controller.current_user).to eq(viewer)
      expect(refused?).to be(true)

      # Reached through create_goods_receipts' own scope alone (P2): open, then
      # refused once that permission is revoked.
      creator = holder(%w[view_goods_receipts create_goods_receipts])
      select_warehouses!(creator.permission_role, [ a2 ], permissions: %w[view_goods_receipts])
      act_as creator
      get inventory_goods_receipt_path(receipt)
      expect(response).to have_http_status(:ok)
      role = creator.permission_role
      role.update!(permissions: role.permissions - %w[create_goods_receipts], permission_scopes: role.permission_scopes.except("create_goods_receipts"))
      get inventory_goods_receipt_path(receipt)
      expect(controller.current_user).to eq(creator)
      expect(refused?).to be(true)
      get new_inventory_goods_receipt_path
      expect(refused?).to be(true)
    end
  end

  describe "menu = server" do
    it "shows a workspace section only when its page opens for the user" do
      user = holder(%w[view_stock_transfers])
      act_as user
      get inventory_stock_transfers_path
      nav = Nokogiri::HTML(response.body).css(".ws__rail a.ws__rail-item, .ws__tabs a.ws__tab, .ws__more-menu a.ws__more-item").map { _1["href"] }.uniq
      expect(nav).to include(inventory_stock_transfers_path)
      nav.each do |href|
        get href
        expect(response).to have_http_status(:ok), "menu links to #{href}, which answered #{response.status}"
      end
      [ inventory_root_path, inventory_reports_path, inventory_goods_receipts_path ].each { expect(nav).not_to include(_1) }
    end
  end
end
