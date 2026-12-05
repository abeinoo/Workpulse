# Browser specs: open the shared collapsible filter panel (shared/_filter_panel)
# before using fields inside it — the panel is collapsed on every page load.
#
# Retries until the live page shows it open: right after a Turbo visit to a
# cached URL, Turbo first paints the cached snapshot (in whatever state the
# panel was left) and then swaps in the fresh, collapsed page.
module FilterPanelHelpers
  def open_filter_panel
    page.document.synchronize(Capybara.default_max_wait_time,
                              errors: [ Capybara::ExpectationNotMet, Capybara::ElementNotFound, *page.driver.invalid_element_errors ]) do
      toggle = find("[data-testid='filter-panel-toggle']", match: :first)
      toggle.click if toggle["aria-expanded"] == "false"
      raise Capybara::ExpectationNotMet, "filter panel not open" unless page.has_css?("[data-testid='filter-panel-body']", visible: true, wait: 0.5)
    end
  end
end

RSpec.configure { |config| config.include FilterPanelHelpers, type: :system }
