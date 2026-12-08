require "rails_helper"

# Native <dialog> modals are centred in the viewport. The global reset
# (`* { margin: 0 }`) removes the browser's `dialog:modal { margin: auto }`,
# which left every dialog styled only by the base `dialog` rule pinned to the
# top-left corner; the base rule restores `margin: auto`. Dialogs that position
# themselves with a class (the full-screen photo viewer) keep their own layout.
#
# Set SCREENSHOT_DIR=/some/dir to also save a screenshot per dialog/theme/width.
RSpec.describe "Native dialog centring", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :branch_manager, :owner, business: business) }
  let(:branch)   { Branch.find_by!(name: "Test Branch #{owner.id}") }

  WIDTHS = { desktop: [ 1280, 800 ], mobile: [ 375, 740 ] }.freeze

  def set_viewport(width, height)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
                                    width: width, height: height, deviceScaleFactor: 1, mobile: width < 768)
  end

  def set_theme(theme)
    page.execute_script("localStorage.setItem('theme', #{theme.to_json})")
    visit current_path
    expect(page.evaluate_script("document.documentElement.classList.contains('dark')")).to eq(theme == "dark")
  end

  def geometry(selector)
    page.evaluate_script(<<~JS)
      (() => {
        const r = document.querySelector(#{selector.to_json}).getBoundingClientRect();
        const vw = document.documentElement.clientWidth, vh = window.innerHeight;
        return { left: r.left, right: vw - r.right, top: r.top, bottom: vh - r.bottom, width: r.width, height: r.height, vw: vw, vh: vh };
      })()
    JS
  end

  def expect_centred(selector)
    g = geometry(selector)
    expect(g["left"]).to be > 0
    expect((g["left"] - g["right"]).abs).to be <= 1.5, "not horizontally centred: #{g.inspect}"
    expect(g["top"]).to be >= 0
    expect(g["bottom"]).to be >= 0
    expect((g["top"] - g["bottom"]).abs).to be <= 1.5, "not vertically centred: #{g.inspect}"
  end

  def screenshot(name)
    page.save_screenshot(File.join(ENV["SCREENSHOT_DIR"], "#{name}.png")) if ENV["SCREENSHOT_DIR"]
  end

  # Opens the dialog via its real trigger, checks it, closes it with Escape.
  def check_dialog(trigger:, dialog:, name:, theme:, size:)
    find(trigger, match: :first).click
    expect(page).to have_css("#{dialog}[open]")
    expect_centred("#{dialog}[open]")
    screenshot("dialog-#{name}-#{theme}-#{size}")
    find("#{dialog}[open]").send_keys(:escape)
    expect(page).to have_no_css("#{dialog}[open]")
  end

  %w[light dark].each do |theme|
    WIDTHS.each do |size, (width, height)|
      context "#{theme}, #{size}" do
        before { set_viewport(width, height) }

        it "centres the custody deposit dialog" do
          employee = create(:user, business: business)
          create(:custody_account, business: business, user: employee)
          sign_in owner
          visit finance_custody_accounts_path
          set_theme(theme)
          check_dialog(trigger: "[data-action='click->dialog#open']", dialog: "dialog[data-dialog-target='modal']",
                       name: "custody-deposit", theme: theme, size: size)
        end

        it "centres the branch lifecycle dialogs (deactivate + delete)" do
          sign_in owner
          visit admin_branch_path(branch)
          set_theme(theme)
          check_dialog(trigger: "[aria-controls='branch-deactivate']", dialog: "dialog#branch-deactivate",
                       name: "branch-deactivate", theme: theme, size: size)
          check_dialog(trigger: "[aria-controls='branch-delete']", dialog: "dialog#branch-delete",
                       name: "branch-delete", theme: theme, size: size)
        end

        it "centres the employee export dialog" do
          sign_in owner
          visit admin_users_path
          set_theme(theme)
          check_dialog(trigger: "[data-testid='export-employees']", dialog: "dialog#employee-export-dialog",
                       name: "employee-export", theme: theme, size: size)
        end

        it "centres the goods receipt reason dialog" do
          admin = create(:user, :super_admin, business: business)
          warehouse = business.warehouses.create!(name: "Main Warehouse")
          product = business.products.create!(name: "Hair Color", sku: "HC-1", initial_cost_price: 0, average_cost_price: 0)
          receipt = business.goods_receipts.build(warehouse: warehouse, received_on: Date.current, funding_source_kind: "supplier_credit")
          receipt.items.build(product: product, quantity: 5, unit_cost: 10)
          receipt.save!
          receipt.update_column(:approval_status, "pending_approval")

          sign_in admin
          visit inventory_goods_receipt_path(receipt)
          set_theme(theme)
          check_dialog(trigger: "[aria-controls='reject-dialog']", dialog: "dialog#reject-dialog",
                       name: "goods-receipt-reject", theme: theme, size: size)
        end

        it "keeps the full-screen photo viewer full-screen" do
          sign_in owner
          visit root_path
          set_theme(theme)
          page.execute_script(<<~JS)
            const d = document.createElement("dialog");
            d.className = "edr-viewer"; d.id = "viewer-probe";
            d.innerHTML = "<div class='edr-viewer__bar'>probe</div>";
            document.body.appendChild(d); d.showModal();
          JS
          # The viewer is sized in viewport units (100vw x 100dvh), which include
          # a classic scrollbar (e.g. Linux Chrome in CI), so measure it against
          # the window, not documentElement.clientWidth.
          r = page.evaluate_script(<<~JS)
            (() => {
              const b = document.getElementById("viewer-probe").getBoundingClientRect();
              return { left: b.left, top: b.top, width: b.width, height: b.height, iw: window.innerWidth, ih: window.innerHeight };
            })()
          JS
          expect([ r["left"], r["top"] ]).to all(be_within(1).of(0))
          expect(r["width"]).to be_within(1).of(r["iw"])
          expect(r["height"]).to be_within(1).of(r["ih"])
        end
      end
    end
  end
end
