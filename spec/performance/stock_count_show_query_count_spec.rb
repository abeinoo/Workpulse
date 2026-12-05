require "rails_helper"

# Regression guard for the stock count show page. Its summary cards
# (StockCount#adjustment_value etc.) used to re-load the count's items and each
# product one by one, and every worksheet row's Product#barcode ran one or two
# more queries — so the page scaled with the number of counted products. It
# now loads the items association once (with products) for both, and resolves
# barcodes in one lookup; every displayed figure must stay the same.
RSpec.describe "Stock count show — query count and figures", type: :request do
  let(:business)  { create(:business) }
  let(:owner)     { create(:user, :super_admin, business: business) }
  let!(:warehouse)  { business.warehouses.create!(name: "Main") }
  let!(:warehouse2) { business.warehouses.create!(name: "Annex") }

  def add_products(count)
    start = business.products.count
    Array.new(count) do |i|
      n = start + i
      business.products.create!(name: "Product #{format('%03d', n)}", sku: "SKU-#{n}",
                                initial_cost_price: 1, average_cost_price: BigDecimal("1.25") * (n + 1)).tap do |p|
        p.product_barcodes.create!(barcode: "EXTRA-#{n}", is_primary: false) if (n % 3).zero?
        p.product_barcodes.delete_all if (n % 5) == 4 # some products have no barcode at all
      end
    end
  end

  # Mixed rows: matched, shortages, overages, and uncounted.
  def stock_count(products, warehouse: self.warehouse, status: :completed)
    count = business.stock_counts.build(warehouse: warehouse, counted_on: Date.current, created_by: owner,
                                        status: status, completed_at: Time.current)
    products.each_with_index do |p, i|
      counted = case i % 4
      when 0 then 10
      when 1 then 7
      when 2 then 13
      end
      # A physically counted row against a baseline of 10 (uncounted rows stay blank).
      count.items.build(product: p, system_quantity: 10, counted_quantity: counted,
                        quantity_source: (counted && "physical"), counted_at: (counted && Time.current),
                        baseline_at: (counted && Time.current))
    end
    count.save!
    count
  end

  # Gives each product the 10 units its count's baseline assumes.
  def receive_ten_of_each(products)
    receipt = business.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
    products.each { |p| receipt.items.build(product: p, quantity: 10, unit_cost: 1) }
    Inventory::GoodsReceiptPoster.new(receipt).call
  end

  def queries_for(path)
    get path
    count_queries { get path }
  end

  before { sign_in owner }

  it "keeps the query count flat as the number of counted products grows" do
    small = queries_for(inventory_stock_count_path(stock_count(add_products(4))))
    large = queries_for(inventory_stock_count_path(stock_count(add_products(40))))

    expect(response).to have_http_status(:ok)
    expect(large).to eq(small)
    expect(large).to be <= 30
  end

  # Counted through the real submission path, every other product's quantity
  # changed (revision 2): the latest submission (and its submitter) is
  # preloaded, so the page still does not scale with the number of products.
  it "keeps the query count flat with count history and recounts" do
    counter = user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_stock_counts, name: "Counter")
    counted = lambda do |products|
      count = business.stock_counts.build(warehouse: warehouse, counted_on: Date.current, created_by: owner)
      products.each { |p| count.items.build(product: p, system_quantity: 0) }
      count.save!
      products.each_with_index do |p, i|
        expect(submit_count(count, counter, p, 5)).to be_ok
        expect(submit_count(count, owner, p, 6)).to be_ok if i.even?                 # changed: revision 2
      end
      count
    end
    small_count = counted.(add_products(4))
    large_count = counted.(add_products(40))
    small = queries_for(inventory_stock_count_path(small_count))
    large = queries_for(inventory_stock_count_path(large_count))

    expect(response).to have_http_status(:ok)
    expect(StockCountSubmission.where(stock_count: large_count).maximum(:revision)).to eq(2)   # history kept …
    page = Nokogiri::HTML(response.body)
    first = large_count.items.min_by(&:id)
    row = page.css("tbody tr").find { |tr| tr.at_css(".pident__sku")&.text&.squish == first.product.sku }
    expect(row.css("td")[3].text.squish).to eq("6")                                     # … only the latest shown
    expect(large).to eq(small)

    # The counting worksheet (each row's revision and "Saved · by" come from
    # the preloaded history) stays flat too.
    small = queries_for(edit_inventory_stock_count_path(small_count))
    large = queries_for(edit_inventory_stock_count_path(large_count))
    expect(response).to have_http_status(:ok)
    expect(large).to eq(small)
  end

  # The sheet save and the CSV import write two rows per counted product (the
  # item UPDATE and the submission INSERT) and read nothing per product; a
  # single auto-save costs the same whatever the count's size.
  it "keeps sheet saves, CSV imports and auto-saves free of per-product reads" do
    counter = user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_stock_counts, name: "Counter")
    open_count = lambda do |products|
      count = business.stock_counts.build(warehouse: warehouse, counted_on: Date.current, created_by: owner)
      products.each { |p| count.items.build(product: p, system_quantity: 0) }
      count.save!
      count
    end
    measure = lambda do |n|
      products = add_products(n)
      count = open_count.(products)
      entries = products.map { |p| { product_id: p.id, counted_quantity: "3" } }
      sheet = count_queries { expect(Inventory::StockCountRecorder.new(stock_count_id: count.id, actor: counter, entries: entries).call).to be_ok }
      csv = "SKU,Counted Quantity\n" + products.map { |p| "#{p.sku},4" }.join("\n")
      import = count_queries { expect(Inventory::Imports::StockCountImporter.new(count.reload, csv, actor: counter).call.applied_count).to eq(n) }
      item = count.items.first
      single = count_queries { expect(submit_count(count, counter, item.product, 9, expected_revision: 2)).to be_ok }
      [ sheet, import, single ]
    end
    measure.(2)                                  # warm-up: one-time lookups (counter's role, warehouse)
    small = measure.(5)
    large = measure.(30)

    expect(large[0] - small[0]).to eq(25 * 2)   # sheet: UPDATE + INSERT per product, nothing read
    expect(large[1] - small[1]).to eq(25 * 2)   # import: the same (SKUs resolved in one query)
    expect(large[2]).to eq(small[2])            # one auto-save: flat
  end

  it "shows the same summary figures, adjustment value and rows as computed from fresh records" do
    count = stock_count(add_products(13))

    get inventory_stock_count_path(count)
    page = Nokogiri::HTML(response.body)

    fresh = StockCount.find(count.id) # nothing preloaded: the original per-record paths
    stats = page.css(".stat-card__value").map { |n| n.text.squish }
    expect(stats).to include("#{fresh.counted_products} / #{fresh.total_products} #{fresh.completion_percentage}%")
    expect(stats).to include(fresh.remaining_products.to_s, fresh.matched_count.to_s,
                             fresh.shortage_count.to_s, fresh.overage_count.to_s)
    expect(stats).to include(ActiveSupport::NumberHelper.number_to_currency(fresh.adjustment_value, unit: ""))
    expect(fresh.adjustment_value).not_to be_zero

    worksheet = page.css("table").find { |table| table.text.include?(I18n.t("inventory.stock_counts.quantity_source")) }
    rows = worksheet.css("tbody tr").map do |tr|
      cells = tr.css("td").first(5)
      # The product cell is the product identity (thumbnail, name, SKU — ProductThumbnailHelper).
      product = "#{cells.first.at_css('.pident__name').text.squish} (#{cells.first.at_css('.pident__sku').text.squish})"
      [ product, *cells.drop(1).map { |td| td.text.squish } ]
    end
    expected = fresh.items.map do |item|
      diff = item.difference.to_d
      # Plain numbers of inventory units — quantities are never labelled with
      # the product's measure (packaging removal decision, product_measure_spec).
      [ "#{item.product.name} (#{item.product.sku})", item.product.barcode.presence || "—", item.system_quantity.to_i.to_s,
        item.counted? ? item.counted_quantity.to_i.to_s : "—", item.counted? ? "#{diff.positive? ? '+' : ''}#{diff.to_i}" : "—" ]
    end
    expect(rows).to eq(expected)
    expect(expected.map(&:second)).to include("—") # covers products with no barcode
  end

  it "shows the approved count's inventory impact from its adjustment" do
    products = add_products(6)
    receive_ten_of_each(products)
    count = stock_count(products)
    approver = user_with_stock_permissions(business, *inventory_viewer_permissions, :post_stock_counts, name: "Approver")
    expect(Inventory::StockCountApprover.new(stock_count_id: count.id, actor: approver).call.ok?).to be(true)
    adjustment = count.reload.active_stock_adjustment

    get inventory_stock_count_path(count)

    expect(count).to be_approved
    expect(adjustment.net_value).not_to be_zero
    expect(response).to have_http_status(:ok)
    [ adjustment.shortage_value, adjustment.overage_value, adjustment.net_value ].each do |value|
      expect(response.body).to include(controller.view_context.format_currency(value))
    end
  end

  describe "scoping and authorization (unchanged)" do
    it "does not show another business's count" do
      other = create(:business)
      other_wh = other.warehouses.create!(name: "Theirs")
      other_count = other.stock_counts.build(warehouse: other_wh, counted_on: Date.current, status: :completed)
      other_count.items.build(product: other.products.create!(name: "X", sku: "X-1", initial_cost_price: 1, average_cost_price: 1),
                              system_quantity: 1, counted_quantity: 1)
      other_count.save!

      get inventory_stock_count_path(other_count)

      expect(response).to have_http_status(:not_found)
    end

    it "hides a count in a warehouse outside the viewer's view_inventory scope" do
      count = stock_count(add_products(2), warehouse: warehouse2)
      scoped = user_with_stock_permissions(business, *inventory_viewer_permissions, name: "Viewer", warehouses: [ warehouse ])
      sign_in scoped

      get inventory_stock_count_path(count)

      expect(response).to have_http_status(:not_found)
    end

    it "refuses a user without inventory permissions" do
      count = stock_count(add_products(2))
      sign_in create(:user, business: business)

      get inventory_stock_count_path(count)

      expect(response).to have_http_status(:redirect)
      expect(response.body).not_to include(count.count_number)
    end
  end
end
