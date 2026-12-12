require "rails_helper"

# Two-step sign-in in a real browser (SEC-SIGNIN-1): phone (Egypt / Saudi
# Arabia) or email → password for an active account, → "New to Work Pulse"
# otherwise; the full-height split layout on desktop and mobile; Arabic RTL;
# light and dark themes.
RSpec.describe "Sign-in flow", type: :system do
  let(:business) { create(:business) }
  let!(:employee) { create(:user, :phone_only, business: business, phone_number: "01012345678") }

  def js(script) = page.evaluate_script(script)

  def emulate(width, height: 900)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
                                    width: width, height: height, deviceScaleFactor: 1, mobile: width < 768)
  end

  def rect(selector)
    js("(() => { const r = document.querySelector(#{selector.to_json}).getBoundingClientRect();
                 return { left: Math.round(r.left), right: Math.round(r.right), top: Math.round(r.top),
                          width: Math.round(r.width), height: Math.round(r.height) }; })()").symbolize_keys
  end

  def viewport_width = js("document.documentElement.clientWidth")
  def no_horizontal_scroll? = js("document.documentElement.scrollWidth <= document.documentElement.clientWidth")

  # Turbo marks <html aria-busy> until a visit (including a cached preview) has
  # fully rendered; typing before that can be lost to the final render.
  def settle(step)
    expect(page).to have_css("html:not([aria-busy]) [data-auth-step='#{step}']")
  end

  def continue_with_phone(number, country: nil, expect_step: nil)
    select_country(country) if country
    fill_in "phone", with: number
    click_button I18n.t("auth.sign_in.continue")
    settle(expect_step) if expect_step
  end

  def type_password(value)
    fill_in "user[password]", with: value
    expect(find_field("user[password]").value).to eq(value)
  end

  # The native select is transparent over the flag + code display (it is what
  # receives the click), so Capybara's visibility check does not apply.
  def country_select = find("select[name='country']", visible: :all)
  def select_country(code) = country_select.find("option[value='#{code}']", visible: :all).select_option

  # Relative luminance of an element's computed text colour (0 dark … 1 light).
  def text_luminance(selector)
    js(<<~JS)
      (() => { const [r, g, b] = getComputedStyle(document.querySelector(#{selector.to_json})).color
                 .match(/\\d+(\\.\\d+)?/g).slice(0, 3).map(Number);
               return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255; })()
    JS
  end

  def use_theme(theme)
    js("localStorage.setItem('theme', #{theme.to_json})")
    visit current_path
  end

  it "signs an Egyptian number in: country +20 by default, then the password (Enter submits each step)" do
    visit new_user_session_path
    expect(page).to have_no_field(type: "password")
    expect(country_select.value).to eq("EG")
    expect(page).to have_css(".country-select__dial", text: "+20")
    find_field("phone").fill_in(with: "1012345678")
    find_field("phone").send_keys(:enter)

    settle("password")
    expect(page).to have_css(".auth-identifier__value", text: "+20 1012345678")
    expect(page).to have_no_text(I18n.t("auth.new_to_work_pulse.title"))
    expect(js("document.activeElement.name")).to eq("user[password]")
    type_password("password123")
    find_field("user[password]").send_keys(:enter)

    expect(page).to have_current_path(root_path)
  end

  it "offers only Egypt and Saudi Arabia, updates the shown code and signs a +966 number in" do
    create(:user, :phone_only, business: business, phone_number: "+966501234567")
    visit new_user_session_path
    expect(country_select.all("option", visible: :all).map(&:value)).to eq(%w[EG SA])

    select_country("SA")
    expect(page).to have_css(".country-select__dial", text: "+966")
    continue_with_phone("0501234567", expect_step: "password")
    expect(page).to have_css(".auth-identifier__value", text: "+966 501234567")
    type_password("password123")
    click_button I18n.t("auth.sign_in.submit")
    expect(page).to have_current_path(root_path)
  end

  it "switches to email, signs in by email, and switches back to the phone" do
    create(:user, business: business, email: "mona@example.com", phone_number: nil)
    visit new_user_session_path
    click_link I18n.t("auth.sign_in.continue_with_email")
    expect(page).to have_field("email", type: "email")
    expect(page).to have_no_field("phone")

    click_link I18n.t("auth.sign_in.continue_with_phone")
    expect(page).to have_field("phone")

    click_link I18n.t("auth.sign_in.continue_with_email")
    fill_in "email", with: "MONA@example.com"
    click_button I18n.t("auth.sign_in.continue")
    settle("password")
    expect(page).to have_css(".auth-identifier__value", text: "MONA@example.com")
    type_password("password123")
    click_button I18n.t("auth.sign_in.submit")
    expect(page).to have_current_path(root_path)
  end

  it "shows the password screen again after a wrong password and lets the person change the number" do
    visit new_user_session_path
    continue_with_phone("01012345678", expect_step: "password")
    type_password("wrong-password")
    click_button I18n.t("auth.sign_in.submit")

    expect(page).to have_css(".flash--alert")
    expect(page).to have_field("user[password]")
    click_link I18n.t("auth.sign_in.change_identifier")
    expect(page).to have_field("phone", with: "01012345678")
  end

  it "sends an unknown number or email to New to Work Pulse, with no password field" do
    visit new_user_session_path
    continue_with_phone("01099999999")
    expect(page).to have_text(I18n.t("auth.new_to_work_pulse.title"))
    expect(page).to have_text(I18n.t("auth.new_to_work_pulse.join.title"))
    expect(page).to have_text(I18n.t("auth.new_to_work_pulse.create.title"))
    expect(page).to have_no_field(type: "password")

    visit new_user_session_path(with: "email")
    fill_in "email", with: "nobody@example.com"
    click_button I18n.t("auth.sign_in.continue")
    expect(page).to have_text(I18n.t("auth.new_to_work_pulse.title"))
  end

  describe "layout" do
    it "is a full-height two-panel page on desktop, with the visual panel at about half the width" do
      emulate(1440, height: 900)
      visit new_user_session_path
      panel = rect(".auth-visual")
      form = rect(".auth-split__form")

      expect(panel[:height]).to be >= 900
      expect(panel[:width].to_f / viewport_width).to be_between(0.44, 0.51)
      expect(panel[:left]).to be > form[:left]
      expect(rect(".auth-visual__mark")[:width]).to be >= 160
      expect(rect(".auth-split__inner")[:width]).to be <= 420
      expect(no_horizontal_scroll?).to be(true)
    end

    it "puts the visual panel on the left in Arabic" do
      emulate(1440)
      visit new_user_session_path
      find(".lang-switcher__trigger").click
      find(".lang-switcher__option[data-locale='ar']").click
      expect(page).to have_css("html[dir='rtl']")
      expect(rect(".auth-visual")[:left]).to be < rect(".auth-split__form")[:left]
    end

    it "turns the visual panel into a compact header on mobile, without sideways scrolling" do
      emulate(390, height: 844)
      [ -> { visit new_user_session_path },
        -> { visit new_user_session_path; continue_with_phone("01012345678", expect_step: "password") },
        -> { visit new_user_session_path; continue_with_phone("01099999999", expect_step: "new-to-work-pulse") } ].each do |open_step|
        open_step.call
        expect(page).to have_css(".auth-step")
        panel = rect(".auth-visual")
        expect(panel[:top]).to eq(0)
        expect(panel[:height]).to be <= 220
        expect(rect(".auth-step")[:top]).to be > panel[:height]
        expect(rect(".auth-visual__mark")[:width]).to be <= 64
        expect(no_horizontal_scroll?).to be(true)
      end
    end
  end

  it "renders every step right to left in Arabic, keeping the phone field left to right" do
    visit new_user_session_path
    find(".lang-switcher__trigger").click
    find(".lang-switcher__option[data-locale='ar']").click
    expect(page).to have_css("html[dir='rtl'][lang='ar']")
    expect(page).to have_button(I18n.t("auth.sign_in.continue", locale: :ar))
    expect(page).to have_link(I18n.t("auth.sign_in.continue_with_email", locale: :ar))
    expect(js("getComputedStyle(document.querySelector('.phone-field')).direction")).to eq("ltr")
    expect(rect(".country-select")[:left]).to be < rect(".phone-field__input")[:left]

    fill_in "phone", with: "01012345678"
    click_button I18n.t("auth.sign_in.continue", locale: :ar)
    expect(page).to have_text(I18n.t("auth.sign_in.password_title", locale: :ar))
    expect(js("getComputedStyle(document.querySelector('.auth-card')).direction")).to eq("rtl")
    expect(js("getComputedStyle(document.querySelector('.auth-identifier__value')).direction")).to eq("ltr")

    click_link I18n.t("auth.sign_in.change_identifier", locale: :ar)
    fill_in "phone", with: "01099999999"
    click_button I18n.t("auth.sign_in.continue", locale: :ar)
    expect(page).to have_text(I18n.t("auth.new_to_work_pulse.title", locale: :ar))
  end

  it "keeps every step readable in the light and dark themes" do
    { "identifier" => -> { visit new_user_session_path },
      "password" => -> { visit new_user_session_path; continue_with_phone("01012345678", expect_step: "password") },
      "new-to-work-pulse" => -> { visit new_user_session_path; continue_with_phone("01099999999", expect_step: "new-to-work-pulse") } }.each do |step, open_step|
      open_step.call
      expect(page).to have_css("[data-auth-step='#{step}']")
      use_theme("light")
      settle(step)
      expect(page).to have_css("html:not(.dark) [data-auth-step='#{step}']")
      expect(text_luminance(".auth-card__title")).to be < 0.5
      expect(text_luminance(".auth-visual__headline")).to be > 0.8

      use_theme("dark")
      settle(step)
      expect(page).to have_css("html.dark [data-auth-step='#{step}']")
      expect(text_luminance(".auth-card__title")).to be > 0.5
      expect(text_luminance(".auth-visual__headline")).to be > 0.8
    end
  end
end
