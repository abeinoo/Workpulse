require "rails_helper"

# New Stock Count: the warehouse comes only from the user's manage-count
# warehouse reach (User#inventory_warehouse_ids via accessible_warehouses) —
# one → preselected and shown without a selector; several → a selector of
# exactly those; none → a blocking message. Create re-checks the submitted id
# server-side whatever the form offered.
RSpec.describe "New Stock Count warehouse selection", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }

  let!(:central)   { business.warehouses.create!(name: "Central Store", kind: "central") }
  let!(:shubra)    { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)      { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:shubra_wh) { business.warehouses.create!(name: "Shubra WH", kind: "branch", branch: shubra) }
  let!(:nasr_wh)   { business.warehouses.create!(name: "Nasr WH", kind: "branch", branch: nasr) }
  let!(:foreign)   { other.warehouses.create!(name: "Foreign Store") }
  let!(:product) do
    business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10)
  end

  def field = "stock_count[warehouse_id]"

  def counter(scope:, warehouses: nil, shift_at: shubra, permission: "manage_stock_counts")
    role = inventory_role!(business, permissions: [ "view_stock_count_reports", permission ],
                                     permission_scopes: { permission => scope })
    select_warehouses!(role, warehouses, permissions: [ permission ]) if scope == "selected_warehouses"
    create(:user, business: business).tap do |u|
      u.update_column(:permission_role_id, role.id)
      create(:shift_assignment, user: u, branch: shift_at) if shift_at
    end
  end

  def page = Nokogiri::HTML(response.body)
  def option_ids = page.css("select[name='#{field}'] option").filter_map { _1["value"].presence&.to_i }
  def hidden_id  = page.at_css("input[type=hidden][name='#{field}']")&.[]("value")&.to_i
  def start(warehouse_id) = post(inventory_stock_counts_path, params: { stock_count: { warehouse_id: warehouse_id, counted_on: Date.current } })

  describe "a user who reaches exactly one warehouse (their branch's)" do
    let(:user) { counter(scope: "branch_warehouse") }

    before { sign_in user }

    it "preselects that warehouse and hides the selector" do
      get new_inventory_stock_count_path
      expect(response).to have_http_status(:ok)
      expect(page.css("select[name='#{field}']")).to be_empty
      expect(hidden_id).to eq(shubra_wh.id)
      expect(page.at_css("[data-testid='stock-count-warehouse-name']").text).to eq("Shubra WH")
      expect(response.body).not_to include("Nasr WH", "Central Store", "Foreign Store")
    end

    it "starts the count in that warehouse from the preselected form" do
      expect { start(shubra_wh.id) }.to change(StockCount, :count).by(1)
      count = StockCount.last
      expect(count.warehouse).to eq(shubra_wh)
      expect(response).to redirect_to(edit_inventory_stock_count_path(count))
    end

    {
      "another branch's warehouse" => -> { nasr_wh.id },
      "the central warehouse"      => -> { central.id },
      "another business's warehouse" => -> { foreign.id },
      "no warehouse at all"        => -> { nil }
    }.each do |label, id|
      it "refuses a forged #{label} and writes nothing" do
        expect { start(instance_exec(&id)) }.not_to change(StockCount, :count)
        expect(response).to redirect_to(root_path)
      end
    end
  end

  describe "a user who reaches several warehouses" do
    let(:user) { counter(scope: "selected_warehouses", warehouses: [ shubra_wh, nasr_wh ]) }

    before { sign_in user }

    it "shows a selector of exactly the authorized warehouses, none preselected" do
      get new_inventory_stock_count_path
      expect(response).to have_http_status(:ok)
      expect(option_ids).to contain_exactly(shubra_wh.id, nasr_wh.id)
      expect(page.at_css("select[name='#{field}'] option[selected]")).to be_nil
      expect(hidden_id).to be_nil
      expect(response.body).not_to include("Central Store", "Foreign Store")
    end

    it "starts a count in a chosen authorized warehouse" do
      expect { start(nasr_wh.id) }.to change(StockCount, :count).by(1)
      expect(StockCount.last.warehouse).to eq(nasr_wh)
    end

    it "refuses an unlisted warehouse submitted manually" do
      expect { start(central.id) }.not_to change(StockCount, :count)
      expect(response).to redirect_to(root_path)
    end
  end

  describe "a user who reaches no warehouse" do
    let(:user) { counter(scope: "selected_warehouses", warehouses: []) }

    before { sign_in user }

    it "explains why and offers no way to start a count" do
      get new_inventory_stock_count_path
      expect(response).to have_http_status(:ok)
      expect(page.at_css("[data-testid='stock-count-no-warehouses']").text)
        .to include(I18n.t("inventory.stock_counts.no_eligible_warehouses"))
      expect(page.css("select[name='#{field}'], input[name='#{field}'], input[type=submit]")).to be_empty
    end

    it "cannot create a count by posting a warehouse anyway" do
      [ shubra_wh.id, central.id, nil ].each do |id|
        expect { start(id) }.not_to change(StockCount, :count)
        expect(response).to redirect_to(root_path)
      end
    end

    it "shows the message in Arabic too" do
      user.update_column(:preferred_locale, "ar")
      get new_inventory_stock_count_path
      expect(response.body).to include(I18n.t("inventory.stock_counts.no_eligible_warehouses", locale: :ar))
    end
  end

  describe "inactive warehouses" do
    it "never offers or accepts an inactive warehouse, even one the scope selects" do
      nasr_wh.update_column(:status, "inactive")
      sign_in counter(scope: "selected_warehouses", warehouses: [ shubra_wh, nasr_wh ])
      get new_inventory_stock_count_path
      expect(hidden_id).to eq(shubra_wh.id) # the one active warehouse left, preselected
      expect(response.body).not_to include("Nasr WH")

      expect { start(nasr_wh.id) }.not_to change(StockCount, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(hidden_id).to eq(shubra_wh.id)
    end

    it "shows the empty state to an owner whose business has no active warehouse" do
      business.warehouses.update_all(status: "inactive")
      sign_in create(:user, :owner, business: business)
      get new_inventory_stock_count_path
      expect(page.at_css("[data-testid='stock-count-no-warehouses']")).to be_present
      expect(page.css("input[type=submit]")).to be_empty
    end
  end

  describe "broader access is unchanged" do
    it "lets the owner choose any operational warehouse of the business (never another's)" do
      owner = create(:user, :owner, business: business)
      sign_in owner
      get new_inventory_stock_count_path
      expect(option_ids).to contain_exactly(central.id, shubra_wh.id, nasr_wh.id)
      expect(response.body).not_to include("Foreign Store")
      expect { start(central.id) }.to change(StockCount, :count).by(1)
    end

    it "gives manage_inventory over every warehouse a selector of all of them, branch or not" do
      sign_in counter(scope: "selected_warehouses", warehouses: [ central, shubra_wh, nasr_wh ],
                      permission: "manage_inventory", shift_at: nil)
      get new_inventory_stock_count_path
      expect(option_ids).to contain_exactly(central.id, shubra_wh.id, nasr_wh.id)
      expect { start(central.id) }.to change(StockCount, :count).by(1)
    end

    it "uses the effective permission scope, not the shift branch alone" do
      # Shift at Shubra, but the role's count scope selects only Nasr.
      sign_in counter(scope: "selected_warehouses", warehouses: [ nasr_wh ], shift_at: shubra)
      get new_inventory_stock_count_path
      expect(hidden_id).to eq(nasr_wh.id)
      expect { start(shubra_wh.id) }.not_to change(StockCount, :count)
    end
  end

  it "re-renders a refused create with the single warehouse still preselected" do
    sign_in counter(scope: "branch_warehouse")
    allow(Inventory::StockCountCreator).to receive(:new).and_wrap_original do |original, **kwargs|
      original.call(**kwargs).tap do |creator|
        allow(creator).to receive(:call).and_return(
          Inventory::StockCountService::Result.new(ok: false, count: business.stock_counts.build, error: "nope")
        )
      end
    end
    start(shubra_wh.id)
    expect(response).to have_http_status(:unprocessable_content)
    expect(hidden_id).to eq(shubra_wh.id)
  end
end
