require "rails_helper"

# Two-step web sign-in (SEC-SIGNIN-1,
# docs/security/web_sign_in_identifier_branching_decision.md): the typed phone
# number or email decides between the password screen (active account that can
# sign in) and the "New to Work Pulse" screen (everything else). The password
# itself still goes through Devise's unchanged POST /users/sign_in.
RSpec.describe "Web sign-in: identifier step", type: :request do
  let(:business) { create(:business, name: "Salon Secret Name") }
  let!(:phone_user) { create(:user, :phone_only, business: business, phone_number: "01012345678", first_name: "Zainab") }
  let!(:email_user) { create(:user, business: business, email: "mona@example.com", phone_number: nil, first_name: "Mona") }

  def html = Nokogiri::HTML(response.body)
  def t_html(key, **) = ERB::Util.html_escape(I18n.t(key, **))

  # Step 1 as a browser submits it: email mode for an email, otherwise phone
  # mode with a country code (Egypt by default).
  def identify(identifier, ip: "10.0.0.1", country: "EG")
    params = identifier.include?("@") ? { mode: "email", email: identifier } : { mode: "phone", country: country, phone: identifier }
    post identify_user_session_path, params: params, headers: { "REMOTE_ADDR" => ip }
  end

  def display_of(identifier, country: "EG")
    builder = OrganizationAccess::Identity::SignInIdentifier
    (identifier.include?("@") ? builder.build(mode: "email", email: identifier) : builder.build(mode: "phone", country: country, phone: identifier)).display
  end

  def login_field = html.at_css("input[name='user[login]']")["value"]

  def sign_in_with(login, password = "password123", remember_me: "0")
    post user_session_path, params: { user: { login: login, password: password, remember_me: remember_me } }
  end

  def signed_in?
    get root_path
    !response.redirect? || response.location != new_user_session_url
  end

  def new_to_work_pulse? = response.body.include?(t_html("auth.new_to_work_pulse.title"))
  def password_screen? = html.at_css("form[action='#{user_session_path}'] input[name='user[password]']").present?

  describe "step 1" do
    it "asks for a mobile number with a country code and no password" do
      get new_user_session_path
      expect(response).to have_http_status(:ok)
      form = html.at_css("form[action='#{identify_user_session_path}']")
      expect(form.at_css("input[name='mode']")["value"]).to eq("phone")
      expect(form.at_css("input[name='phone'][type='tel']")).to be_present
      expect(form.at_css("input[name='email']")).to be_nil
      expect(html.at_css("input[type='password']")).to be_nil
      expect(response.body).to include(t_html("auth.sign_in.continue"), t_html("auth.sign_in.phone_subtitle"))
      expect(response.body).not_to include(t_html("auth.new_to_work_pulse.title"))
    end

    it "offers only Egypt (+20, selected by default) and Saudi Arabia (+966), with flag, name and code" do
      get new_user_session_path
      options = html.css("select[name='country'] option")
      expect(options.map { _1["value"] }).to eq(%w[EG SA])
      expect(options.map(&:text)).to eq([ "🇪🇬 #{I18n.t('auth.countries.EG')} (+20)", "🇸🇦 #{I18n.t('auth.countries.SA')} (+966)" ])
      expect(html.at_css("select[name='country'] option[selected]")["value"]).to eq("EG")
      expect(html.at_css(".country-select__dial").text).to eq("+20")
    end

    it "refuses a country that is not offered" do
      post identify_user_session_path, params: { mode: "phone", country: "US", phone: "2025550123" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(t_html("auth.sign_in.invalid_phone"))
      post identify_user_session_path, params: { mode: "phone", country: "EG", phone: "+447911123456" }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "switches to email and back, without a password field" do
      get new_user_session_path
      get html.at_css("a[data-auth-switch='email']")["href"]
      expect(html.at_css("input[name='mode']")["value"]).to eq("email")
      expect(html.at_css("input[name='email'][type='email']")).to be_present
      expect(html.at_css("input[name='phone'], select[name='country']")).to be_nil
      expect(response.body).to include(t_html("auth.sign_in.email_subtitle"))

      get html.at_css("a[data-auth-switch='phone']")["href"]
      expect(html.at_css("input[name='phone']")).to be_present
      expect(html.at_css("input[name='email']")).to be_nil
    end

    it "refuses a malformed phone or email with one shape-only message, keeping what was typed" do
      %w[abc 12].each do |typed|
        identify(typed)
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(t_html("auth.sign_in.invalid_phone"))
        expect(html.at_css("input[name='phone']")["value"]).to eq(typed)
      end
      identify("mona@")
      expect(response.body).to include(t_html("auth.sign_in.invalid_email"))
      expect(html.at_css("input[name='email']")["value"]).to eq("mona@")
    end
  end

  describe "A: active account → password screen" do
    it "for a phone in any equivalent format, showing what was typed with a way to change it" do
      identify("+20 101 234 5678")
      expect(response).to redirect_to(password_user_session_path)
      follow_redirect!

      expect(password_screen?).to be(true)
      expect(html.at_css(".auth-identifier__value").text).to eq("+20 1012345678")
      expect(html.at_css("a.auth-identifier__change")["href"]).to eq(new_user_session_path)
      expect(login_field).to eq("+201012345678")
      expect(html.at_css("input[name='user[remember_me]'][type='checkbox']")).to be_present
      expect(new_to_work_pulse?).to be(false)
    end

    it "for a Saudi +966 account from its national number" do
      create(:user, :phone_only, business: business, phone_number: "+966501234567")
      identify("0501234567", country: "SA")
      expect(response).to redirect_to(password_user_session_path)
      follow_redirect!
      expect(html.at_css(".auth-identifier__value").text).to eq("+966 501234567")
      sign_in_with(login_field)
      expect(response).to redirect_to(root_path)
    end

    it "brings the Change link back to step 1 with the country and number filled in" do
      create(:user, :phone_only, business: business, phone_number: "+966501234567")
      identify("0501234567", country: "SA")
      follow_redirect!
      get html.at_css("a.auth-identifier__change")["href"]
      expect(html.at_css("select[name='country'] option[selected]")["value"]).to eq("SA")
      expect(html.at_css("input[name='phone']")["value"]).to eq("0501234567")
    end

    it "for an email-only account, case-insensitively" do
      identify("MONA@example.com")
      expect(response).to redirect_to(password_user_session_path)
      follow_redirect!
      expect(password_screen?).to be(true)
      expect(new_to_work_pulse?).to be(false)
    end

    it "signs in with the right password through Devise and clears the stored identifier" do
      identify("01012345678")
      follow_redirect!
      sign_in_with(login_field)
      expect(response).to redirect_to(root_path)
      expect(signed_in?).to be(true)
      expect(session[Users::SessionsController::IDENTIFIER_KEY]).to be_nil
    end

    it "keeps remember-me" do
      identify("mona@example.com")
      sign_in_with("mona@example.com", remember_me: "1")
      expect(response.cookies["remember_user_token"]).to be_present
    end

    it "rejects a wrong password with Devise's generic answer, back on the password screen" do
      identify("01012345678")
      follow_redirect!
      sign_in_with(login_field, "wrong-password")

      expect(response).to have_http_status(:unprocessable_content)
      expect(password_screen?).to be(true)
      expect(html.at_css(".auth-identifier__value").text).to eq("+20 1012345678")
      wrong_password_alert = html.at_css(".flash--alert").text.strip
      expect(wrong_password_alert).to be_present
      expect(signed_in?).to be(false)

      sign_in_with("01099999999", "wrong-password")
      expect(html.at_css(".flash--alert").text.strip).to eq(wrong_password_alert)
    end

    it "redirects to step 1 when the password screen is opened without an identifier" do
      get password_user_session_path
      expect(response).to redirect_to(new_user_session_path)
    end
  end

  describe "B: unknown, deactivated, pending or ambiguous → New to Work Pulse" do
    let!(:inactive) { create(:user, business: business, email: "gone@example.com", phone_number: "01055555555", active: false) }
    let!(:pending)  { create(:user, :phone_only, :unregistered, business: business, phone_number: "01112345678") }

    def screen_for(identifier)
      identify(identifier)
      expect(response).to redirect_to(new_to_work_pulse_user_session_path)
      follow_redirect!
      response.body
    end

    {
      "an unknown phone" => "01099999999",
      "an unknown email" => "nobody@example.com",
      "a deactivated phone" => "01055555555",
      "a deactivated email" => "gone@example.com",
      "a pending account" => "01112345678"
    }.each do |label, identifier|
      it "for #{label}" do
        screen_for(identifier)
        expect(new_to_work_pulse?).to be(true)
        expect(password_screen?).to be(false)
        expect(html.at_css(".auth-identifier__value").text).to eq(display_of(identifier))
      end
    end

    it "for an ambiguous phone match — never an arbitrary account" do
      other = create(:user, :phone_only, business: create(:business), phone_number: "+966500000777")
      other.update_column(:phone_number, "201012345678")
      screen_for("+201012345678")
      expect(new_to_work_pulse?).to be(true)
    end

    it "is the same page for unknown, deactivated and pending (only the typed identifier differs)" do
      bodies = { "01099999999" => nil, "01055555555" => nil, "01112345678" => nil }.to_h do |identifier, _|
        [ identifier, screen_for(identifier).gsub(display_of(identifier), "IDENTIFIER") ]
      end
      expect(bodies.values.uniq.size).to eq(1)
    end

    it "offers joining by invitation link / QR with approval, and a Contact Us placeholder for a new business" do
      screen_for("01099999999")
      expect(response.body).to include(t_html("auth.new_to_work_pulse.join.title"), t_html("auth.new_to_work_pulse.join.invitation"),
                                       t_html("auth.new_to_work_pulse.join.approval"), t_html("auth.new_to_work_pulse.create.title"),
                                       t_html("auth.new_to_work_pulse.create.contact_us"))
      expect(html.css("a").map { _1["href"] }).to include(new_user_registration_path)
      expect(html.css("a").map { _1["href"] }).not_to include(join_path)
      expect(html.at_css(".auth-card form")).to be_nil
    end

    it "offers OTP activation only while a channel is live AND activation is switched on (the same for every identifier)" do
      allow(OrganizationAccess::Identity::Flags).to receive(:live_channels).and_return([])
      allow(OrganizationAccess::Identity::Flags).to receive(:global).and_call_original
      allow(OrganizationAccess::Identity::Flags).to receive(:global).with(:account_activation).and_return(true)
      screen_for("01099999999")
      expect(response.body).not_to include(new_users_activation_path)

      allow(OrganizationAccess::Identity::Flags).to receive(:live_channels).and_return(%w[sms])
      screen_for("01099999999")
      expect(html.css("a").map { _1["href"] }).to include(new_users_activation_path)
    end

    # 3asb email sign-in (2026-12-21): the email channel going live must not add
    # the activation link to the Work Pulse page while activation itself is off.
    it "does not offer activation when a channel is live but activation is off" do
      allow(OrganizationAccess::Identity::Flags).to receive(:live_channels).and_return(%w[email])
      screen_for("01099999999")
      expect(response.body).not_to include(new_users_activation_path)
    end

    it "lets a deactivated account neither sign in nor claim a second identity" do
      screen_for("01055555555")
      sign_in_with("01055555555")
      expect(signed_in?).to be(false)

      expect do
        post user_registration_path, params: { user: { phone_number: "01055555555", password: "claim12345",
                                                       password_confirmation: "claim12345" } }
      end.not_to change(User, :count)
      expect(inactive.reload.active).to be(false)
      expect(signed_in?).to be(false)
    end
  end

  describe "disclosure limits" do
    it "never shows a name, business or other contact of the account" do
      identify("01012345678")
      follow_redirect!
      identify("mona@example.com")
      follow_redirect!
      [ "Zainab", "Mona", "Salon Secret Name" ].each { expect(response.body).not_to include(_1) }

      phone_user.update!(email: "zainab@example.com")
      identify("01012345678")
      follow_redirect!
      expect(response.body).not_to include("zainab@example.com")
    end

    it "keeps the identifier out of URLs and caches" do
      identify("01012345678")
      expect(response.location).not_to include("0101")
      follow_redirect!
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "creates, changes and signs in no account" do
      expect { %w[01012345678 nobody@example.com 01099999999].each { identify(_1) } }
        .not_to change { [ User.count, User.maximum(:updated_at) ] }
      expect(signed_in?).to be(false)
    end

    it "leaves the API login answer unchanged (one failure message for every cause)" do
      [ [ "01012345678", "wrong-password" ], [ "01099999999", "password123" ] ].each do |login, password|
        post "/api/v1/auth/login", params: { login: login, password: password }, as: :json
        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["message"]).to eq("Invalid credentials")
      end
    end
  end

  describe "signed-in user" do
    it "is sent on from every step" do
      sign_in phone_user
      identify("01012345678")
      expect(response).to be_redirect
      expect(response.location).not_to eq(password_user_session_url)
      get new_to_work_pulse_user_session_path
      expect(response.location).not_to eq(new_to_work_pulse_user_session_url)
    end
  end

  describe "throttling (memory cache store; the test default is a null store)" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original
    end

    def throttled? = response.status == 429 && response.body.include?(t_html("auth.sign_in.rate_limited"))

    it "allows 10 lookups per identifier per IP in 5 minutes, then answers 429 identically for any identifier" do
      10.times { identify("01012345678") }
      expect(response).to redirect_to(password_user_session_path)
      identify("01012345678")
      expect(throttled?).to be(true)
      real = response.body

      11.times { identify("01099999999") }
      expect(throttled?).to be(true)
      expect(response.body).to eq(real)
    end

    it "counts equivalent phone formats as one identifier" do
      %w[01012345678 +201012345678 201012345678 00201012345678 ٠١٠١٢٣٤٥٦٧٨].each { |f| 2.times { identify(f) } }
      identify("+20 101 234 5678")
      expect(throttled?).to be(true)
    end

    it "caps lookups at 60 per IP per minute" do
      60.times { |i| identify("mona#{i}@example.com") }
      identify("mona@example.com")
      expect(throttled?).to be(true)
      identify("mona@example.com", ip: "10.0.0.2")
      expect(response).to redirect_to(password_user_session_path)
    end

    it "stops disclosing after a sweep of distinct identifiers from one IP, without blocking sign-in" do
      limit = OrganizationAccess::Identity::SignInResolution::SWEEP_LIMIT
      (limit + 1).times { |i| identify("swept#{i}@example.com") }
      identify("nobody@example.com")
      expect(response).to redirect_to(password_user_session_path)

      identify("01012345678")
      sign_in_with("01012345678")
      expect(response).to redirect_to(root_path)
    end

    it "keeps the password-step throttles of POST /users/sign_in" do
      11.times { sign_in_with("01012345678", "wrong-password") }
      expect(throttled?).to be(true)
    end

    it "does not touch the OTP CAPTCHA counters (sign-in can never hit the fail-closed CAPTCHA)" do
      40.times { |i| identify("staff#{i}@example.com") }
      keys = Rails.cache.instance_variable_get(:@data).keys
      expect(keys.grep(/otp-captcha/)).to be_empty
      expect(OrganizationAccess::Identity::Captcha.allow?(ip: "10.0.0.1", identifier: "01012345678")).to be(true)
    end

    it "keeps typed identifiers out of cache keys" do
      identify("mona@example.com")
      keys = Rails.cache.instance_variable_get(:@data).keys.join(" ")
      expect(keys).not_to include("mona@example.com")
    end
  end

  describe "languages" do
    def switch_to(locale) = patch(set_locale_path, params: { locale: locale })

    it "renders every step in Arabic, right to left, with the phone kept left to right" do
      switch_to("ar")
      get new_user_session_path
      expect(response.body).to include('lang="ar"', 'dir="rtl"', t_html("auth.sign_in.phone_subtitle", locale: :ar),
                                       t_html("auth.countries.EG", locale: :ar), t_html("auth.sign_in.continue_with_email", locale: :ar))
      expect(html.at_css(".phone-field")["dir"]).to eq("ltr")

      identify("01012345678")
      follow_redirect!
      expect(response.body).to include('dir="rtl"', t_html("auth.sign_in.password_title", locale: :ar))
      expect(html.at_css("bdi.auth-identifier__value")["dir"]).to eq("ltr")

      identify("01099999999")
      follow_redirect!
      expect(response.body).to include(t_html("auth.new_to_work_pulse.title", locale: :ar),
                                       t_html("auth.new_to_work_pulse.create.contact_us", locale: :ar))
    end

    it "renders in English by default, with the language and theme controls on every step" do
      [ -> { get new_user_session_path },
        -> { identify("01012345678") && follow_redirect! },
        -> { identify("01099999999") && follow_redirect! } ].each do |visit|
        visit.call
        expect(response.body).to include('lang="en"')
        expect(html.at_css("[data-controller~='theme'], [data-action*='theme#']")).to be_present
        expect(html.at_css("[data-controller='lang-switcher'][data-lang-switcher-url-value='#{set_locale_path}']")).to be_present
      end
    end
  end
end
