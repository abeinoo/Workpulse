require "rails_helper"

RSpec.describe "OTP account activation (web)", type: :request do
  include ActiveJob::TestHelper

  let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :account_activation) }
  let!(:pending) { create(:user, :unregistered, business: business, phone_number: "01012345678", email: nil) }

  def start(identifier, channel: "sms", ip: "10.0.0.1")
    perform_enqueued_jobs do
      post users_activation_path, params: { identifier: identifier, channel: channel }, headers: { "REMOTE_ADDR" => ip }
    end
  end

  it "activates and signs the employee in (D9)" do
    get new_users_activation_path
    expect(response).to have_http_status(:ok)
    expect(response.headers["Referrer-Policy"]).to eq("no-referrer")

    start("01012345678")
    expect(response).to redirect_to(verify_users_activation_path)
    follow_redirect!
    code = otp_code_sent_to("+201012345678")
    expect(response.body).not_to include(code)

    post confirm_users_activation_path, params: { otp_code: code }
    expect(response).to redirect_to(password_users_activation_path)

    patch complete_users_activation_path, params: { password: "secret-pass-1", password_confirmation: "secret-pass-1" }
    expect(response).to redirect_to(root_path)
    get root_path
    expect(response).to have_http_status(:ok)
    expect(pending.reload.valid_password?("secret-pass-1")).to be(true)
  end

  it "answers an unknown number exactly like a real one" do
    start("01012345678")
    real = [ response.status, response.location, flash[:notice] ]
    reset!
    start("01099999999")
    expect([ response.status, response.location, flash[:notice] ]).to eq(real)
    follow_redirect!
    expect(response.body).to include(I18n.t("otp.form.code_label"))
  end

  it "rejects a wrong code and re-renders" do
    start("01012345678")
    code = otp_code_sent_to("+201012345678")
    post confirm_users_activation_path, params: { otp_code: code == "000000" ? "111111" : "000000" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include(I18n.t("otp.errors.invalid"))
  end

  it "cannot reach the password step without a verified code" do
    get password_users_activation_path
    expect(response).to redirect_to(new_users_activation_path)
    patch complete_users_activation_path, params: { password: "secret-pass-1", password_confirmation: "secret-pass-1" }
    expect(response).to redirect_to(new_users_activation_path)
    expect(pending.reload.encrypted_password).to be_blank
  end

  describe "CAPTCHA threshold (D10, TQ-10)" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original
    end

    it "fails closed with 429 above the per-IP threshold while no provider is configured" do
      threshold = OrganizationAccess::Identity::Flags.captcha_threshold
      threshold.times { |i| start("0109#{i.to_s.rjust(7, '0')}", ip: "10.9.9.#{i % 3}") } # other IPs
      (threshold + 1).times { |i| start("0108#{i.to_s.rjust(7, '0')}", ip: "10.0.0.7") }
      expect(response).to have_http_status(:too_many_requests)
      expect(response.body).to include(ERB::Util.html_escape(I18n.t("otp.errors.captcha_required")))
    end
  end

  it "redirects signed-in users away" do
    sign_in create(:user, business: business)
    get new_users_activation_path
    expect(response).to redirect_to(root_path)
  end
end
