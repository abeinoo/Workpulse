require "rails_helper"

# Administrative revocation of one API device session (T-4, audit M3).
RSpec.describe "Admin API device session revocation", type: :request do
  let(:business) { create(:business) }
  let!(:owner) { create(:user, :owner, business: business) }
  let(:employee) { create(:user, business: business, password: "secret-pass-1", password_confirmation: "secret-pass-1") }

  def issue(user, install) = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { name: "Phone #{install}", install_id: install })

  it "lists the employee's devices without token data and revokes only the selected one, audited" do
    phone = issue(employee, "a")
    tablet = issue(employee, "b")
    sign_in owner
    get admin_user_path(employee)
    expect(response.body).to include("Phone a", "Phone b")
    [ phone.access_token, phone.refresh_token, ApiAccessToken.first.token_digest ].each { |secret| expect(response.body).not_to include(secret) }

    delete admin_user_api_session_path(employee, phone.session.public_id)
    expect(response).to redirect_to(admin_user_path(employee))
    expect(phone.session.reload).to have_attributes(revoked_reason: "admin_revoked", revoked_by: owner)
    expect(tablet.session.reload.revoked_at).to be_nil

    audit = AuditLog.find_by!(action: "api_session_revoked")
    expect(audit).to have_attributes(actor: owner, auditable: phone.session)
    expect(audit.metadata).to include("session" => phone.session.public_id, "reason" => "admin_revoked")
    expect(audit.created_at).to be_present
  end

  it "refuses an administrator who may not reset this employee's password" do
    role = create(:permission_role, business: business, permissions: %w[view_employees],
                                    permission_scopes: { "view_employees" => "all_branches" })
    viewer = create(:user, business: business, permission_role: role)
    session = issue(employee, "a").session
    sign_in viewer
    delete admin_user_api_session_path(employee, session.public_id)
    expect(session.reload.revoked_at).to be_nil
  end

  it "never reaches another business's sessions" do
    foreign = create(:user, password: "secret-pass-1", password_confirmation: "secret-pass-1")
    session = issue(foreign, "a").session
    sign_in owner
    delete admin_user_api_session_path(foreign, session.public_id)
    expect(response).to have_http_status(:not_found).or redirect_to(root_path)
    expect(session.reload.revoked_at).to be_nil
  end

  it "never revokes a session of another employee through this employee's URL" do
    other = create(:user, business: business, password: "secret-pass-1", password_confirmation: "secret-pass-1")
    session = issue(other, "a").session
    sign_in owner
    delete admin_user_api_session_path(employee, session.public_id)
    expect(response).to have_http_status(:not_found)
    expect(session.reload.revoked_at).to be_nil
  end
end
