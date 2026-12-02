require "rails_helper"

# Home's secondary analytics cache (D5): a cached result must never be served
# to another user, nor across businesses, days, permission or scope changes.
RSpec.describe Dashboard::Insights do
  let(:business) { create(:business) }
  let(:role)     { business.permission_roles.create!(name: "R", permissions: %w[view_attendance view_reports]) }
  let(:viewer)   { create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) } }
  let(:day)      { Date.new(2026, 12, 2) }

  def key(user: viewer, section: "performance", on: day, ids: [ 1, 2, 3 ])
    described_class.cache_key(viewer: user.reload, section: section, day: on, scope_ids: ids)
  end

  it "is stable for the same viewer, access, day and scope (order-independent)" do
    expect(key(ids: [ 3, 1, 2 ])).to eq(key(ids: [ 1, 2, 3 ]))
  end

  it "differs per user, even with identical role and scope" do
    other = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
    expect(key(user: other)).not_to eq(key)
  end

  it "differs per business day, section and data scope" do
    expect(key(on: day + 1)).not_to eq(key)
    expect(key(section: "recommendations")).not_to eq(key)
    expect(key(ids: [ 1, 2 ])).not_to eq(key)
  end

  it "changes when the viewer's permissions or scopes change" do
    before = key
    role.update!(permissions: role.permissions + %w[view_employees])
    expect(key).not_to eq(before)

    before = key
    role.update!(permission_scopes: { "view_attendance" => "branch" })
    expect(key).not_to eq(before)
  end

  it "carries the business and the user" do
    expect(key).to include("b#{business.id}", "u#{viewer.id}")
  end
end
