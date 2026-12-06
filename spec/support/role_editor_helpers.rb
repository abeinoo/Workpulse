# Browser helpers for Role Edit's two-panel layout (2026-12-06): one
# permission area is shown at a time, chosen from the sidebar.
module RoleEditorHelpers
  # Shows an area as a user would: by its sidebar link (folding the sidebar
  # open first on a narrow screen). key: a catalogue group ("payroll"), an
  # inventory display section group ("inventory_purchasing") or "details".
  def open_permission_area(key)
    link = find("[data-permission-role-form-target~='sectionLink'][data-section='#{key}']", visible: :all)
    find("[data-testid='role-nav-toggle']").click unless link.visible?
    link.click
    expect(page).to have_css("[data-role-editor-panel]#{key == 'details' ? '#role-details' : "[data-group='#{key}']"}", visible: :visible)
  end

  # Unfolds the inventory module's tools line (introduction, live summary,
  # Set scope for several…) as a user would.
  def open_inventory_tools
    tools = find("[data-testid='inventory-tools']")
    tools.find("[data-testid='inventory-tools-toggle']").click unless page.evaluate_script("document.querySelector(\"[data-testid='inventory-tools']\").open")
    expect(page).to have_css("[data-testid='inventory-tools'][open]")
  end

  # Shows every area at once, for a test that works across several (the
  # successor of opening every collapsed group). Test-only.
  def show_all_permission_panels
    page.execute_script(<<~JS)
      document.querySelectorAll("[data-role-editor-panel], [data-testid='inventory-module']").forEach((p) => { p.hidden = false })
    JS
  end
end

RSpec.configure { |config| config.include RoleEditorHelpers, type: :system }
