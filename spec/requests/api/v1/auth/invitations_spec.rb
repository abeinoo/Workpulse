require "rails_helper"

# POST /api/v1/auth/invitation/… (owner-approved 2026-12-27;
# docs/architecture/account_invitations.md): the 3asb activation page's backend.
RSpec.describe "Account invitation activation API", type: :request do
  include ActiveJob::TestHelper
  include_context "google sign-in"

  let(:business) { create(:business) }
  let(:admin) { create(:user, :owner, business: business) }
  let(:email) { "mona.staff@gmail.com" }
  let!(:pending) { create(:user, :unregistered, business: business, first_name: "Mona", email: email, phone_number: "01012345678") }
  let(:token) { OrganizationAccess::Identity::AccountInvitations.new.issue!(actor: admin, user_id: pending.id).record.token }

  def json = JSON.parse(response.body)
  def detail_code = json.dig("error", "details", 0, "code")

  def open_invitation(invitation_token = token) = post("/api/v1/auth/invitation/open", params: { invitation_token: invitation_token }, as: :json)

  def start_code(invitation_token = token)
    perform_enqueued_jobs { post "/api/v1/auth/invitation/email_code", params: { invitation_token: invitation_token }, as: :json }
  end

  def verify_code(challenge_token, code = otp_code_sent_to(email))
    post "/api/v1/auth/invitation/email_code/verify",
         params: { invitation_token: token, challenge_token: challenge_token, otp_code: code }, as: :json
  end

  def activate(activation_token, headers: {})
    post "/api/v1/auth/invitation/activate", params: { invitation_token: token, activation_token: activation_token },
                                             headers: headers, as: :json
  end

  def grant_by_code
    start_code
    verify_code(json.dig("data", "challenge_token"))
    json.dig("data", "activation_token")
  end

  it "runs open → email code → activate → signed in, never echoing a token or the full contacts" do
    open_invitation
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    invitation = json.dig("data", "invitation")
    expect(invitation).to include("business_name" => business.name, "first_name" => "Mona", "email_hint" => "m•••@gmail.com",
                                  "phone_hint" => "••••••78", "contact_verified" => false,
                                  "methods" => { "email_code" => true, "google" => true })
    expect(response.body).not_to include(token, email, "01012345678")

    start_code
    expect(response).to have_http_status(:accepted)
    expect(json.dig("data", "destination_hint")).to eq("m•••@gmail.com")
    expect(response.body).not_to include(token)

    verify_code(json.dig("data", "challenge_token"))
    expect(response).to have_http_status(:ok)
    grant = json.dig("data", "activation_token")
    expect(json.dig("data", "verification_method")).to eq("email_code")
    expect(pending.reload).to be_pending_activation

    get "/api/v1/me", as: :json
    expect(response).to have_http_status(:unauthorized)

    activate(grant)
    expect(response).to have_http_status(:ok)
    expect(json["data"]).to include("activated" => true, "signed_in" => true)
    expect(json.dig("data", "user", "id")).to eq(pending.id)
    expect(response.body).not_to include(token, grant)

    get "/api/v1/me", as: :json
    expect(response).to have_http_status(:ok)
    expect(pending.reload.activated_at).to be_present
  end

  it "activates by Google with the stored email" do
    nonce = google_nonce
    post "/api/v1/auth/invitation/google",
         params: { invitation_token: token, id_token: google_id_token(nonce: nonce, sub: "g-mona", email: email), nonce: nonce },
         as: :json
    expect(response).to have_http_status(:ok)
    activate(json.dig("data", "activation_token"))
    expect(json.dig("data", "signed_in")).to be(true)
  end

  it "answers every invitation problem with one 422 invitation.invalid" do
    open_invitation("unknown")
    expect(response).to have_http_status(:unprocessable_content)
    expect(detail_code).to eq("invitation.invalid")
    unknown_body = json["error"].except("message")

    expired = token
    travel 8.days do
      open_invitation(expired)
      expect(json["error"].except("message")).to eq(unknown_body)
    end
  end

  it "never accepts an email address from the request" do
    perform_enqueued_jobs do
      post "/api/v1/auth/invitation/email_code", params: { invitation_token: token, email: "attacker@example.com" }, as: :json
    end
    expect(response).to have_http_status(:accepted)
    expect(Messaging::Adapters::Fake.inbox.map(&:destination)).to eq([ email ])
  end

  it "refuses a challenge token from another flow" do
    start_code
    perform_enqueued_jobs { post "/api/v1/auth/email_otp", params: { email: email }, as: :json }
    sign_in_challenge = json.dig("data", "challenge_token")
    verify_code(sign_in_challenge)
    expect(response).to have_http_status(:unprocessable_content)
    expect(pending.reload.email_status).to eq("unverified")
  end

  it "keeps the phone-only account pending and says why" do
    phone_only = create(:user, :unregistered, business: business, email: nil, phone_number: "01098765432")
    phone_token = OrganizationAccess::Identity::AccountInvitations.new.issue!(actor: admin, user_id: phone_only.id).record.token

    open_invitation(phone_token)
    expect(json.dig("data", "invitation")).to include("methods" => { "email_code" => false, "google" => false },
                                                      "phone_verification" => "unavailable", "email_hint" => nil)
    start_code(phone_token)
    expect(detail_code).to eq("invitation.method_unavailable")
    expect(phone_only.reload).to be_pending_activation
  end

  it "keeps the browser login-CSRF rule of /auth/login on activate" do
    grant = grant_by_code
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    activate(grant, headers: { "Origin" => "https://evil.example" })
    expect(response).to have_http_status(:forbidden)
    expect(pending.reload).to be_pending_activation
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  it "keeps tokens out of the logged request parameters" do
    logged = []
    subscriber = ActiveSupport::Notifications.subscribe("process_action.action_controller") do |*, payload|
      logged << payload[:params].to_json
    end
    open_invitation
    grant = grant_by_code
    activate(grant)

    expect(logged.size).to eq(4)
    expect(logged.join).not_to include(token, grant)
    expect(logged.join).to include("[FILTERED]")
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end
end
