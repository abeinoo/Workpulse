require "rails_helper"

# Which account a Google sign-in selects (docs/architecture/authentication_modernization.md §6),
# over HTTP, with several businesses and accounts present — and that the
# resulting cookie session replaces any previous one.
RSpec.describe "Google sign-in account matching", type: :request do
  include_context "google sign-in"

  let(:gmail) { "salon.owner@gmail.com" }

  def json = JSON.parse(response.body)

  def trusted_user(email:, business: create(:business), **attrs)
    create(:user, business: business, email: email, **attrs).tap { |u| u.update_column(:email_status, "legacy") }
  end

  def google_session(sub:, email: gmail)
    post "/api/v1/auth/google/nonce", params: { purpose: "sign_in" }, as: :json
    nonce = json.dig("data", "nonce")
    post "/api/v1/auth/google/session",
         params: { id_token: google_id_token(nonce: nonce, sub: sub, email: email), nonce: nonce }, as: :json
  end

  def signed_in_user_id
    get "/api/v1/me", as: :json
    response.status == 200 ? json.dig("data", "user", "id") || json.dig("data", "id") : nil
  end

  let!(:salon_owner) { trusted_user(email: gmail, business: create(:business, name: "Salon")) }
  let!(:synthetic)   { trusted_user(email: "synthetic.tester@gmail.com", business: create(:business, name: "Synthetic")) }
  let!(:bystander)   { trusted_user(email: "someone.else@gmail.com") }

  it "links and signs in exactly the account whose email matches, ignoring every other account" do
    google_session(sub: "owner-sub")
    expect(response).to have_http_status(:ok)
    expect(ExternalIdentity.live.sole).to have_attributes(user_id: salon_owner.id, business_id: salon_owner.business_id)
    expect(signed_in_user_id).to eq(salon_owner.id)
    expect(ExternalIdentity.where(user: [ synthetic, bystander ])).to be_empty
  end

  it "never matches a synthetic account with a different email" do
    google_session(sub: "unknown-sub", email: "not.registered@gmail.com")
    expect(json.dig("error", "details", 0, "code")).to eq("auth.no_account")
    expect(ExternalIdentity.count).to eq(0)
    expect(signed_in_user_id).to be_nil
  end

  it "signs in through an existing link without matching the email again" do
    link_google!(salon_owner, sub: "owner-sub", email: gmail)
    expect { google_session(sub: "owner-sub") }.not_to change(ExternalIdentity, :count)
    expect(signed_in_user_id).to eq(salon_owner.id)
  end

  it "follows the link of the Google account even when its email now matches a different account" do
    link_google!(synthetic, sub: "shared-sub", email: "synthetic.tester@gmail.com")
    google_session(sub: "shared-sub", email: gmail) # same Google account, email matching the salon owner
    expect(signed_in_user_id).to eq(synthetic.id)
    expect(ExternalIdentity.where(user: salon_owner)).to be_empty # never re-linked or moved
  end

  it "refuses to link a second Google account to an account that already has one" do
    link_google!(salon_owner, sub: "first-sub", email: gmail)
    google_session(sub: "second-sub")
    expect(response).to have_http_status(:conflict)
    expect(ExternalIdentity.live.where(user: salon_owner).pluck(:subject)).to eq([ "first-sub" ])
  end

  it "replaces an existing session with the account Google selects" do
    sign_in synthetic # a previous session in this browser
    expect(signed_in_user_id).to eq(synthetic.id)

    google_session(sub: "owner-sub")
    expect(response).to have_http_status(:ok)
    expect(json.dig("data", "user", "id")).to eq(salon_owner.id)
    expect(signed_in_user_id).to eq(salon_owner.id)
  end

  # Exactly one matching account (owner decision 2026-12-19): the unique index
  # on users.email is case-sensitive and the model lower-cases every write, so a
  # case-variant duplicate can exist only through a raw write (e.g. a legacy
  # row). Matching never picks one of them.
  it "refuses, with auth.account_unavailable, when two accounts match the email case-insensitively" do
    duplicate = trusted_user(email: "placeholder@gmail.com")
    User.connection.exec_update("UPDATE users SET email = $1 WHERE id = $2", "spec", [ gmail.upcase, duplicate.id ])

    google_session(sub: "owner-sub")
    expect(response).to have_http_status(:unprocessable_content)
    expect(json.dig("error", "details", 0, "code")).to eq("auth.account_unavailable")
    expect(ExternalIdentity.count).to eq(0)
    expect(AuditLog.where(action: "external_identity_linked")).to be_empty
    expect(signed_in_user_id).to be_nil
  end
end
