# Browser helpers for Role Edit's shared warehouse scope picker (P6.2): open
# it from a permission's scope chip and drive it like a user would.
module ScopePickerHelpers
  def scope_chip(perm) = find("[data-testid='scope-chip-#{perm}']")
  def scope_picker = find("[data-testid='scope-picker']")

  def open_scope_picker(perm)
    chip = scope_chip(perm)
    chip.scroll_to(chip, align: :center)
    chip.click
    expect(page).to have_css("[data-testid='scope-picker'][open]")
    scope_picker
  end

  def picker_option(warehouse) = scope_picker.find("[data-testid='scope-picker-option-#{warehouse.id}']")

  # Opens the picker for perm, chooses the scope kind (and warehouses), applies.
  def choose_warehouse_scope(perm, kind, warehouses: [])
    picker = open_scope_picker(perm)
    picker.find("[data-testid='scope-picker-kind-#{kind}']").click
    warehouses.each { |warehouse| picker_option(warehouse).find("input").check }
    picker.find("[data-testid='scope-picker-apply']").click
    expect(page).to have_no_css("[data-testid='scope-picker'][open]")
  end

  # The ids the row would submit for perm.
  def carried_scope_ids(perm)
    all("[data-testid='warehouse-scope-#{perm}'] input[data-scope-id]", visible: :all).map { _1.value.to_i }
  end

  def scope_value(perm) = find("[data-testid='warehouse-scope-#{perm}'] select", visible: :all).value

  # Role Edit's confirmation dialog (P6.5): broad permission / 10+ permissions,
  # presets and discard.
  def role_confirm_dialog = find("[data-testid='role-confirm-dialog'][open]")

  def accept_role_confirm
    role_confirm_dialog.find("[data-testid='role-confirm-accept']").click
    expect(page).to have_no_css("[data-testid='role-confirm-dialog'][open]")
  end

  def cancel_role_confirm
    role_confirm_dialog.find("[data-testid='role-confirm-cancel']").click
    expect(page).to have_no_css("[data-testid='role-confirm-dialog'][open]")
  end
end

RSpec.configure { |config| config.include ScopePickerHelpers, type: :system }
