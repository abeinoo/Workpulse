require "rails_helper"

# P6.2 (2026-11-28): compact inventory permission rows and the ONE shared
# warehouse scope picker, in a browser. The picker edits a pending copy and
# writes the row's own fields (the scope <select> and hidden warehouse ids)
# only on Apply; the server stays authoritative.
RSpec.describe "Role Edit — compact rows and shared scope picker (browser)", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:north)   { create(:branch, business: business, name: "North", branch_type: "sales") }
  let!(:alpha)   { business.warehouses.create!(name: "Alpha Depot", kind: "central") }
  let!(:beta)    { business.warehouses.create!(name: "Beta Store", kind: "branch", branch: north) }
  let!(:gamma)   { business.warehouses.create!(name: "Gamma Store", kind: "central") }
  let!(:closed)  { business.warehouses.create!(name: "Closed Depot", kind: "central") }
  let!(:role) do
    inventory_role!(business, name: "Clerks", permissions: %w[view_goods_receipts create_goods_receipts approve_goods_receipts],
                              permission_scopes: { "approve_goods_receipts" => "branch_warehouse" }, warehouses: [ alpha ])
  end

  before { closed.update!(status: "inactive") }

  def t(key, **opts) = I18n.t("admin.permission_roles.warehouse_scope.#{key}", **opts)
  def unsaved_visible? = page.has_css?("[data-testid='unsaved-changes']", visible: :visible, wait: 0.3)

  def visit_role
    sign_in owner
    visit edit_admin_permission_role_path(role)
    page.execute_script("document.querySelectorAll('details.permission-group').forEach((d) => { d.open = true })")
  end

  describe "compact rows" do
    before { visit_role }

    it "collapses descriptions by default and expands them on demand; Requires stays visible" do
      details = find("[data-testid='permission-details-create_goods_receipts']")
      expect(page).to have_no_css("[data-testid='permission-description-create_goods_receipts']", visible: :visible)
      expect(find("[data-testid='permission-card-create_goods_receipts']")).to have_text(I18n.t("admin.permission_roles.form.requires"))
      details.find("summary").click
      expect(page).to have_css("[data-testid='permission-description-create_goods_receipts']", visible: :visible,
                               text: I18n.t("admin.permission_roles.permission_descriptions.create_goods_receipts")[0, 40])
    end

    it "summarises each scope on its chip from the live form, and business-wide permissions have no picker" do
      expect(scope_chip(:create_goods_receipts)).to have_text(t("chip.selected", count: 1))
      expect(scope_chip(:approve_goods_receipts)).to have_text(t("chip.branch"))
      expect(scope_chip(:confirm_goods_receipts)).to have_text(t("chip.not_granted"))
      expect(scope_chip(:confirm_goods_receipts)).to be_disabled

      check "perm_confirm_goods_receipts", allow_label_click: true
      expect(scope_chip(:confirm_goods_receipts)).to have_text(t("chip.missing"))
      expect(scope_chip(:confirm_goods_receipts)).not_to be_disabled

      business_wide = find("[data-testid='scope-business-wide-manage_suppliers']")
      expect(business_wide).to have_text(t("business_wide"))
      expect(business_wide.tag_name).to eq("span")
      business_wide.click
      expect(page).to have_no_css("[data-testid='scope-picker'][open]")
    end
  end

  describe "the picker" do
    before { visit_role }

    it "opens for the chosen permission with its own state, and Apply writes explicit ids to that row only" do
      picker = open_scope_picker(:create_goods_receipts)
      expect(picker.find("[data-testid='scope-picker-permission']"))
        .to have_text(I18n.t("admin.permission_roles.permissions.create_goods_receipts"))
      expect(picker.find("[data-testid='scope-picker-kind-selected_warehouses']")).to be_checked
      expect(picker_option(alpha).find("input")).to be_checked
      expect(picker_option(beta).find("input")).not_to be_checked
      expect(unsaved_visible?).to be(false)

      picker_option(beta).find("input").check
      expect(unsaved_visible?).to be(false) # pending, not a form edit yet
      expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id ])
      picker.find("[data-testid='scope-picker-apply']").click

      expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id, beta.id ])
      expect(scope_chip(:create_goods_receipts)).to have_text(t("chip.selected", count: 2))
      expect(carried_scope_ids(:view_goods_receipts)).to eq([ alpha.id ])
      expect(unsaved_visible?).to be(true)
    end

    it "filters by search; Select all listed ticks only the listed active warehouses, as explicit ids, with the notice" do
      picker = open_scope_picker(:create_goods_receipts)
      expect(picker).to have_css("[data-testid='scope-picker-explicit-note']", visible: :visible, text: t("picker.explicit_list"))
      picker.find("[data-testid='scope-picker-search']").fill_in(with: "store")
      expect(picker).to have_css("[data-testid='scope-picker-option-#{beta.id}']", visible: :visible)
      expect(picker).to have_no_css("[data-testid='scope-picker-option-#{alpha.id}']", visible: :visible)

      picker.find("[data-testid='scope-picker-select-listed']").click
      picker.find("[data-testid='scope-picker-apply']").click
      expect(carried_scope_ids(:create_goods_receipts)).to contain_exactly(alpha.id, beta.id, gamma.id) # alpha was already ticked

      picker = open_scope_picker(:create_goods_receipts)
      picker.find("[data-testid='scope-picker-select-listed']").click # no search: every listed ACTIVE warehouse
      expect(picker_option(closed).find("input")).not_to be_checked
      picker.find("[data-testid='scope-picker-apply']").click
      expect(carried_scope_ids(:create_goods_receipts)).to contain_exactly(alpha.id, beta.id, gamma.id)
      expect(scope_chip(:create_goods_receipts)).to have_text(t("chip.all", count: 3))
      expect(scope_value(:create_goods_receipts)).to eq("selected_warehouses") # no all-warehouses value exists
    end

    it "clears the selection, which leaves the scope needing a warehouse" do
      picker = open_scope_picker(:create_goods_receipts)
      picker.find("[data-testid='scope-picker-clear']").click
      expect(picker.find("[data-testid='scope-picker-count']")).to have_text(t("picker.count", count: 0))
      picker.find("[data-testid='scope-picker-apply']").click
      expect(carried_scope_ids(:create_goods_receipts)).to eq([])
      expect(scope_chip(:create_goods_receipts)).to have_text(t("chip.empty"))
      expect(page).to have_css("[data-testid='section-nav-warning-goods_receiving']", visible: :visible) # P6.1 warning
    end

    it "discards pending changes on Cancel and on Escape, and returns focus to the chip" do
      picker = open_scope_picker(:create_goods_receipts)
      picker_option(beta).find("input").check
      picker.find("[data-testid='scope-picker-kind-branch_warehouse']").click
      picker.find("[data-testid='scope-picker-cancel']").click
      expect(page).to have_no_css("[data-testid='scope-picker'][open]")
      expect(scope_value(:create_goods_receipts)).to eq("selected_warehouses")
      expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id ])
      expect(page.evaluate_script("document.activeElement.dataset.testid")).to eq("scope-chip-create_goods_receipts")

      picker = open_scope_picker(:create_goods_receipts)
      picker_option(gamma).find("input").check
      picker.send_keys(:escape)
      expect(page).to have_no_css("[data-testid='scope-picker'][open]")
      expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id ])
      expect(page.evaluate_script("document.activeElement.dataset.testid")).to eq("scope-chip-create_goods_receipts")
      expect(unsaved_visible?).to be(false)
    end

    # BUG-078: closing queues the dialog's close event as a separate task. A
    # picker reopened for another permission before that task runs must stay
    # open — the stale event used to close it. Done in ONE script, so the
    # stale event always arrives after the reopen (deterministic).
    %w[scope-picker-cancel scope-picker-apply].each do |closer|
      it "stays open when reopened for another permission right after #{closer.delete_prefix('scope-picker-')}" do
        page.execute_script(<<~JS)
          document.querySelector("[data-testid='scope-chip-create_goods_receipts']").click();
          document.querySelector("[data-testid='#{closer}']").click();
          document.querySelector("[data-testid='scope-chip-view_goods_receipts']").click();
        JS
        sleep 0.3 # let the queued close event run
        expect(page).to have_css("[data-testid='scope-picker'][open]")
        expect(scope_picker.find("[data-testid='scope-picker-permission']"))
          .to have_text(I18n.t("admin.permission_roles.permissions.view_goods_receipts"))
      end
    end

    it "never carries one permission's pending edits to the next target" do
      picker = open_scope_picker(:create_goods_receipts)
      picker_option(beta).find("input").check
      picker.send_keys(:escape)

      picker = open_scope_picker(:view_goods_receipts)
      expect(picker_option(beta).find("input")).not_to be_checked
      expect(picker_option(alpha).find("input")).to be_checked
      picker_option(gamma).find("input").check
      picker.find("[data-testid='scope-picker-apply']").click

      expect(carried_scope_ids(:view_goods_receipts)).to eq([ alpha.id, gamma.id ])
      expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id ])
    end

    it "shows an inactive warehouse labelled and disabled — it cannot be newly selected" do
      picker = open_scope_picker(:create_goods_receipts)
      option = picker_option(closed)
      expect(option).to have_text(t("inactive"))
      expect(option.find("input")).to be_disabled
      picker.find("[data-testid='scope-picker-cancel']").click
    end

    it "is keyboard operable: Enter opens, the dialog takes focus, Escape closes" do
      scope_chip(:create_goods_receipts).send_keys(:enter)
      expect(page).to have_css("[data-testid='scope-picker'][open]")
      expect(page.evaluate_script("document.activeElement.closest('dialog') !== null")).to be(true)
      page.send_keys(:escape)
      expect(page).to have_no_css("[data-testid='scope-picker'][open]")
    end
  end

  it "keeps an inactive warehouse the permission already has (the server's rule) without rewriting it" do
    select_warehouses!(role, [ alpha, closed ], permissions: %w[create_goods_receipts])
    visit_role
    expect(carried_scope_ids(:create_goods_receipts)).to contain_exactly(alpha.id, closed.id)
    picker = open_scope_picker(:create_goods_receipts)
    expect(picker_option(closed).find("input")).to be_checked
    expect(picker_option(closed).find("input")).not_to be_disabled
    picker.find("[data-testid='scope-picker-apply']").click
    expect(carried_scope_ids(:create_goods_receipts)).to contain_exactly(alpha.id, closed.id)
  end

  it "saves what the picker applied, through the unchanged form fields" do
    visit_role
    choose_warehouse_scope(:create_goods_receipts, "selected_warehouses", warehouses: [ beta ])
    click_button I18n.t("forms.save")
    expect(page).to have_current_path(admin_permission_role_path(role))
    expect(OrganizationAccess::RoleWarehouseScopes.selections_for(role: role.reload)["create_goods_receipts"])
      .to eq([ alpha.id, beta.id ].sort)
  end

  it "works in Arabic (RTL) on a phone-sized screen" do
    owner.update!(preferred_locale: "ar")
    page.current_window.resize_to(390, 844)
    visit_role
    expect(page).to have_css("html[dir='rtl']")
    picker = open_scope_picker(:create_goods_receipts)
    expect(picker).to have_text(I18n.t("admin.permission_roles.warehouse_scope.picker.title", locale: :ar))
    width = page.evaluate_script("document.querySelector('[data-testid=scope-picker]').getBoundingClientRect().width")
    expect(width).to be >= 380
    picker_option(beta).find("input").check
    picker.find("[data-testid='scope-picker-apply']").click
    expect(scope_chip(:create_goods_receipts)).to have_text(I18n.t("admin.permission_roles.warehouse_scope.chip.selected", count: 2, locale: :ar))
    overflow = page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth + 1")
    expect(overflow).to be(false)
  ensure
    page.current_window.resize_to(1400, 1000)
  end
end
