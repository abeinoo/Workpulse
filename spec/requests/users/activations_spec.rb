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

  describe "CAPTCHA and shared branch IPs (D10, TQ-10, audit M7)" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original
    end

    let(:per_ip)  { OrganizationAccess::Identity::Flags.captcha_distinct_identifiers_per_ip }
    let(:per_id)  { OrganizationAccess::Identity::Flags.captcha_starts_per_identifier }
    let(:branch_ip) { "10.0.0.7" }

    def number(i) = "0108#{i.to_s.rjust(7, '0')}"
    def captcha_refused? = response.status == 429 && response.body.include?(ERB::Util.html_escape(I18n.t("otp.errors.captcha_required")))

    it "lets every employee of a branch sharing one IP start, each with their own number, even repeatedly" do
      per_ip.times { |i| 2.times { start(number(i), ip: branch_ip) } }
      expect(response).to redirect_to(verify_users_activation_path)
    end

    it "fails closed with 429 once one IP sweeps more distinct identifiers than the threshold" do
      (per_ip + 1).times { |i| start(number(i), ip: branch_ip) }
      expect(captcha_refused?).to be(true)
      start(number(0), ip: "10.0.0.8") # another branch is unaffected
      expect(response).to redirect_to(verify_users_activation_path)
    end

    it "fails closed when one identifier is attacked from many IPs" do
      per_id.times { |i| start("01012345678", ip: "10.1.#{i}.1") }
      expect(response).to redirect_to(verify_users_activation_path)
      start("01012345678", ip: "10.2.0.1")
      expect(captcha_refused?).to be(true)
      start(number(1), ip: "10.2.0.1") # other identifiers from that IP still work
      expect(response).to redirect_to(verify_users_activation_path)
    end

    it "keeps the per-IP + identifier limit and the silent destination caps for one destination" do
      6.times { start("01012345678", ip: branch_ip) }
      expect(response).to have_http_status(:too_many_requests)
      expect(otp_codes_sent_to("+201012345678").size).to be <= 5
    end

    it "answers the same for a real and an unknown identifier at the threshold (no enumeration)" do
      per_id.times { |i| start("01012345678", ip: "10.3.#{i}.1") }
      start("01012345678", ip: "10.4.0.1")
      real = [ response.status, response.body.scan(/otp\.errors|captcha_required|#{Regexp.escape(I18n.t("otp.errors.captcha_required"))}/).sort ]
      per_id.times { |i| start("01099999999", ip: "10.5.#{i}.1") }
      start("01099999999", ip: "10.4.0.1")
      expect([ response.status, response.body.scan(/otp\.errors|captcha_required|#{Regexp.escape(I18n.t("otp.errors.captcha_required"))}/).sort ]).to eq(real)
    end
  end

  describe "older handle after a repeated start (audit H1)" do
    def two_starts_then_first_handle(identifier)
      start(identifier)
      first = session[:otp_activation_challenge]
      start(identifier)
      first
    end

    it "behaves identically for a real pending account and an unknown identifier" do
      outcomes = %w[01012345678 01099999999].map do |identifier|
        reset!
        first = two_starts_then_first_handle(identifier)
        travel(2.minutes) do
          resend = OrganizationAccess::Identity::ActivationFlow.new.resend(public_id: first)
          verifies = Array.new(5) { OrganizationAccess::Identity::ActivationFlow.new.verify(public_id: first, otp_code: "123456").error }
          [ resend.error, verifies ]
        end
      end
      expect(outcomes.first).to eq([ :not_found, [ :invalid ] * 5 ])
      expect(outcomes.last).to eq(outcomes.first)
    end

    it "supersedes across typed formats of the same number on both paths" do
      %w[01012345678 01099999999].each do |national|
        reset!
        start(national)
        first = session[:otp_activation_challenge]
        start("+2#{national}")
        expect(Verification::Challenge.find_by(public_id: first).status).to eq("cancelled")
      end
    end
  end

  it "redirects signed-in users away" do
    sign_in create(:user, business: business)
    get new_users_activation_path
    expect(response).to redirect_to(root_path)
  end
end
