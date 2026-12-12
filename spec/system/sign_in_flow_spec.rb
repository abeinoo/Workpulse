require "rails_helper"

# Two-step sign-in in a real browser (SEC-SIGNIN-1): identifier → password for
# an active account, identifier → "New to Work Pulse" otherwise; Arabic RTL and
# the light / dark themes on every step.
RSpec.describe "Sign-in flow", type: :system do
  let(:business) { create(:business) }
  let!(:employee) { create(:user, :phone_only, business: business, phone_number: "01012345678") }

  def js(script) = page.evaluate_script(script)

  def continue_with(identifier)
    fill_in "identifier", with: identifier
    click_button I18n.t("auth.sign_in.continue")
  end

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

  it "signs an active account in: identifier, then password (Enter submits each step)" do
    visit new_user_session_path
    expect(page).to have_no_field(type: "password")
    find_field("identifier").fill_in(with: "+20 101 234 5678")
    find_field("identifier").send_keys(:enter)

    expect(page).to have_css(".auth-identifier__value", text: "+20 101 234 5678")
    expect(page).to have_no_text(I18n.t("auth.new_to_work_pulse.title"))
    expect(page.evaluate_script("document.activeElement.name")).to eq("user[password]")
    fill_in "user[password]", with: "password123"
    find_field("user[password]").send_keys(:enter)

    expect(page).to have_current_path(root_path)
  end

  it "shows the password screen again after a wrong password and lets the person change the identifier" do
    visit new_user_session_path
    continue_with("01012345678")
    fill_in "user[password]", with: "wrong-password"
    click_button I18n.t("auth.sign_in.submit")

    expect(page).to have_css(".flash--alert")
    expect(page).to have_field("user[password]")
    click_link I18n.t("auth.sign_in.change_identifier")
    expect(page).to have_field("identifier", with: "01012345678")
  end

  it "sends an unknown number to New to Work Pulse, with no password field" do
    visit new_user_session_path
    continue_with("01099999999")

    expect(page).to have_text(I18n.t("auth.new_to_work_pulse.title"))
    expect(page).to have_text(I18n.t("auth.new_to_work_pulse.join.title"))
    expect(page).to have_text(I18n.t("auth.new_to_work_pulse.create.title"))
    expect(page).to have_no_field(type: "password")
  end

  it "renders every step right to left in Arabic" do
    visit new_user_session_path
    find(".lang-switcher__trigger").click
    find(".lang-switcher__option[data-locale='ar']").click
    expect(page).to have_css("html[dir='rtl'][lang='ar']")
    expect(page).to have_button(I18n.t("auth.sign_in.continue", locale: :ar))

    fill_in "identifier", with: "01012345678"
    click_button I18n.t("auth.sign_in.continue", locale: :ar)
    expect(page).to have_text(I18n.t("auth.sign_in.password_title", locale: :ar))
    expect(js("getComputedStyle(document.querySelector('.auth-card')).direction")).to eq("rtl")
    expect(js("getComputedStyle(document.querySelector('.auth-identifier__value')).direction")).to eq("ltr")

    click_link I18n.t("auth.sign_in.change_identifier", locale: :ar)
    fill_in "identifier", with: "01099999999"
    click_button I18n.t("auth.sign_in.continue", locale: :ar)
    expect(page).to have_text(I18n.t("auth.new_to_work_pulse.title", locale: :ar))
    expect(js("getComputedStyle(document.querySelector('.auth-card')).direction")).to eq("rtl")
  end

  it "keeps every step readable in the light and dark themes" do
    { "identifier" => -> { visit new_user_session_path },
      "password" => -> { visit new_user_session_path; continue_with("01012345678") },
      "new-to-work-pulse" => -> { visit new_user_session_path; continue_with("01099999999") } }.each do |step, open_step|
      open_step.call
      expect(page).to have_css("[data-auth-step='#{step}']")
      use_theme("light")
      expect(page).to have_css("html:not(.dark) [data-auth-step='#{step}']")
      expect(text_luminance(".auth-card__title")).to be < 0.5

      use_theme("dark")
      expect(page).to have_css("html.dark [data-auth-step='#{step}']")
      expect(text_luminance(".auth-card__title")).to be > 0.5
    end
  end
end
