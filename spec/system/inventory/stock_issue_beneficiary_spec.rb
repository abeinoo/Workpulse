require "rails_helper"

# The beneficiary field in a real browser (issue-beneficiary controller): it
# follows the chosen warehouse — a branch warehouse shows its owner read-only
# and sends no choice; a central one asks for a required choice with no
# default, and Unallocated reveals a required reason. Presentation only: the
# server enforces the rule (spec/requests/inventory/stock_issue_beneficiary_spec.rb).
RSpec.describe "Stock Issue beneficiary field (browser)", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business, preferred_locale: "en") }
  let!(:nasr)    { business.branches.create!(name: "Nasr City", active: true) }
  let!(:nasr_wh) { branch_warehouse_for(nasr, name: "Nasr WH") }
  let!(:central) { business.warehouses.create!(name: "Central", kind: "central") }

  def state
    page.evaluate_script(<<~JS)
      (() => {
        const field = document.querySelector("[data-testid='issue-beneficiary-field']");
        const select = field.querySelector("select"), reason = field.querySelector("textarea");
        return { owner: !field.querySelector("[data-testid='issue-beneficiary-owner']").hidden,
                 owner_name: field.querySelector("[data-issue-beneficiary-target='ownerName']").textContent,
                 choice: !field.querySelector("[data-testid='issue-beneficiary-choice']").hidden,
                 select_required: select.required, select_disabled: select.disabled,
                 reason: !field.querySelector("[data-testid='issue-beneficiary-reason']").hidden,
                 reason_required: reason.required, reason_disabled: reason.disabled };
      })()
    JS
  end

  def choose_warehouse(name, field: "stock_issue[warehouse_id]") = find("select[name='#{field}']").select(name)
  def choose_beneficiary(name, field: "stock_issue[beneficiary]") = find("select[name='#{field}']").select(name)

  before { sign_in owner }

  it "follows the warehouse on the New Stock Issue form" do
    visit new_inventory_stock_issue_path
    expect(page).to have_css("[data-testid='issue-beneficiary-field']")

    choose_warehouse("Nasr WH")
    expect(state).to include("owner" => true, "owner_name" => "Nasr City", "choice" => false, "select_disabled" => true,
                             "reason" => false)

    choose_warehouse("Central")
    expect(state).to include("owner" => false, "choice" => true, "select_required" => true, "select_disabled" => false,
                             "reason" => false, "reason_disabled" => true)
    expect(find("select[name='stock_issue[beneficiary]']").value).to eq("") # no default

    choose_beneficiary(I18n.t("inventory.stock_issues.beneficiary.unallocated"))
    expect(state).to include("reason" => true, "reason_required" => true, "reason_disabled" => false)

    choose_beneficiary("Nasr City")
    expect(state).to include("reason" => false, "reason_disabled" => true)

    choose_warehouse("Nasr WH") # back to a branch warehouse: the choice is not sent
    expect(state).to include("owner" => true, "select_disabled" => true, "reason_disabled" => true)
  end

  it "follows the warehouse on the import page" do
    visit import_inventory_stock_issues_path
    choose_warehouse("Central", field: "warehouse_id")
    expect(state).to include("choice" => true, "select_required" => true)
    choose_beneficiary(I18n.t("inventory.stock_issues.beneficiary.unallocated"), field: "beneficiary")
    expect(state).to include("reason" => true, "reason_required" => true)
    choose_warehouse("Nasr WH", field: "warehouse_id")
    expect(state).to include("owner" => true, "owner_name" => "Nasr City", "select_disabled" => true)
  end
end
