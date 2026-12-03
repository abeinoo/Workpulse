require "rails_helper"

# Warehouses index: every warehouse the user reaches, in name order, with a
# Branch column (the warehouse's own branch, through the association). No Type
# column, type badges or type filter tabs (2026-12-03, UI only: Warehouse#kind
# and its logic are unchanged). Nothing on the page writes.
RSpec.describe "Inventory::Warehouses — index columns and scope", type: :request do
  let(:business) { create(:business) }
  let(:owner)    { create(:user, :owner, business: business) }
  let(:shubra)   { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let(:nasr)     { create(:branch, business: business, name: "Nasr", branch_type: "sales") }

  # Like warehouse #1: predates the warehouse architecture, kind NULL.
  let!(:legacy)  { business.warehouses.create!(name: "المخزن الرئيسي") }
  let!(:central) { business.warehouses.create!(name: "Riyadh Central", kind: "central") }
  let!(:shubra_wh) { provision(shubra) }
  let!(:nasr_wh)   { provision(nasr) }

  def provision(branch) = branch_warehouse_for(branch, name: "#{branch.name} – المخزن")

  def body = CGI.unescapeHTML(response.body)
  def rows = Nokogiri::HTML(response.body).css("table tbody tr")
  def row_for(warehouse) = rows.find { |tr| tr.at_css("td a")&.text == warehouse.name }
  def cell(warehouse, label) = row_for(warehouse).css("td").find { |td| td["data-label"] == label }&.text&.strip
  def headers = Nokogiri::HTML(response.body).css("table thead th").map { _1.text.strip }
  def row_badges = rows.flat_map { |tr| tr.css(".badge").map { _1.text.strip } }
  def branch_of(warehouse) = cell(warehouse, I18n.t("inventory.warehouses.branch"))
  def listed_names = rows.map { |tr| tr.at_css("td a").text }

  def visit_index(as: owner, **params)
    sign_in as
    get inventory_warehouses_path(params)
    expect(response).to have_http_status(:ok)
  end

  describe "no Type column" do
    before { visit_index }

    it "shows Name, Branch, Description, Status, Created and actions — no Type header, cell or badge" do
      expect(headers).to eq([ I18n.t("inventory.warehouses.name"), I18n.t("inventory.warehouses.branch"),
                              I18n.t("inventory.warehouses.description"), I18n.t("inventory.warehouses.status"),
                              I18n.t("inventory.warehouses.created"), "" ])
      expect(rows.map { _1.css("td").size }.uniq).to eq([ headers.size ]) # every row aligned with the header
      expect(rows.flat_map { |tr| tr.css("td").map { _1["data-label"] } }).not_to include(I18n.t("inventory.warehouses.kind"))
      # The only badges left in the rows are statuses (no Central / Branch / Unclassified badge).
      expect(row_badges.uniq).to eq([ I18n.t("inventory.warehouses.statuses.active") ])
    end

    it "keeps each warehouse's name, branch, description, status and creation date" do
      central.update_columns(description: "Bulk stock", status: "inactive", created_at: Time.zone.local(2026, 1, 5, 12))
      visit_index
      expect(cell(central, I18n.t("inventory.warehouses.description"))).to eq("Bulk stock")
      expect(cell(central, I18n.t("inventory.warehouses.status"))).to eq(I18n.t("inventory.warehouses.statuses.inactive"))
      expect(cell(central, I18n.t("inventory.warehouses.created"))).to eq(I18n.l(Date.new(2026, 1, 5), format: :short))
      expect(branch_of(shubra_wh)).to eq("Shubra")
    end

    it "has no type filter tabs or counters" do
      expect(response.body).not_to include("filter-tabs", "data-kind-filter")
    end

    it "still offers Classify for an unclassified warehouse, and writes nothing" do
      expect(row_for(legacy).at_css("a[href='#{new_inventory_warehouse_classification_path(legacy)}']")).to be_present
      expect(legacy.reload.kind).to be_nil
    end
  end

  it "never infers the branch from the name" do
    look_alike = business.warehouses.create!(name: "Shubra – المخزن 2", kind: "central")
    unclassified_look_alike = business.warehouses.create!(name: "Nasr – المخزن (old)")

    visit_index
    expect(branch_of(look_alike)).to eq("—")
    expect(branch_of(unclassified_look_alike)).to eq("—")
  end

  describe "branch column" do
    it "shows the associated branch name for branch warehouses and — otherwise" do
      visit_index
      expect(branch_of(shubra_wh)).to eq("Shubra")
      expect(branch_of(nasr_wh)).to eq("Nasr")
      expect(branch_of(central)).to eq("—")
      expect(branch_of(legacy)).to eq("—")
    end

    it "marks an inactive branch" do
      nasr.update_column(:active, false)
      visit_index
      expect(branch_of(nasr_wh)).to eq("Nasr (Inactive)")
      expect(branch_of(shubra_wh)).to eq("Shubra")
    end

    it "follows the association, not the warehouse name" do
      shubra.update_column(:name, "Shubra Renamed")
      visit_index
      expect(branch_of(shubra_wh)).to eq("Shubra Renamed")
    end
  end

  describe "listing" do
    it "lists every warehouse in name order" do
      visit_index
      expect(listed_names).to eq([ "Nasr – المخزن", "Riyadh Central", "Shubra – المخزن", "المخزن الرئيسي" ])
    end

    [ "central", "branch", "unclassified", "bogus" ].each do |value|
      it "ignores a leftover kind=#{value} parameter and lists everything" do
        visit_index(kind: value)
        expect(listed_names.size).to eq(4)
      end
    end
  end

  describe "access scope" do
    let(:assigned) do
      user_with_stock_permissions(business, :view_warehouses).tap { |u| assign_warehouse!(u, shubra_wh) }
    end

    it "lists only the user's accessible warehouses" do
      visit_index(as: assigned)
      expect(listed_names).to eq([ "Shubra – المخزن" ])
      expect(body).not_to include("Riyadh Central", "المخزن الرئيسي", "Nasr")
    end

    it "never shows another business's warehouses or branch names" do
      other = create(:business)
      other_owner = create(:user, :owner, business: other)
      foreign_branch = create(:branch, business: other, name: "Foreign Branch", branch_type: "sales")
      branch_warehouse_for(foreign_branch, name: "#{foreign_branch.name} – المخزن")
      other.warehouses.create!(name: "Foreign Central", kind: "central")

      visit_index
      expect(body).not_to include("Foreign Branch", "Foreign Central")
      expect(listed_names.size).to eq(4)
    end

    it "shows no branch for an inconsistent cross-business link" do
      foreign_branch = create(:branch, business: create(:business), name: "Foreign Branch", branch_type: "sales")
      shubra_wh.update_columns(branch_id: foreign_branch.id) # an impossible state, forced past every validation

      visit_index
      expect(branch_of(shubra_wh)).to eq("—")
      expect(body).not_to include("Foreign Branch")
    end
  end

  describe "authorization (unchanged)" do
    it "still refuses a user without view_warehouses or manage_inventory" do
      sign_in user_with_stock_permissions(business, :view_employee_balances)
      get inventory_warehouses_path
      expect(response).to redirect_to(root_path)
    end

    it "shows Add only to those who may create, and Edit only with manage_inventory" do
      viewer = user_with_stock_permissions(business, :view_warehouses)
      visit_index(as: viewer)
      expect(body).not_to include(%(href="#{new_inventory_warehouse_path}"))
      expect(body).not_to include(edit_inventory_warehouse_path(central))

      manager = user_with_stock_permissions(business, :view_warehouses, :manage_inventory)
      visit_index(as: manager)
      expect(body).to include(%(href="#{new_inventory_warehouse_path}"), edit_inventory_warehouse_path(central)) # 2026-11-27

      visit_index(as: owner)
      expect(body).to include(%(href="#{new_inventory_warehouse_path}"), edit_inventory_warehouse_path(central))
    end
  end

  describe "empty state" do
    it "keeps the existing empty state when the user has no warehouses" do
      empty_business = create(:business)
      visit_index(as: create(:user, :owner, business: empty_business))
      expect(body).to include(I18n.t("inventory.warehouses.empty"))
      expect(rows).to be_empty
    end
  end

  it "renders in Arabic" do
    owner.update!(preferred_locale: "ar")
    nasr.update_column(:active, false)
    visit_index

    I18n.with_locale(:ar) do
      expect(headers).to include(I18n.t("inventory.warehouses.branch"))
      expect(headers).not_to include(I18n.t("inventory.warehouses.kind"))
      expect(row_badges.uniq).to eq([ I18n.t("inventory.warehouses.statuses.active") ]) # no مركزي / فرع / غير مصنف
      expect(branch_of(nasr_wh)).to eq("Nasr (غير نشط)")
    end
  end

  it "runs the same number of queries for 2 or 6 branch warehouses (no N+1)" do
    count_queries = lambda do
      queries = 0
      callback = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA CACHE]) || payload[:cached] }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get inventory_warehouses_path }
      queries
    end

    sign_in owner
    get inventory_warehouses_path # warm up
    baseline = count_queries.call

    4.times { |i| provision(create(:branch, business: business, name: "Extra #{i}", branch_type: "sales")) }
    expect(count_queries.call).to eq(baseline)
  end
end
