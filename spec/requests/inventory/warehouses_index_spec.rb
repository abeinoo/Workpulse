require "rails_helper"

# Warehouses index: every warehouse the user reaches, in name order, with a
# Location column. No Type column, type badges or type filter tabs
# (2026-12-03, UI only: Warehouse#kind and its logic are unchanged). Nothing
# on the page writes.
#
# The Location column follows the D1 switch (Inventory::LocationAssociationReads,
# INVENTORY_LOCATION_ASSOCIATION_READS; #189): OFF — the default, and the
# examples below unless tagged location_association_reads: true — the legacy
# owner (kind "branch" + branch_id); ON — the associated Location
# (associated_branch_id), the last describe.
RSpec.describe "Inventory::Warehouses — index columns and scope", type: :request do
  around do |example|
    config = Rails.configuration.x.inventory
    previous = config.location_association_reads
    config.location_association_reads = example.metadata.fetch(:location_association_reads, false)
    begin
      example.run
    ensure
      config.location_association_reads = previous
    end
  end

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
  def location_of(warehouse) = cell(warehouse, I18n.t("inventory.warehouses.location"))
  def associate(warehouse, location)
    expect(Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: location.id, warehouse_id: warehouse.id)).to be_ok
  end
  def listed_names = rows.map { |tr| tr.at_css("td a").text }

  def visit_index(as: owner, **params)
    sign_in as
    get inventory_warehouses_path(params)
    expect(response).to have_http_status(:ok)
  end

  describe "no Type column" do
    before { visit_index }

    it "shows Name, Location, Description, Status, Created and actions — no Type header, cell or badge" do
      expect(headers).to eq([ I18n.t("inventory.warehouses.name"), I18n.t("inventory.warehouses.location"),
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
      expect(location_of(shubra_wh)).to eq("Shubra")
    end

    it "has no type filter tabs or counters" do
      expect(response.body).not_to include("filter-tabs", "data-kind-filter")
    end

    it "still offers Classify for an unclassified warehouse, and writes nothing" do
      expect(row_for(legacy).at_css("a[href='#{new_inventory_warehouse_classification_path(legacy)}']")).to be_present
      expect(legacy.reload.kind).to be_nil
    end
  end

  it "never infers the location from the name" do
    look_alike = business.warehouses.create!(name: "Shubra – المخزن 2", kind: "central")
    unclassified_look_alike = business.warehouses.create!(name: "Nasr – المخزن (old)")

    visit_index
    expect(location_of(look_alike)).to eq("—")
    expect(location_of(unclassified_look_alike)).to eq("—")
  end

  describe "location column, D1 switch off (the default): the legacy owner, exactly as before" do
    it "is off unless INVENTORY_LOCATION_ASSOCIATION_READS=1 is set" do
      expect(ENV.fetch("INVENTORY_LOCATION_ASSOCIATION_READS", nil)).to be_nil
      expect(load_switch_value(nil)).to be(false)
      expect(load_switch_value("0")).to be(false)
      expect(load_switch_value("true")).to be(false)
      expect(load_switch_value("1")).to be(true)
    end

    it "shows the owning location for an owned warehouse and — otherwise, even when associated" do
      associate(central, nasr)
      visit_index
      expect(location_of(shubra_wh)).to eq("Shubra")
      expect(location_of(nasr_wh)).to eq("Nasr")
      expect(location_of(central)).to eq("—")
      expect(location_of(legacy)).to eq("—")
    end

    it "marks an inactive branch" do
      nasr.update_column(:active, false)
      visit_index
      expect(location_of(nasr_wh)).to eq("Nasr (Inactive)")
      expect(location_of(shubra_wh)).to eq("Shubra")
    end

    it "follows the owner, not the warehouse name" do
      shubra.update_column(:name, "Shubra Renamed")
      visit_index
      expect(location_of(shubra_wh)).to eq("Shubra Renamed")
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
      expect(location_of(shubra_wh)).to eq("—")
      expect(body).not_to include("Foreign Branch")
    end
  end

  describe "authorization (unchanged)" do
    it "still refuses a user without view_warehouses or manage_inventory" do
      sign_in user_with_stock_permissions(business, :view_employee_balances)
      get inventory_warehouses_path
      expect(response).to redirect_to(root_path)
    end

    it "shows no Add button (creation is only from a Location), and Edit only with manage_inventory" do
      viewer = user_with_stock_permissions(business, :view_warehouses)
      visit_index(as: viewer)
      expect(body).not_to include("/inventory/warehouses/new")
      expect(body).not_to include(edit_inventory_warehouse_path(central))

      manager = user_with_stock_permissions(business, :view_warehouses, :manage_inventory)
      visit_index(as: manager)
      expect(body).not_to include("/inventory/warehouses/new")
      expect(body).to include(edit_inventory_warehouse_path(central), 'data-testid="warehouse-creation-hint"') # 2026-11-27

      visit_index(as: owner)
      expect(body).not_to include("/inventory/warehouses/new")
      expect(body).to include(edit_inventory_warehouse_path(central))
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
      expect(headers).to include(I18n.t("inventory.warehouses.location"), "المقر")
      expect(headers).not_to include(I18n.t("inventory.warehouses.kind"))
      expect(row_badges.uniq).to eq([ I18n.t("inventory.warehouses.statuses.active") ]) # no مركزي / فرع / غير مصنف
      expect(location_of(nasr_wh)).to eq("Nasr (غير نشط)")
    end
  end

  it "runs the same number of queries for 2 or 6 owned warehouses (no N+1, switch off)" do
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

  describe "location column, D1 switch on: the associated Location", location_association_reads: true do
    it "shows the associated location's name, and — for a warehouse without one (the owner is not shown)" do
      associate(central, nasr)
      visit_index
      expect(location_of(central)).to eq("Nasr")
      expect(location_of(legacy)).to eq("—")
      expect(location_of(shubra_wh)).to eq("—") # owned by Shubra, not associated
    end

    it "shows an owned warehouse's location once it is associated with it" do
      associate(shubra_wh, shubra)
      visit_index
      expect(location_of(shubra_wh)).to eq("Shubra")
    end

    it "marks an inactive location and follows the association, not the name" do
      associate(nasr_wh, nasr)
      associate(central, shubra)
      nasr.update_column(:active, false)
      shubra.update_column(:name, "Shubra Renamed")
      visit_index
      expect(location_of(nasr_wh)).to eq("Nasr (Inactive)")
      expect(location_of(central)).to eq("Shubra Renamed")
    end

    it "shows the associated location even where it is not the warehouse's owner" do
      # An owned warehouse can only be associated with its own owner (database
      # check warehouses_owned_associated_only_with_owner), so owner ≠ location
      # arises for a warehouse owned by nobody but associated with a location.
      associate(central, shubra)
      refused = Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: nasr.id, warehouse_id: shubra_wh.id)
      expect(refused.code).to eq(:warehouse_owned_by_other_location) # owned by Shubra
      visit_index
      expect(central.reload.branch_id).to be_nil
      expect(location_of(central)).to eq("Shubra")
      expect(location_of(shubra_wh)).to eq("—")
      expect(shubra_wh.reload.associated_branch_id).to be_nil
    end

    it "reflects an association made after the page was first shown" do
      visit_index
      expect(location_of(central)).to eq("—")

      associate(central, nasr)
      get inventory_warehouses_path
      expect(location_of(central)).to eq("Nasr")
      expect(central.reload).to have_attributes(kind: "central", branch_id: nil) # never made its owner
    end

    it "renders in Arabic" do
      owner.update!(preferred_locale: "ar")
      associate(nasr_wh, nasr)
      nasr.update_column(:active, false)
      visit_index

      I18n.with_locale(:ar) do
        expect(headers).to include("المقر")
        expect(location_of(nasr_wh)).to eq("Nasr (غير نشط)")
        expect(location_of(shubra_wh)).to eq("—") # owned, not associated
      end
    end

    it "runs the same number of queries for 2 or 6 associated warehouses (no N+1)" do
      count_queries = lambda do
        queries = 0
        callback = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA CACHE]) || payload[:cached] }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get inventory_warehouses_path }
        queries
      end
      associate(shubra_wh, shubra)
      associate(central, nasr)
      sign_in owner
      get inventory_warehouses_path # warm up
      baseline = count_queries.call

      4.times do |i|
        location = create(:branch, business: business, name: "Extra #{i}", branch_type: "sales")
        associate(business.warehouses.create!(name: "Extra store #{i}", kind: "central"), location)
      end
      expect(count_queries.call).to eq(baseline)
    end
  end

  # Evaluates the initializer with INVENTORY_LOCATION_ASSOCIATION_READS set to value
  # (nil = unset), returning the resulting configuration; restores both afterwards.
  def load_switch_value(value)
    config   = Rails.configuration.x.inventory
    previous = [ ENV.fetch("INVENTORY_LOCATION_ASSOCIATION_READS", nil), config.location_association_reads ]
    value.nil? ? ENV.delete("INVENTORY_LOCATION_ASSOCIATION_READS") : ENV["INVENTORY_LOCATION_ASSOCIATION_READS"] = value
    load Rails.root.join("config/initializers/inventory_location_association_reads.rb").to_s
    config.location_association_reads
  ensure
    previous[0].nil? ? ENV.delete("INVENTORY_LOCATION_ASSOCIATION_READS") : ENV["INVENTORY_LOCATION_ASSOCIATION_READS"] = previous[0]
    config.location_association_reads = previous[1]
  end
end
