require "rails_helper"

# The Finance overview pages and their dashboard filters resolve branches from
# the same permission list (2026-12-06): the two constants must stay equal
# (Finance::BaseController may not name the Reporting-owned filters).
RSpec.describe Finance::DashboardFilters do
  it "uses the same overview permission list as Finance::BaseController" do
    expect(described_class::OVERVIEW_PERMISSIONS).to eq(Finance::BaseController::FINANCE_OVERVIEW_PERMISSIONS)
  end

  it "lists only branch-scopable permissions" do
    expect(described_class::OVERVIEW_PERMISSIONS.map(&:to_s) - PermissionRole::SCOPABLE_PERMISSIONS).to be_empty
  end
end
