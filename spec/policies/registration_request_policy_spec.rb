require "rails_helper"

RSpec.describe RegistrationRequestPolicy do
  let(:business) { registration_business }
  let!(:owner) { create(:user, :owner, business: business) }
  let(:request_record) do
    link = registration_link_for(business, actor: owner)
    RegistrationRequest.create!(business: business, registration_link: link, first_name: "A", last_name: "B",
                                phone_number: "+201012345678", contact_digest: "d", verified_channel: "sms",
                                contact_verified_at: Time.current, expires_at: 30.days.from_now)
  end

  def policy(user, record = request_record) = described_class.new(user, record)

  it "lets the owner see, approve, reject and manage links" do
    expect(policy(owner)).to have_attributes(show?: true, approve?: true, reject?: true, manage_links?: true)
  end

  it "requires view_all_employee_requests with an All Branches scope (TQ-3)" do
    expect(policy(registration_reviewer(business)).show?).to be(true)
    expect(policy(registration_reviewer(business, scope: "selected_branches")).show?).to be(false)
    expect(policy(create(:user, business: business)).show?).to be(false)
  end

  it "requires the approve / reject permission for each decision" do
    role = create(:permission_role, business: business,
                                    permissions: %w[view_employee_requests view_all_employee_requests reject_employee_requests],
                                    permission_scopes: { "view_all_employee_requests" => "all_branches" })
    rejector = create(:user, business: business, permission_role: role)
    expect(policy(rejector)).to have_attributes(show?: true, approve?: false, reject?: true, manage_links?: false)
  end

  it "never reaches another business's requests" do
    other_reviewer = registration_reviewer(create(:business))
    expect(policy(other_reviewer).show?).to be(false)
    expect(RegistrationRequestPolicy::Scope.new(other_reviewer, RegistrationRequest).resolve).not_to include(request_record)
  end

  it "is not granted by employee-management permissions" do
    role = create(:permission_role, business: business, permissions: %w[view_employees manage_employees],
                                    permission_scopes: { "view_employees" => "all_branches", "manage_employees" => "all_branches" })
    hr = create(:user, business: business, permission_role: role)
    expect(policy(hr, RegistrationRequest).index?).to be(false)
  end
end
