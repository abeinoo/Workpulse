require "rails_helper"

# UserPolicy#invite? / #revoke_invitation? (account invitations, 2026-12-27):
# the authority to activate / deactivate the account, never on one's own
# record, and an invitation only for an active, still-pending account.
RSpec.describe UserPolicy, "account invitations" do
  include ApiCharacterizationHelpers

  let(:business) { create(:business) }
  let(:owner) { create(:user, :owner, business: business) }
  let(:manager) do
    api_user_with(business, :view_employees, :manage_employees,
                  scopes: { "view_employees" => "all_branches", "manage_employees" => "all_branches" })
  end
  let(:viewer) { api_user_with(business, :view_employees, scopes: { "view_employees" => "all_branches" }) }
  let(:pending) { create(:user, :unregistered, business: business, email: "p@example.com") }

  def invite?(actor, record) = described_class.new(actor, record).invite?
  def revoke?(actor, record) = described_class.new(actor, record).revoke_invitation?

  it "lets the owner and an employee manager invite a pending employee" do
    expect(invite?(owner, pending)).to be(true)
    expect(invite?(manager, pending)).to be(true)
    expect(revoke?(manager, pending)).to be(true)
  end

  it "refuses a viewer without manage_employees" do
    expect(invite?(viewer, pending)).to be(false)
    expect(revoke?(viewer, pending)).to be(false)
  end

  it "refuses one's own record" do
    pending_manager = manager.tap { |u| u.update_column(:encrypted_password, "") }
    expect(invite?(pending_manager, pending_manager)).to be(false)
    expect(revoke?(pending_manager, pending_manager)).to be(false)
  end

  it "refuses registered, invitation-activated and inactive accounts" do
    registered = create(:user, business: business, password: "secret-pass-1", password_confirmation: "secret-pass-1")
    activated = create(:user, :unregistered, business: business).tap { |u| u.update_column(:activated_at, Time.current) }
    inactive = create(:user, :unregistered, business: business, active: false)
    [ registered, activated, inactive ].each { |record| expect(invite?(owner, record)).to be(false) }
  end

  it "refuses an account of another business" do
    expect(invite?(owner, create(:user, :unregistered))).to be(false)
  end
end
