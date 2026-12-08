require "rails_helper"

# DailyReconciliationPolicy::Scope after the 2026-12-06 redesign: the
# view_daily_reconciliation branch scope, plus the user's OWN days — never
# every reconciliation of the business for an unset scope (the old fail-open).
RSpec.describe DailyReconciliationPolicy::Scope do
  let(:business) { create(:business) }
  let(:shubra)   { create(:branch, business: business, name: "Shubra") }
  let(:nasr)     { create(:branch, business: business, name: "Nasr") }
  let(:shift)    { create(:shift, :fixed_time, business: business) }

  def dr(branch, date: Date.new(2026, 8, 18), depositor: nil)
    DailyReconciliation.create!(branch: branch, business: business, state: "closed", opened_at: 1.hour.ago,
                                closed_at: Time.current, business_date: date).tap do |r|
      TillSession.create!(daily_reconciliation: r, depositor_id: depositor&.id)
    end
  end

  def user_with(perms, scopes = {})
    role = business.permission_roles.create!(name: "R #{SecureRandom.hex(3)}", permissions: perms, permission_scopes: scopes)
    create(:user, business: business, permission_role: role)
  end

  def visible(user) = described_class.new(user, DailyReconciliation).resolve

  let!(:at_shubra) { dr(shubra) }
  let!(:at_nasr)   { dr(nasr) }

  it "an unresolvable view_daily_reconciliation scope no longer lists every reconciliation" do
    manager = user_with(%w[view_daily_reconciliation], "view_daily_reconciliation" => "selected_branches")
    manager.permission_role.update_column(:permission_scopes, { "view_daily_reconciliation" => "business" })
    expect(visible(User.find(manager.id))).to be_empty
  end

  it "Selected Branches lists only those branches; All Branches lists all" do
    manager = user_with(%w[view_daily_reconciliation], "view_daily_reconciliation" => "selected_branches")
    PermissionRoleBranchScope.create!(business: business, permission_role: manager.permission_role,
                                      permission: "view_daily_reconciliation", branch: shubra)
    expect(visible(manager)).to contain_exactly(at_shubra)
    expect(visible(user_with(%w[view_daily_reconciliation], "view_daily_reconciliation" => "all_branches")))
      .to contain_exactly(at_shubra, at_nasr)
  end

  it "a cashier (no view permission) finds only the days they take part in" do
    cashier = user_with(%w[close_till_session create_till_deposit])
    mine    = dr(nasr, date: Date.new(2026, 8, 19), depositor: cashier)
    expect(visible(cashier)).to contain_exactly(mine)
  end

  it "a holder of the view permission gets no extra days merely by being the depositor" do
    manager = user_with(%w[view_daily_reconciliation], "view_daily_reconciliation" => "selected_branches")
    dr(nasr, date: Date.new(2026, 8, 20), depositor: manager)
    expect(visible(manager)).to be_empty
  end

  it "includes the user's own shift days at a branch" do
    manager = user_with(%w[view_daily_reconciliation], "view_daily_reconciliation" => "selected_branches")
    create(:shift_assignment, user: manager, branch: nasr, shift: shift,
                              effective_from: Date.new(2026, 8, 18), effective_to: Date.new(2026, 8, 18))
    expect(visible(manager)).to contain_exactly(at_nasr)
  end
end
