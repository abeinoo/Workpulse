require "rails_helper"

# Browser coverage for the inventory warehouse scope on Role Edit
# (approved 2026-11-26; shared picker since P6.2, 2026-11-28): the warehouse
# list appears only for Selected warehouses, filters by warehouse or branch
# name, counts the ticked warehouses, applies to the row's own fields, and
# the chip says "Not granted" once the permission is unticked — in English
# (LTR) and Arabic (RTL). Saving is covered by the request spec.
RSpec.describe "Role Edit warehouse scope picker", type: :system do
  let(:business) { create(:business) }
  let!(:shubra)    { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)      { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:shubra_wh) { business.warehouses.create!(name: "Shubra WH", kind: "branch", branch: shubra) }
  let!(:nasr_wh)   { business.warehouses.create!(name: "Nasr WH", kind: "branch", branch: nasr) }
  let!(:role) do
    business.permission_roles.create!(name: "Storekeepers", permissions: %w[view_goods_receipts approve_goods_receipts],
                                      permission_scopes: { "view_goods_receipts" => "branch_warehouse",
                                                           "approve_goods_receipts" => "branch_warehouse" })
  end

  %w[en ar].each do |locale|
    it "toggles, searches, chips and counts (#{locale})" do
      owner = create(:user, :owner, business: business, preferred_locale: locale)
      sign_in owner
      visit edit_admin_permission_role_path(role)
      page.execute_script("document.querySelectorAll('details').forEach((d) => { d.open = true })")
      t = ->(key, **opts) { I18n.t("admin.permission_roles.warehouse_scope.#{key}", locale: locale, **opts) }

      expect(scope_chip(:approve_goods_receipts)).to have_text(t.call("chip.branch"))
      picker = open_scope_picker(:approve_goods_receipts)
      expect(picker).to have_no_css("[data-testid='scope-picker-search']", visible: :visible) # Branch warehouse: no list
      picker.find("[data-testid='scope-picker-kind-selected_warehouses']").click
      expect(picker).to have_css("[data-testid='scope-picker-search']", visible: :visible)

      picker.find("[data-testid='scope-picker-search']").fill_in(with: "nasr")
      expect(picker).to have_css("[data-testid='scope-picker-option-#{nasr_wh.id}']", visible: :visible)
      expect(picker).to have_no_css("[data-testid='scope-picker-option-#{shubra_wh.id}']", visible: :visible)
      picker.find("[data-testid='scope-picker-search']").fill_in(with: "shubra") # by branch name too
      expect(picker).to have_css("[data-testid='scope-picker-option-#{shubra_wh.id}']", visible: :visible)

      picker.find("[data-testid='scope-picker-search']").fill_in(with: "")
      picker_option(nasr_wh).find("input").check
      expect(picker.find("[data-testid='scope-picker-count']")).to have_text(t.call("picker.count", count: 1))
      picker.find("[data-testid='scope-picker-apply']").click

      expect(scope_value(:approve_goods_receipts)).to eq("selected_warehouses")
      expect(carried_scope_ids(:approve_goods_receipts)).to eq([ nasr_wh.id ])
      expect(scope_chip(:approve_goods_receipts)).to have_text(t.call("chip.selected", count: 1))

      uncheck "perm_approve_goods_receipts", allow_label_click: true
      expect(scope_chip(:approve_goods_receipts)).to have_text(t.call("chip.not_granted"))
      expect(scope_chip(:approve_goods_receipts)).to be_disabled
    end
  end
end
