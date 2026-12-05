require "rails_helper"

# Inventory › Products index sorting (Inventory::ProductIndexSort): an
# allow-listed ?sort= that orders the list by name, the displayed stock (same
# movements and warehouse scope as the stock column), average cost (only with
# valuation access), creation time or low stock first — always with a name, id
# tie-break, and together with search, filters, status tab and warehouse.
RSpec.describe "Inventory::Products#index — sorting", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:north)   { business.warehouses.create!(name: "North Store") }
  let!(:south)   { business.warehouses.create!(name: "South Store") }
  let!(:branch)  { create(:branch, business: business, branch_type: "sales") }

  # Stock (all warehouses / north / south), average cost, creation order:
  #   Apple   15 / 10 / 5   cost 8    created 3rd
  #   Banana   2 /  2 / 0   cost 3    created 1st   — low stock in North (level 5)
  #   Cherry   0 /  0 / 0   cost 3    created 4th   — same cost as Banana
  #   Date     0 /  0 / 0   cost 20   created 2nd   — same stock as Cherry
  let!(:apple)  { product!("Apple",  8,  3.days.ago) }
  let!(:banana) { product!("Banana", 3,  5.days.ago) }
  let!(:cherry) { product!("Cherry", 3,  1.day.ago) }
  let!(:date)   { product!("Date",   20, 4.days.ago) }

  before do
    stock!(apple, north, 10)
    stock!(apple, south, 5)
    stock!(banana, north, 2)
    ProductWarehouseSetting.create!(product: banana, warehouse: north, low_stock_level: 5, reorder_quantity: 10)
  end

  def product!(name, cost, created_at)
    business.products.create!(name: name, sku: "P-#{name.upcase}-#{SecureRandom.random_number(10**6)}", average_cost_price: cost).tap do |product|
      product.update_column(:created_at, created_at)
    end
  end

  def stock!(product, warehouse, quantity)
    InventoryMovement.create!(business: business, product: product, warehouse: warehouse, branch: branch, direction: :in,
                              reason: :opening_balance, quantity: quantity, unit_cost: product.average_cost_price,
                              occurred_on: Date.current)
  end

  def index(user = owner, **query)
    sign_in user
    get inventory_products_path(query)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def listed(doc) = doc.css(".product-cell__name").map { |a| a.text.strip }
  def sort_options(doc) = doc.css("[data-testid='products-sort'] option").map { |o| o["value"] }
  def selected_sort(doc) = doc.at_css("[data-testid='products-sort'] option[selected]")&.[]("value")

  describe "every option" do
    {
      "name_asc"        => %w[Apple Banana Cherry Date],
      "name_desc"       => %w[Date Cherry Banana Apple],
      "stock_asc"       => %w[Cherry Date Banana Apple],
      "stock_desc"      => %w[Apple Banana Cherry Date],
      "cost_asc"        => %w[Banana Cherry Apple Date],
      "cost_desc"       => %w[Date Apple Banana Cherry],
      "newest"          => %w[Cherry Apple Date Banana],
      "oldest"          => %w[Banana Date Apple Cherry],
      "low_stock_first" => %w[Banana Apple Cherry Date]
    }.each do |sort, expected|
      it "orders by #{sort}" do
        doc = index(sort: sort)
        expect(listed(doc)).to eq(expected)
        expect(selected_sort(doc)).to eq(sort)
      end
    end

    it "defaults to name A–Z" do
      doc = index
      expect(listed(doc)).to eq(%w[Apple Banana Cherry Date])
      expect(selected_sort(doc)).to eq("name_asc")
    end
  end

  it "ignores an unknown or malicious sort value" do
    [ "price; DROP TABLE products", "products.name DESC", "STOCK_DESC", "" ].each do |value|
      doc = index(sort: value)
      expect(listed(doc)).to eq(%w[Apple Banana Cherry Date]), value
      expect(selected_sort(doc)).to eq("name_asc")
    end
    expect(Product.count).to eq(4)
  end

  it "breaks ties deterministically by name, then id" do
    twin = product!("Banana", 3, 2.days.ago)
    doc = index(sort: "cost_asc")
    names = listed(doc)
    expect(names.first(3)).to eq(%w[Banana Banana Cherry])
    ids = doc.css(".product-cell__name").first(2).map { |a| a["href"][%r{/products/(\d+)}, 1].to_i }
    expect(ids).to eq([ banana.id, twin.id ].sort)
  end

  describe "stock follows the warehouse context, as the stock column does" do
    it "sorts by South's stock when South is selected" do
      doc = index(sort: "stock_desc", warehouse_id: south.id)
      expect(listed(doc)).to eq(%w[Apple Banana Cherry Date]) # Apple 5, the rest 0 (name order)
      doc = index(sort: "stock_asc", warehouse_id: south.id)
      expect(listed(doc)).to eq(%w[Banana Cherry Date Apple])
    end

    it "sorts by North's stock when North is selected" do
      doc = index(sort: "stock_asc", warehouse_id: north.id)
      expect(listed(doc)).to eq(%w[Cherry Date Banana Apple]) # 0, 0, 2, 10
    end

    it "matches the quantities the list displays" do
      doc = index(sort: "stock_desc")
      shown = listed(doc).zip(doc.css("[id^='stock_product_']").map { |cell| cell.text.squish.to_d })
      expect(shown.map(&:last)).to eq(shown.map(&:last).sort.reverse)
    end

    it "uses only the viewer's reachable warehouses" do
      viewer = user_with_stock_permissions(business, *inventory_viewer_permissions).tap { |u| assign_warehouse!(u, south) }
      doc = index(viewer, sort: "stock_asc")
      expect(listed(doc)).to eq(%w[Banana Cherry Date Apple]) # South only: Apple 5
    end
  end

  describe "average cost needs valuation access" do
    let(:catalogue_viewer) { user_with_stock_permissions(business, "view_products") }

    it "offers and applies cost sorts to viewers who see valuation" do
      doc = index(sort: "cost_desc")
      expect(sort_options(doc)).to include("cost_asc", "cost_desc")
      expect(listed(doc)).to eq(%w[Date Apple Banana Cherry])
    end

    it "neither offers nor applies them without it" do
      doc = index(catalogue_viewer, sort: "cost_desc")
      expect(sort_options(doc)).not_to include("cost_asc", "cost_desc")
      expect(listed(doc)).to eq(%w[Apple Banana Cherry Date])
      expect(selected_sort(doc)).to eq("name_asc")
    end
  end

  describe "with search, filters, tabs and chips" do
    it "sorts the searched and filtered set" do
      doc = index(sort: "stock_desc", q: "a")       # Apple, Banana, Date (not Cherry)
      expect(listed(doc)).to eq(%w[Apple Banana Date])

      doc = index(sort: "name_desc", stock_status: "out_of_stock")
      expect(listed(doc)).to eq(%w[Date Cherry])

      doc = index(sort: "cost_desc", stock_status: "in_stock", warehouse_id: north.id)
      expect(listed(doc)).to eq(%w[Apple Banana])
    end

    it "keeps the sort on the status tabs, chips and Clear filters" do
      doc = index(sort: "stock_desc", q: "a", stock_status: "in_stock")
      clear = doc.at_css("[data-testid='clear-filters']")["href"]
      expect(Rack::Utils.parse_query(URI(clear).query)).to eq("sort" => "stock_desc")

      chip_urls = doc.css("[data-testid='filter-chips'] .filter-chip__remove").map { |a| a["href"] }
      expect(chip_urls).to all(include("sort=stock_desc"))

      tab_urls = doc.css(".products-index__tabs a").map { |a| a["href"] }
      expect(tab_urls).to all(include("sort=stock_desc"))
    end

    it "never counts the sort as an applied filter" do
      doc = index(sort: "stock_desc")
      expect(doc.at_css("[data-testid='filter-panel-count']")).to be_nil
      expect(doc.at_css("[data-testid='clear-filters']")).to be_nil

      doc = index(sort: "stock_desc", brand_id: "", stock_status: "low_stock", q: "x")
      expect(doc.at_css("[data-testid='filter-panel-count']").text).to include("1")
    end
  end

  it "keeps the sort select visible outside the collapsed filters, next to search" do
    doc = index
    toolbar = doc.at_css("[data-testid='products-filters'] .filter-panel__toolbar")
    expect(toolbar.at_css("[data-testid='products-sort']")).to be_present
    expect(toolbar.at_css("input[name='q']")).to be_present
    body = doc.at_css("[data-testid='products-filters'] [data-testid='filter-panel-body']")
    expect(body).to have_attribute("hidden")
    expect(body.at_css("select[name='category_id']")).to be_present
  end
end
