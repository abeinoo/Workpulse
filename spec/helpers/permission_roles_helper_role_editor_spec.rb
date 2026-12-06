require "rails_helper"

# Role Edit's two-panel layout (2026-12-06): the sidebar areas are display
# only. Every permission of the catalogue must be reachable from exactly one
# sidebar entry — none dropped, none duplicated — whatever groups are added.
RSpec.describe PermissionRolesHelper, type: :helper do
  let(:items) { helper.role_editor_areas.flat_map(&:last) }

  it "lists every catalogue permission under exactly one sidebar entry" do
    listed = items.flat_map(&:permissions)
    expect(listed).to match_array(PermissionRole::PERMISSION_GROUPS.values.flatten.uniq)
    expect(listed.size).to eq(listed.uniq.size)
  end

  it "shows the inventory groups as the seven display sections, never as catalogue groups" do
    inventory = helper.role_editor_areas.to_h.fetch(:inventory)
    expect(inventory.map(&:section)).to eq(PermissionRolesHelper::INVENTORY_DISPLAY_SECTIONS.keys)
    expect(items.map(&:group).compact).not_to include(*PermissionRolesHelper::INVENTORY_GROUPS)
  end

  it "puts a catalogue group missing from ROLE_EDITOR_AREAS under Other instead of dropping it" do
    stub_const("PermissionRolesHelper::ROLE_EDITOR_AREAS",
               PermissionRolesHelper::ROLE_EDITOR_AREAS.merge(system: %i[reports settings]))
    other = helper.role_editor_areas.to_h.fetch(:other)
    expect(other.map(&:group)).to eq(%i[administration])
  end

  it "gives every area and entry a translated label, description and icon in English and Arabic" do
    %i[en ar].each do |locale|
      I18n.with_locale(locale) do
        helper.role_editor_areas.each do |area, entries|
          expect(I18n.exists?("admin.permission_roles.editor.areas.#{area}")).to be(true), "#{locale} #{area}"
          entries.each do |entry|
            expect(I18n.exists?("admin.permission_roles.editor.descriptions.#{entry.key}")).to be(true), "#{locale} #{entry.key}"
            expect(helper.role_editor_icon(entry.key)).to include("<svg")
          end
        end
      end
    end
  end

  describe "#role_editor_initial_panel" do
    let(:business) { create(:business) }

    it "opens Role details for a new role" do
      role = business.permission_roles.new(permissions: %w[view_payroll])
      expect(helper.role_editor_initial_panel(role, {})).to eq("details")
    end

    it "opens the first area (sidebar order) the role uses, else the first area" do
      role = business.permission_roles.create!(name: "Payroll", permissions: %w[view_payroll view_employees])
      expect(helper.role_editor_initial_panel(role, {})).to eq("employees")
      role.permissions = []
      expect(helper.role_editor_initial_panel(role, {})).to eq(items.first.key)
    end

    it "opens the area holding a refused permission first" do
      role = business.permission_roles.create!(name: "Payroll", permissions: %w[view_employees])
      expect(helper.role_editor_initial_panel(role, { "confirm_goods_receipts" => [ "x" ] })).to eq("inventory_goods_receiving")
    end
  end
end
