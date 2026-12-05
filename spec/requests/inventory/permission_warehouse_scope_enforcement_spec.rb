require "rails_helper"

# Permission-level warehouse scopes at the HTTP layer (approved 2026-11-26):
# different permissions of one role may have different scopes, and each
# screen / action applies the scope of exactly its own permissions —
# dropdowns, forged ids, approvals, transfer sides and reports. Server-side
# only; nothing here relies on what a form offers.
RSpec.describe "Permission-level warehouse scope enforcement", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }

  let!(:central)   { business.warehouses.create!(name: "Central Store", kind: "central") }
  let!(:shubra)    { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)      { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:shubra_wh) { business.warehouses.create!(name: "Shubra WH", kind: "branch", branch: shubra) }
  let!(:nasr_wh)   { business.warehouses.create!(name: "Nasr WH", kind: "branch", branch: nasr) }
  let!(:foreign)   { other.warehouses.create!(name: "Foreign Store") }
  let!(:product) do
    business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10)
  end

  def role_user(permissions, scopes = {}, shift_at: shubra)
    role = inventory_role!(business, name: "Role #{SecureRandom.hex(3)}", permissions: permissions.map(&:to_s),
                                             permission_scopes: scopes.transform_keys(&:to_s))
    create(:user, business: business).tap do |u|
      u.update_column(:permission_role_id, role.id)
      create(:shift_assignment, user: u, branch: shift_at) if shift_at
    end
  end

  def stock!(warehouse, quantity = 10)
    receipt = business.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
    receipt.items.build(product: product, quantity: quantity, unit_cost: 10)
    Inventory::GoodsReceiptPoster.new(receipt).call
  end

  def option_ids(html, name)
    Nokogiri::HTML(html).css("select[name='#{name}'] option").filter_map { _1["value"].presence&.to_i }
  end

  # View Inventory selects every warehouse; Create Goods Receipts is limited to
  # the branch warehouse of today's shift (Shubra). Each permission decides
  # only its own check.
  describe "a create scope narrower than the view scope" do
    let(:clerk) { role_user(%i[view_goods_receipts create_goods_receipts], { create_goods_receipts: "branch_warehouse" }) }

    before { sign_in clerk }

    it "offers only the branch warehouse on the new-receipt form" do
      get new_inventory_goods_receipt_path
      expect(response).to have_http_status(:ok)
      expect(option_ids(response.body, "goods_receipt[warehouse_id]")).to eq([ shubra_wh.id ])
    end

    {
      "another branch's warehouse" => -> { nasr_wh.id },
      "another business's warehouse" => -> { foreign.id }
    }.each do |label, id|
      it "refuses a forged #{label} and writes nothing" do
        expect do
          post inventory_goods_receipts_path, params: { goods_receipt: {
            warehouse_id: instance_exec(&id), received_on: Date.current,
            items_attributes: { "0" => { product_id: product.id, quantity: 1, unit_cost: 10 } }
          } }
        end.not_to change(GoodsReceipt, :count)
        expect(response).to redirect_to(root_path)
      end
    end

    it "lists receipts by the view permission's own scope, never the create scope" do
      get inventory_goods_receipts_path
      expect(response).to have_http_status(:ok)
      expect(option_ids(response.body, "warehouse_id")).to contain_exactly(nasr_wh.id, shubra_wh.id, central.id)
    end
  end

  describe "approval follows the approve permission's own scope" do
    let(:pending_receipt) do
      lambda do |warehouse|
        receipt = business.goods_receipts.build(warehouse: warehouse, received_on: Date.current, created_by: owner)
        receipt.items.build(product: product, quantity: 1, unit_cost: 10)
        receipt.save!
        receipt.update_columns(status: "pending_approval") if receipt.respond_to?(:status)
        receipt
      end
    end

    it "lets the approver act only inside the approve scope, and the scope never grants approval" do
      approver = role_user(%i[view_goods_receipts approve_goods_receipts], { approve_goods_receipts: "branch_warehouse" })
      viewer   = role_user(%i[view_goods_receipts], { view_goods_receipts: "branch_warehouse" })

      in_scope  = GoodsReceiptPolicy.new(approver, business.goods_receipts.new(warehouse: shubra_wh))
      out_scope = GoodsReceiptPolicy.new(approver, business.goods_receipts.new(warehouse: nasr_wh))
      expect(Inventory::WarehouseReach.permits?(approver, shubra_wh, permissions: Inventory::WarehousePermissions::RECEIPTS[:approve])).to be(true)
      expect(Inventory::WarehouseReach.permits?(approver, nasr_wh, permissions: Inventory::WarehousePermissions::RECEIPTS[:approve])).to be(false)
      expect(in_scope.approve?).to eq(out_scope.approve?) # the permission gate itself is unchanged: WHAT

      # A branch-scoped view never turns into approval (scope does not grant).
      expect(GoodsReceiptPolicy.new(viewer, business.goods_receipts.new(warehouse: shubra_wh)).approve?).to be(false)
      expect(Inventory::WarehouseReach.permits?(viewer, shubra_wh, permissions: Inventory::WarehousePermissions::RECEIPTS[:approve]))
        .to be(false) # holds none of the approve permissions, and the role has a configured scope
    end
  end

  describe "stock transfers: each side by its own operation's scope" do
    def transfer(source, destination, status)
      t = business.stock_transfers.build(source_warehouse: source, destination_warehouse: destination, created_by: owner)
      t.items.build(product: product, quantity: 1)
      save_stock_transfer_in_status!(t, status, actor: owner)
    end

    before do
      stock!(shubra_wh)
      stock!(nasr_wh)
    end

    it "approves only when BOTH ends are in the approve scope" do
      approver = role_user(%i[view_stock_transfers approve_stock_transfers], { approve_stock_transfers: "branch_warehouse" })
      pending  = transfer(shubra_wh, nasr_wh, :pending_approval)
      sign_in approver

      patch approve_inventory_stock_transfer_path(pending)
      expect(response).to redirect_to(root_path)
      expect(pending.reload).to be_pending_approval
    end

    it "checks only the source for dispatch and only the destination for receipt" do
      keeper = role_user(%i[view_stock_transfers dispatch_stock_transfers receive_stock_transfers], { dispatch_stock_transfers: "branch_warehouse", receive_stock_transfers: "branch_warehouse" })
      outgoing = business.stock_transfers.new(source_warehouse: shubra_wh, destination_warehouse: nasr_wh, status: "awaiting_dispatch")
      incoming = business.stock_transfers.new(source_warehouse: nasr_wh, destination_warehouse: shubra_wh, status: "in_transit")
      foreign_out = business.stock_transfers.new(source_warehouse: nasr_wh, destination_warehouse: shubra_wh, status: "awaiting_dispatch")
      [ outgoing, incoming, foreign_out ].each { _1.business_id = business.id }

      allow(outgoing).to receive(:awaiting_dispatch?).and_return(true)
      allow(foreign_out).to receive(:awaiting_dispatch?).and_return(true)
      allow(incoming).to receive(:in_transit?).and_return(true)

      expect(StockTransferPolicy.new(keeper, outgoing).dispatch?).to be(true)
      expect(StockTransferPolicy.new(keeper, foreign_out).dispatch?).to be(false)
      expect(StockTransferPolicy.new(keeper, incoming).receive?).to be(true)
      expect(StockTransferPolicy.new(keeper, outgoing).receive?).to be(false) # Nasr is not in the receive scope
    end

    # 2026-11-29: creating checks the destination only (the source may be any
    # warehouse of the business), so the forged end is the destination.
    it "refuses a forged unreachable destination on a new transfer" do
      creator = role_user(%i[view_stock_transfers create_stock_transfers], { create_stock_transfers: "branch_warehouse" })
      sign_in creator

      expect do
        post inventory_stock_transfers_path, params: { stock_transfer: {
          source_warehouse_id: shubra_wh.id, destination_warehouse_id: nasr_wh.id,
          items_attributes: { "0" => { product_id: product.id, quantity: 1 } }
        } }
      end.not_to change(StockTransfer, :count)
      expect(response).to redirect_to(root_path)
    end
  end

  describe "reports follow the report permission's scope" do
    before do
      stock!(shubra_wh, 7)
      stock!(nasr_wh, 9)
    end

    it "offers only the scoped warehouse and ignores a forged warehouse filter" do
      analyst = role_user(%i[view_inventory_reports], { view_inventory_reports: "branch_warehouse" })
      sign_in analyst

      get inventory_current_stock_report_path
      expect(response).to have_http_status(:ok)
      expect(option_ids(response.body, "warehouse_id")).to eq([ shubra_wh.id ])

      get inventory_current_stock_report_path(warehouse_id: nasr_wh.id)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Nasr WH")
    end
  end

  # End to end: an owner configures Selected Warehouses on Role Edit (the real
  # request), then a holder of that role works only inside that list — per
  # permission, in forms, forged requests, transfers and reports.
  describe "Selected Warehouses, configured on Role Edit" do
    let(:role) do
      inventory_role!(business, name: "Keepers", permissions: %w[view_goods_receipts view_inventory_reports create_goods_receipts
                                                                         view_stock_transfers create_stock_transfers])
    end
    let(:holder) do
      create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
    end

    def configure!(scopes, warehouses)
      sign_in owner
      patch admin_permission_role_path(role), params: { permission_role: {
        name: role.name, permissions: role.permissions, permission_scopes: scopes,
        warehouse_scopes: warehouses.transform_values { |list| [ "" ] + list.map { _1.id.to_s } }
      } }
      expect(response).to redirect_to(admin_permission_role_path(role))
      sign_out owner
    end

    before do
      stock!(shubra_wh, 7)
      stock!(nasr_wh, 9)
      stock!(central, 5)
      configure!({ "create_goods_receipts" => "selected_warehouses", "create_stock_transfers" => "selected_warehouses",
                   "view_inventory_reports" => "selected_warehouses", "view_goods_receipts" => "selected_warehouses",
                   "view_stock_transfers" => "selected_warehouses" },
                 { "create_goods_receipts" => [ shubra_wh, nasr_wh ], "create_stock_transfers" => [ shubra_wh, central ],
                   "view_inventory_reports" => [ nasr_wh ], "view_goods_receipts" => [ shubra_wh ],
                   "view_stock_transfers" => [ shubra_wh, nasr_wh, central ] })
      sign_in holder
    end

    it "persists one list per permission and resolves each permission to its own list" do
      expect(PermissionRoleWarehouseScope.where(permission_role_id: role.id).pluck(:permission, :warehouse_id))
        .to include([ "create_goods_receipts", shubra_wh.id ], [ "create_goods_receipts", nasr_wh.id ],
                    [ "create_stock_transfers", shubra_wh.id ], [ "create_stock_transfers", central.id ],
                    [ "view_inventory_reports", nasr_wh.id ], [ "view_goods_receipts", shubra_wh.id ])
      user = User.find(holder.id)
      expect(user.inventory_warehouse_ids(:create_goods_receipts)).to eq([ shubra_wh.id, nasr_wh.id ].sort)
      expect(user.inventory_warehouse_ids(:create_stock_transfers)).to eq([ shubra_wh.id, central.id ].sort)
      expect(user.inventory_warehouse_ids(:view_inventory_reports)).to eq([ nasr_wh.id ])
      expect(user.inventory_warehouse_ids(:view_goods_receipts)).to eq([ shubra_wh.id ]) # its own list only
    end

    it "offers exactly the selected warehouses on the receipt form and refuses a forged one" do
      get new_inventory_goods_receipt_path
      expect(option_ids(response.body, "goods_receipt[warehouse_id]")).to contain_exactly(shubra_wh.id, nasr_wh.id)

      expect do
        post inventory_goods_receipts_path, params: { goods_receipt: {
          warehouse_id: central.id, received_on: Date.current,
          items_attributes: { "0" => { product_id: product.id, quantity: 1, unit_cost: 10 } }
        } }
      end.not_to change(GoodsReceipt, :count)
      expect(response).to redirect_to(root_path)
    end

    it "accepts a receipt into a selected warehouse" do
      expect do
        post inventory_goods_receipts_path, params: { goods_receipt: {
          warehouse_id: nasr_wh.id, received_on: Date.current,
          items_attributes: { "0" => { product_id: product.id, quantity: 1, unit_cost: 10 } }
        } }
      end.to change(GoodsReceipt, :count).by(1)
      expect(GoodsReceipt.last.warehouse_id).to eq(nasr_wh.id)
    end

    it "requires the transfer's destination in the create list (the source may be any warehouse, 2026-11-29)" do
      expect do
        post inventory_stock_transfers_path, params: { stock_transfer: {
          source_warehouse_id: shubra_wh.id, destination_warehouse_id: nasr_wh.id, # Nasr is not in the create list
          items_attributes: { "0" => { product_id: product.id, quantity: 1 } }
        } }
      end.not_to change(StockTransfer, :count)
      expect(response).to redirect_to(root_path)

      get new_inventory_stock_transfer_path
      expect(option_ids(response.body, "stock_transfer[destination_warehouse_id]")).to contain_exactly(shubra_wh.id, central.id)
      expect(option_ids(response.body, "stock_transfer[source_warehouse_id]")).to include(shubra_wh.id, central.id, nasr_wh.id)
    end

    # The dedicated report permission decides when it is held, even though the
    # role's view_goods_receipts (Default) would open the reports on every warehouse.
    it "limits reports to the report permission's list, whatever the filter says" do
      get inventory_current_stock_report_path
      expect(option_ids(response.body, "warehouse_id")).to eq([ nasr_wh.id ])

      get inventory_current_stock_report_path(warehouse_id: shubra_wh.id)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Shubra WH")
    end
  end

  describe "database guards on permission_role_warehouse_scopes" do
    let(:role) do
      business.permission_roles.create!(name: "Guarded", permissions: %w[view_goods_receipts],
                                        permission_scopes: { "view_goods_receipts" => "selected_warehouses" }) # no rows yet
    end

    # Each insert in its own savepoint, so a refused one leaves the example's
    # transaction usable.
    def raw_insert(business_id:, role_id:, warehouse_id:)
      ActiveRecord::Base.transaction(requires_new: true) { insert_row(business_id, role_id, warehouse_id) }
    end

    def insert_row(business_id, role_id, warehouse_id)
      ActiveRecord::Base.connection.execute(<<~SQL)
        INSERT INTO permission_role_warehouse_scopes (business_id, permission_role_id, permission, warehouse_id, created_at, updated_at)
        VALUES (#{Integer(business_id)}, #{Integer(role_id)}, 'view_goods_receipts', #{Integer(warehouse_id)}, now(), now())
      SQL
    end

    it "refuses another business's warehouse and the transit warehouse even past the application" do
      expect { raw_insert(business_id: business.id, role_id: role.id, warehouse_id: foreign.id) }
        .to raise_error(ActiveRecord::StatementInvalid, /same business/)
      transit = Inventory::TransitWarehouse.for!(business, actor: owner)
      expect { raw_insert(business_id: business.id, role_id: role.id, warehouse_id: transit.id) }
        .to raise_error(ActiveRecord::StatementInvalid, /transit/)
    end

    it "refuses a duplicate and removes the rows with their role" do
      raw_insert(business_id: business.id, role_id: role.id, warehouse_id: central.id)
      expect { raw_insert(business_id: business.id, role_id: role.id, warehouse_id: central.id) }
        .to raise_error(ActiveRecord::RecordNotUnique)

      role.delete
      expect(PermissionRoleWarehouseScope.where(permission_role_id: role.id)).to be_empty
    end
  end

  describe "owners" do
    it "are never narrowed by a role scope" do
      sign_in owner
      get new_inventory_goods_receipt_path
      expect(option_ids(response.body, "goods_receipt[warehouse_id]")).to include(central.id, shubra_wh.id, nasr_wh.id)
    end
  end
end
