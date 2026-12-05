require "rails_helper"

# Shared collapsible filter panel (shared/_filter_panel) and its applied-filter
# count (ApplicationHelper#active_filter_count).
RSpec.describe ApplicationHelper, type: :helper do
  describe "#active_filter_count" do
    def count_for(query, *keys, **options)
      allow(helper).to receive(:params).and_return(ActionController::Parameters.new(query))
      helper.active_filter_count(*keys, **options)
    end

    it "counts the given keys that carry a value" do
      expect(count_for({ status: "open", branch_id: "3", from: "" }, :status, :branch_id, :from)).to eq(2)
    end

    it "ignores keys it was not given (search, page, sort, tabs)" do
      expect(count_for({ q: "soap", page: "2", sort: "name_desc", tab: "archived", status: "open" }, :status)).to eq(1)
    end

    it "does not count a value equal to the page default" do
      defaults = { from: "2026-12-01", year: 2026 }
      expect(count_for({ from: "2026-12-01", year: "2026" }, :from, :year, defaults: defaults)).to eq(0)
      expect(count_for({ from: "2026-11-01", year: "2026" }, :from, :year, defaults: defaults)).to eq(1)
    end

    it "counts a multi-value filter once, and not when every value is blank" do
      expect(count_for({ ids: [ "1", "2" ] }, :ids)).to eq(1)
      expect(count_for({ ids: [ "", "" ] }, :ids)).to eq(0)
    end
  end

  describe "shared/_filter_panel" do
    def panel(**locals)
      html = helper.render(layout: "shared/filter_panel", locals: { id: "test-filters", **locals }) { "<select name='status'></select>".html_safe }
      Nokogiri::HTML.fragment(html)
    end

    it "renders collapsed, with an accessible toggle bound to the body" do
      doc = panel(count: 0)
      toggle = doc.at_css("[data-testid='filter-panel-toggle']")
      body   = doc.at_css("[data-testid='filter-panel-body']")
      expect(toggle["aria-expanded"]).to eq("false")
      expect(toggle["aria-controls"]).to eq("test-filters")
      expect(toggle["data-action"]).to eq("collapsible#toggle")
      expect(body["id"]).to eq("test-filters")
      expect(body).to have_attribute("hidden")
      expect(body.at_css("select[name='status']")).to be_present
      expect(doc.at_css(".filter-panel")["data-collapsible-open-value"]).to eq("false")
      expect(toggle.text).to include(I18n.t("filter_panel.toggle"))
    end

    it "shows the applied-filter count only when positive, with a spoken label" do
      expect(panel(count: 0).at_css("[data-testid='filter-panel-count']")).to be_nil
      badge = panel(count: 3).at_css("[data-testid='filter-panel-count']")
      expect(badge.at_css("[aria-hidden='true']").text).to eq("3")
      expect(badge.at_css(".visually-hidden").text).to eq(I18n.t("filter_panel.active_count", count: 3))
    end

    it "keeps the toolbar (search) outside the collapsible body" do
      doc = panel(count: 0, toolbar: "<input name='q'>".html_safe)
      expect(doc.at_css(".filter-panel__toolbar input[name='q']")).to be_present
      expect(doc.at_css("[data-testid='filter-panel-body'] input[name='q']")).to be_nil
    end

    it "can render open for a filter the page cannot work without" do
      doc = panel(count: 0, open: true)
      expect(doc.at_css("[data-testid='filter-panel-body']")).not_to have_attribute("hidden")
      expect(doc.at_css("[data-testid='filter-panel-toggle']")["aria-expanded"]).to eq("true")
    end

    it "is translated in Arabic" do
      I18n.with_locale(:ar) do
        doc = panel(count: 2)
        expect(doc.at_css(".filter-panel__label").text).to eq("الفلاتر")
        expect(doc.at_css("[data-testid='filter-panel-count'] .visually-hidden").text).to eq(I18n.t("filter_panel.active_count", count: 2, locale: :ar))
      end
    end
  end
end
