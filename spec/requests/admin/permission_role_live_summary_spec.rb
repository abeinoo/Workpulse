require "rails_helper"

# P6.3 (2026-11-29): Role Edit's live inventory summary (initial values here;
# live behaviour in spec/system/inventory/permission_role_live_summary_spec.rb)
# and the Stock Transfers endpoint tags with their explanation. UI only.
RSpec.describe "Role Edit — live summary and transfer endpoint tags (P6.3)", type: :request do
  include PermissionRolesHelper

  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Store") }
  let!(:annex)   { business.warehouses.create!(name: "Annex Store") }
  let!(:role) do
    inventory_role!(business, name: "Storekeepers",
                              permissions: %w[view_goods_receipts view_suppliers create_goods_receipts approve_goods_receipts
                                              void_goods_receipts view_stock_issues approve_stock_issues],
                              permission_scopes: { "approve_goods_receipts" => "branch_warehouse" }, warehouses: [ main ])
  end

  def doc = Nokogiri::HTML(response.body)
  def t(...) = I18n.t(...)
  def summary = doc.at_css("[data-testid='inventory-live-summary']")
  def count(testid) = summary.at_css("[data-testid='#{testid}']")["data-count"].to_i
  def label(key, **opts) = I18n.t("admin.permission_roles.inventory_sections.summary.#{key}", **opts)
  def tag_text(endpoint, locale = :en) = I18n.t("admin.permission_roles.inventory_sections.endpoints.#{endpoint}", locale: locale)

  before do
    role.update_column(:permission_scopes, role.permission_scopes.except("create_goods_receipts")) # no scope
    select_warehouses!(role, [ main, annex ], permissions: %w[void_goods_receipts])                 # all grantable
    select_warehouses!(role, [], permissions: %w[approve_stock_issues])                              # none selected
    sign_in owner
    get edit_admin_permission_role_path(role)
  end

  describe "the live summary's initial values" do
    it "counts enabled, warehouse-scoped, business-wide and each scope kind — every permission on its own scope" do
      expect(count("summary-enabled")).to eq(7)
      expect(summary.at_css("[data-testid='summary-enabled']").text.squish).to eq(label(:enabled, count: 7, total: 40))
      expect(count("summary-scoped")).to eq(6)
      expect(count("summary-business-wide")).to eq(1)          # view_suppliers
      expect(count("summary-branch")).to eq(1)                 # approve_goods_receipts
      expect(count("summary-selected")).to eq(3)               # view_goods_receipts, void_goods_receipts, view_stock_issues
      expect(count("summary-all")).to eq(1)                    # void_goods_receipts lists both warehouses
      expect(summary["class"]).to include("permission-live-summary--warn")
    end

    it "flags the permissions missing a scope or with no warehouse selected, each linking to its section" do
      expect(count("summary-warnings")).to eq(2)
      expect(summary.at_css("[data-testid='summary-warnings']")["hidden"]).to be_nil
      expect(summary.at_css("[data-testid='summary-no-warnings']")["hidden"]).not_to be_nil
      links = summary.css("[data-testid='summary-needs-scope'] a")
      expect(links.map { [ _1["data-perm"], _1["data-section"] ] })
        .to contain_exactly(%w[create_goods_receipts inventory_goods_receiving], %w[approve_stock_issues inventory_stock_issues])
      expect(links.map { _1["data-action"] }.uniq).to eq([ "click->permission-role-form#jumpToSection" ]) # the existing navigation
    end

    it "summarises the sections in use, linking into the existing section navigation" do
      sections = summary.css("[data-testid^='summary-section-']")
      expect(sections.map { [ _1["data-testid"], _1.text.squish ] }).to eq([
        [ "summary-section-access_catalogue", "#{t('admin.permission_roles.inventory_sections.titles.access_catalogue')} 1" ],
        [ "summary-section-goods_receiving", "#{t('admin.permission_roles.inventory_sections.titles.goods_receiving')} 4" ],
        [ "summary-section-stock_issues", "#{t('admin.permission_roles.inventory_sections.titles.stock_issues')} 2" ]
      ])
      expect(doc.css("[data-testid='inventory-section-nav'] a").size).to eq(7) # P6.1 navigation unchanged
    end

    it "never merges scopes: two permissions each selecting a different warehouse are not 'all grantable'" do
      select_warehouses!(role, [ main ], permissions: %w[view_goods_receipts])
      select_warehouses!(role, [ annex ], permissions: %w[view_stock_issues])
      options = OrganizationAccess::RoleWarehouseScopes.options_for(actor: owner)
      selections = OrganizationAccess::RoleWarehouseScopes.selections_for(role: role.reload)
      result = inventory_form_summary(role, selections: selections, options: options)
      expect(result.slice(:selected, :all)).to eq(selected: 3, all: 1) # only void_goods_receipts covers both itself
    end
  end

  describe "Stock Transfer endpoint tags" do
    let(:both) do
      %w[create_stock_transfers edit_pending_stock_transfers approve_stock_transfers reject_stock_transfers
         cancel_stock_transfers resolve_stock_transfer_discrepancies]
    end

    it "tags the Both steps, dispatch Source and receive Destination — and nothing else" do
      both.each { expect(doc.at_css("[data-testid='transfer-endpoint-#{_1}']").text.squish).to eq(tag_text(:both)), _1 }
      expect(doc.at_css("[data-testid='transfer-endpoint-dispatch_stock_transfers']").text.squish).to eq(tag_text(:source))
      expect(doc.at_css("[data-testid='transfer-endpoint-receive_stock_transfers']").text.squish).to eq(tag_text(:destination))
      expect(doc.at_css("[data-testid='transfer-endpoint-view_stock_transfers']")).to be_nil
      expect(doc.at_css("[data-testid='transfer-endpoint-manage_stock_transfers']")).to be_nil
      expect(doc.at_css("[data-testid='permission-badge-manage_stock_transfers-legacy']").text.squish).to eq("Older")
      expect(doc.css("[data-testid^='transfer-endpoint-']").size).to eq(8)
      expect(PermissionRolesHelper::INVENTORY_TRANSFER_ENDPOINTS)
        .to eq(both.index_with(:both).merge("dispatch_stock_transfers" => :source, "receive_stock_transfers" => :destination))
    end

    it "matches the workflow: dispatch checks the source only, receipt the destination only" do
      expect(File.read(Rails.root.join("app/services/inventory/stock_transfer_dispatch.rb"))).to include("operation: :dispatch, reach: :source")
      expect(File.read(Rails.root.join("app/services/inventory/stock_transfer_receiving.rb"))).to include("operation: :receive, reach: :destination")
      expect(Inventory::WarehouseReach).to respond_to(:permits_together?)
    end

    it "explains the rules at the top of Stock Transfers with the very tags the rows carry" do
      rules = doc.at_css("details#inventory_stock_transfers [data-testid='inventory-section-note-stock_transfers']")
      expect(rules.next_element["class"]).to include("permission-group__perms")
      %i[both source destination].each do |endpoint|
        rule = rules.at_css("[data-testid='transfer-rule-#{endpoint}']")
        expect(rule.at_css("[data-endpoint='#{endpoint}']").text.squish).to eq(tag_text(endpoint))
        expect(rule.text).to include(t("admin.permission_roles.inventory_sections.transfer_rules.#{endpoint}"))
      end
      expect(rules.text).not_to include("Steps marked Both") # the P6.1 wording referred to tags that did not exist
      expect(rules.text).to include("never combine")
    end

    it "renders the tags, the explanation and the summary in Arabic, right to left" do
      owner.update!(preferred_locale: "ar")
      get edit_admin_permission_role_path(role)
      expect(doc.at_css("html")["dir"]).to eq("rtl")
      expect(doc.at_css("[data-testid='transfer-endpoint-dispatch_stock_transfers']").text.squish).to eq(tag_text(:source, :ar))
      expect(doc.at_css("[data-testid='transfer-rule-both']").text)
        .to include(tag_text(:both, :ar), I18n.t("admin.permission_roles.inventory_sections.transfer_rules.both", locale: :ar))
      expect(summary.text).to include(I18n.t("admin.permission_roles.inventory_sections.summary.title", locale: :ar))
      expect(summary.at_css("[data-testid='summary-enabled']").text.squish)
        .to eq(I18n.t("admin.permission_roles.inventory_sections.summary.enabled", count: 7, total: 40, locale: :ar))
    end
  end

  it "has every summary, tag and explanation text in English and Arabic" do
    keys = %w[transfer_rules.intro transfer_rules.both transfer_rules.source transfer_rules.destination endpoints.both
              endpoints.source endpoints.destination] +
           %w[title hint enabled scoped business_wide branch selected all warnings no_warnings needs_scope by_section].map { "summary.#{_1}" }
    keys.each { |key| %i[en ar].each { expect(I18n.exists?("admin.permission_roles.inventory_sections.#{key}", _1)).to be(true), "#{_1} #{key}" } }
    expect(inventory_summary_labels[:enabled]).to include("__COUNT__", "__TOTAL__")
  end
end
