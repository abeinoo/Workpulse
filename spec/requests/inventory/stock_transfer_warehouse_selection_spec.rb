require "rails_helper"

# Stock Transfer warehouse selection (owner decision 2026-11-29):
#   * Source — every active operational warehouse of the business is offered;
#     creating / saving / submitting a draft accepts any of them;
#   * Destination — only the warehouses the Create Stock Transfers scope
#     reaches (Selected Warehouses or Branch Warehouse); one → the only choice;
#   * the server decides, whatever the form sends (controller, services,
#     policy): never a destination outside the scope, never another
#     business's warehouse or the transit warehouse;
#   * while creating, the selected source's FULL stock figures and the
#     low-stock suggestions are shown for any source of the business, inside
#     the user's scope or not (owner approval 2026-11-29) — never another
#     business's warehouse or the transit warehouse;
#   * approval, dispatch and receipt keep their own rules (both ends /
#     source / destination) — unchanged.
RSpec.describe "Stock transfer warehouse selection", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:central) { business.warehouses.create!(name: "Central Depot", kind: "central") }
  let!(:shubra_wh) { business.warehouses.create!(name: "Shubra Store", kind: "branch", branch: shubra) }
  let!(:nasr_wh)   { business.warehouses.create!(name: "Nasr Store", kind: "branch", branch: nasr) }
  let!(:closed)    { business.warehouses.create!(name: "Closed Store", kind: "central").tap { _1.update_column(:status, "inactive") } }
  let(:other)        { create(:business) }
  let!(:foreign_wh)  { other.warehouses.create!(name: "Foreign Store", kind: "central") }
  let!(:product) { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10) }

  before do
    [ central, shubra_wh, nasr_wh ].each do |w|
      InventoryMovement.create!(business: business, product: product, warehouse: w, direction: :in, reason: :opening_balance,
                                quantity: 50, unit_cost: 10, occurred_on: Date.new(2026, 1, 1))
    end
  end

  # create_stock_transfers (+ its view) with Selected Warehouses `warehouses`.
  def requester(warehouses, extra: [])
    role = inventory_role!(business, name: "Req #{SecureRandom.hex(3)}",
                                     permissions: %w[view_stock_transfers create_stock_transfers] + extra, warehouses: warehouses)
    create(:user, business: business).tap { _1.update_column(:permission_role_id, role.id) }
  end

  def doc = Nokogiri::HTML(response.body)
  def options(testid) = doc.css("[data-testid='#{testid}'] option").reject { _1["value"].blank? }
  def option_names(testid) = options(testid).map { _1.text.strip }
  def refused! = expect(response).to(redirect_to(root_path))

  def draft_params(from, to, **extra)
    { stock_transfer: { source_warehouse_id: from&.id, destination_warehouse_id: to&.id,
                        items_attributes: { "0" => { product_id: product.id, quantity: 2 } } } }.deep_merge(extra)
  end

  describe "the Source dropdown" do
    it "lists every active warehouse of the business — never an inactive, foreign or transit one" do
      Inventory::TransitWarehouse.for!(business, actor: owner)
      sign_in requester([ shubra_wh ])
      get new_inventory_stock_transfer_path
      expect(response).to have_http_status(:ok)
      expect(option_names("source-select")).to contain_exactly(a_string_including("Central Depot"), a_string_including("Shubra Store"),
                                                               a_string_including("Nasr Store"))
      expect(response.body).not_to include("Closed Store", "Foreign Store", Warehouse::TRANSIT_NAME)
    end

    it "marks no source as hiding its stock figures" do
      sign_in requester([ shubra_wh ])
      get new_inventory_stock_transfer_path
      expect(options("source-select").map { _1["data-stock-visible"] }.compact).to be_empty
      expect(doc.at_css("[data-testid='source-stock-hidden']")).to be_nil
      expect(response.body).not_to include("outside your warehouse scope")
    end
  end

  describe "the Destination dropdown" do
    it "lists only the Selected Warehouses of the create scope" do
      sign_in requester([ shubra_wh, nasr_wh ])
      get new_inventory_stock_transfer_path
      expect(option_names("destination-select")).to contain_exactly(a_string_including("Shubra Store"), a_string_including("Nasr Store"))
      expect(doc.css("[data-testid='destination-select'] option").map { _1["value"] }).to include("") # a choice to make
    end

    it "follows a Branch Warehouse scope: the warehouse of the user's shift branch" do
      role = inventory_role!(business, name: "Branch req", permissions: %w[view_stock_transfers create_stock_transfers],
                                       permission_scopes: { "view_stock_transfers" => "branch_warehouse",
                                                            "create_stock_transfers" => "branch_warehouse" })
      user = create(:user, business: business).tap { _1.update_column(:permission_role_id, role.id) }
      create(:shift_assignment, user: user, branch: nasr)
      sign_in user
      get new_inventory_stock_transfer_path
      expect(option_names("destination-select")).to contain_exactly(a_string_including("Nasr Store"))
      expect(option_names("source-select").size).to eq(3) # the source is still any warehouse
    end

    it "offers a single authorized destination as the only, preselected choice" do
      sign_in requester([ shubra_wh ])
      get new_inventory_stock_transfer_path
      all = doc.css("[data-testid='destination-select'] option")
      expect(all.map { _1["value"] }).to eq([ shubra_wh.id.to_s ])
      expect(all.first["selected"]).to eq("selected")
    end

    it "explains the blocking state when the scope reaches no warehouse" do
      sign_in requester([])
      get new_inventory_stock_transfer_path
      expect(doc.at_css("[data-testid='destination-select']")).to be_nil
      expect(doc.at_css("[data-testid='no-destination']").text).to include(I18n.t("inventory.stock_transfers.form.no_destination"))
    end
  end

  describe "creating — enforced server-side" do
    let(:user) { requester([ shubra_wh ]) }

    it "creates and submits a transfer from any source of the business into the authorized destination" do
      sign_in user
      expect { post inventory_stock_transfers_path, params: draft_params(central, shubra_wh, submit_after_save: "1") }
        .to change(StockTransfer, :count).by(1)
      transfer = StockTransfer.order(:id).last
      expect(transfer).to have_attributes(source_warehouse_id: central.id, destination_warehouse_id: shubra_wh.id)
      expect(transfer).to be_pending_approval
    end

    it "refuses an unauthorized destination, by request and by the service — nothing created" do
      sign_in user
      expect { post inventory_stock_transfers_path, params: draft_params(central, nasr_wh) }.not_to change(StockTransfer, :count)
      refused!
      result = Inventory::StockTransferDraftService.new(actor: User.find(user.id), attributes: draft_params(central, nasr_wh)[:stock_transfer]).call
      expect(result).not_to be_ok
      expect(StockTransfer.count).to eq(0)
    end

    it "refuses editing a draft to an unauthorized destination (manipulated form values)" do
      sign_in user
      post inventory_stock_transfers_path, params: draft_params(central, shubra_wh)
      transfer = StockTransfer.order(:id).last
      patch inventory_stock_transfer_path(transfer), params: draft_params(central, nasr_wh, lock_token: transfer.lock_token)
      refused!
      expect(transfer.reload.destination_warehouse_id).to eq(shubra_wh.id)
    end

    it "refuses submitting a draft whose destination has left the scope" do
      sign_in user
      post inventory_stock_transfers_path, params: draft_params(central, shubra_wh)
      transfer = StockTransfer.order(:id).last
      select_warehouses!(user.permission_role, [ nasr_wh ], permissions: %w[view_stock_transfers create_stock_transfers])
      result = Inventory::StockTransferSubmission.new(stock_transfer_id: transfer.id, actor: User.find(user.id)).call
      expect(result).not_to be_ok
      expect(transfer.reload).to be_draft
    end

    it "refuses another business's warehouse or the transit warehouse as either end" do
      transit = Inventory::TransitWarehouse.for!(business, actor: owner)
      sign_in user
      [ [ foreign_wh, shubra_wh ], [ transit, shubra_wh ], [ central, foreign_wh ] ].each do |from, to|
        expect { post inventory_stock_transfers_path, params: draft_params(from, to) }.not_to change(StockTransfer, :count)
        refused!
      end
      result = Inventory::StockTransferDraftService.new(actor: User.find(user.id), attributes: draft_params(foreign_wh, shubra_wh)[:stock_transfer]).call
      expect(result).not_to be_ok
    end

    # Approval follows the destination (owner decision 2026-11-29); the source
    # keeps control through Dispatch.
    it "lets an approver of the destination approve, but approves no transfer into another warehouse" do
      sign_in user
      post inventory_stock_transfers_path, params: draft_params(central, shubra_wh, submit_after_save: "1")
      transfer = StockTransfer.order(:id).last
      elsewhere = requester([ nasr_wh ], extra: %w[approve_stock_transfers])
      expect(Inventory::StockTransferApproval.new(stock_transfer_id: transfer.id, actor: User.find(elsewhere.id)).call).not_to be_ok
      expect(transfer.reload).to be_pending_approval

      approver = requester([ shubra_wh ], extra: %w[approve_stock_transfers])
      sign_out :user
      sign_in approver
      expect { patch approve_inventory_stock_transfer_path(transfer) }.not_to change(InventoryMovement, :count)
      expect(transfer.reload).to be_awaiting_dispatch
      expect(StockTransferPolicy.new(User.find(approver.id), transfer).dispatch?).to be(false)
    end
  end

  describe "source stock figures (full, for any source of the business, while creating)" do
    let(:user) { requester([ shubra_wh ]) } # Central Depot and Nasr Store are outside the scope

    # 7 of Central's 50 reserved by a pending transfer of another user.
    before do
      t = business.stock_transfers.build(source_warehouse: central, destination_warehouse: nasr_wh, created_by: owner)
      t.items.build(product: product, quantity: 7)
      save_stock_transfer_in_status!(t, :pending_approval, actor: owner)
    end

    def availability(from, to)
      get availability_inventory_stock_transfers_path(source_warehouse_id: from.id, destination_warehouse_id: to&.id,
                                                       product_ids: [ product.id ])
    end
    def figures = JSON.parse(response.body)

    it "are shown in full for a source OUTSIDE the scope: on hand, reserved, available, and the destination's" do
      sign_in user
      availability(central, shubra_wh)
      expect(response).to have_http_status(:ok)
      expect(figures["source_hidden"]).to be(false)
      expect(figures["products"].first).to include("source_on_hand" => "50.0", "source_reserved" => "7.0", "source_available" => "43.0",
                                                    "destination_on_hand" => "50.0", "destination_incoming" => "0.0")
    end

    it "are shown before a destination is chosen too" do
      sign_in user
      availability(central, nil)
      expect(figures["products"].first).to include("source_on_hand" => "50.0", "source_reserved" => "7.0", "source_available" => "43.0")
    end

    it "are shown in full for a source INSIDE the scope" do
      sign_in requester([ shubra_wh, nasr_wh ])
      availability(nasr_wh, shubra_wh)
      expect(figures["source_hidden"]).to be(false)
      expect(figures["products"].first).to include("source_on_hand" => "50.0", "source_reserved" => "0.0", "source_available" => "50.0")
    end

    it "are refused for another business's warehouse, the transit warehouse, or a destination outside the create scope" do
      transit = Inventory::TransitWarehouse.for!(business, actor: owner)
      sign_in user
      [ [ foreign_wh, shubra_wh ], [ transit, shubra_wh ], [ central, foreign_wh ], [ central, transit ], [ central, nasr_wh ] ].each do |from, to|
        availability(from, to)
        refused!
      end
    end

    it "stay withheld for a caller who cannot create (the approval screen's rule is unchanged)" do
      approver = create(:user, business: business).tap do |u|
        u.update_column(:permission_role_id, inventory_role!(business, name: "Appr #{SecureRandom.hex(2)}",
                                                                       permissions: %w[view_stock_transfers approve_stock_transfers],
                                                                       warehouses: [ shubra_wh ]).id)
      end
      sign_in approver
      availability(central, shubra_wh)
      expect(figures["source_hidden"]).to be(true)
      expect(figures["products"].first["source_on_hand"]).to be_nil
    end

    describe "Get Low-Stock Products" do
      before { ProductWarehouseSetting.create!(product: product, warehouse: shubra_wh, business: business, low_stock_level: 60, reorder_quantity: 12) }

      def suggestions(from, to) = get(replenishment_inventory_stock_transfers_path(source_warehouse_id: from.id, destination_warehouse_id: to.id))

      it "works for a source OUTSIDE the scope, capped by that source's available stock" do
        sign_in user
        suggestions(central, shubra_wh)
        expect(response).to have_http_status(:ok)
        row = doc.at_css("[data-replenishment-row]")
        expect(JSON.parse(row["data-product"])["id"]).to eq(product.id)
        expect(row.at_css("[data-replenishment-quantity]")["value"]).to eq("12")
        expect(row.text).to include("43") # Central's available-to-transfer
      end

      it "is refused for a destination outside the create scope, another business's or the transit warehouse" do
        transit = Inventory::TransitWarehouse.for!(business, actor: owner)
        sign_in user
        [ [ central, nasr_wh ], [ foreign_wh, shubra_wh ], [ transit, shubra_wh ], [ central, foreign_wh ] ].each do |from, to|
          suggestions(from, to)
          refused!
        end
      end

      it "is refused to a user who cannot create" do
        viewer = create(:user, business: business).tap do |u|
          u.update_column(:permission_role_id, inventory_role!(business, name: "View #{SecureRandom.hex(2)}",
                                                                         permissions: %w[view_stock_transfers], warehouses: [ shubra_wh, central ]).id)
        end
        sign_in viewer
        suggestions(central, shubra_wh)
        refused!
      end
    end

    it "grant nothing else: the creator still cannot approve, dispatch or receive the transfer" do
      sign_in user
      post inventory_stock_transfers_path, params: draft_params(central, shubra_wh, submit_after_save: "1")
      transfer = StockTransfer.order(:id).last
      expect(transfer).to be_pending_approval
      policy = StockTransferPolicy.new(User.find(user.id), transfer)
      expect([ policy.approve?, policy.reject?, policy.cancel?, policy.edit_pending?, policy.dispatch?, policy.receive? ]).to all(be(false))

      # Dispatch is the source's side, receipt the destination's — unchanged:
      # a dispatcher of the destination only cannot dispatch from Central; a
      # receiver of Central cannot receive into Shubra (unsaved records: the
      # policy reads only the ends and the status).
      keeper   = requester([ shubra_wh ], extra: %w[dispatch_stock_transfers receive_stock_transfers])
      outsider = requester([ central ], extra: %w[receive_stock_transfers])
      at = ->(status) { business.stock_transfers.new(source_warehouse: central, destination_warehouse: shubra_wh, status: status) }
      expect(StockTransferPolicy.new(User.find(keeper.id), at.call("awaiting_dispatch")).dispatch?).to be(false)
      expect(StockTransferPolicy.new(User.find(outsider.id), at.call("in_transit")).receive?).to be(false)
      expect(StockTransferPolicy.new(User.find(keeper.id), at.call("in_transit")).receive?).to be(true)
    end
  end

  describe "in Arabic" do
    it "renders the selectors and their hints right-to-left" do
      user = requester([ shubra_wh ])
      user.update!(preferred_locale: "ar")
      sign_in user
      get new_inventory_stock_transfer_path
      expect(response.body).to match(/<html[^>]*dir="rtl"/)
      expect(response.body).to include(I18n.t("inventory.stock_transfers.form.source_hint", locale: :ar),
                                       I18n.t("inventory.stock_transfers.form.destination_hint", locale: :ar))
      expect(response.body).not_to include("translation missing")
    end
  end
end
