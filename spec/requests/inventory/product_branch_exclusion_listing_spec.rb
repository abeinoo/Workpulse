require "rails_helper"

# A product excluded from a branch's warehouse (an Inactive availability row —
# Inventory::ProductAvailabilityManager#exclude) is not part of that branch's
# product list: no status tab, count, search (name / SKU / barcode), JSON
# search or barcode lookup scoped to that warehouse returns it, and no
# parameter brings it back. Other branches, the business-wide catalogue and
# the document forms' pickers are unaffected; an explicit include restores it
# in that branch only. Product.not_excluded_from is the one rule.
RSpec.describe "Products excluded from a branch warehouse", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }

  def sales_warehouse(name)
    business.warehouses.create!(name: name, kind: "branch",
                                branch: create(:branch, business: business, name: "#{name} branch", branch_type: "sales"))
  end

  let!(:branch_a) { sales_warehouse("Branch A") }
  let!(:branch_b) { sales_warehouse("Branch B") }
  let!(:soap) do
    business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 2, average_cost_price: 2).tap do |p|
      p.product_barcodes.create!(barcode: "6291041500213", is_primary: true)
    end
  end
  let!(:towel) { business.products.create!(name: "Towel", sku: "TWL-1", initial_cost_price: 5, average_cost_price: 5) }

  def manager = Inventory::ProductAvailabilityManager.new(actor: owner)

  def exclude!(product, warehouse)
    expect(manager.exclude(product_id: product.id, warehouse_id: warehouse.id)).to be_ok
  end

  def include!(product, warehouse)
    expect(manager.include_pair(product_id: product.id, warehouse_id: warehouse.id)).to be_ok
  end

  def restricted_to(*warehouses)
    user_with_stock_permissions(business, *inventory_viewer_permissions).tap do |user|
      warehouses.each { |w| assign_warehouse!(user, w) }
    end
  end

  def listed(user, **query)
    sign_in user
    get inventory_products_path(query)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).css(".product-cell__name").map { |a| a.text.strip }
  end

  def summary_total(user, **query)
    sign_in user
    get inventory_products_path(query)
    Nokogiri::HTML(response.body).at_css("[data-testid='summary-total'] .products-summary__value").text.strip
  end

  def lookup(user, code, **query)
    sign_in user
    get inventory_barcode_lookup_path(code: code, **query)
    response
  end

  def search(user, q, **query)
    sign_in user
    get inventory_product_search_path(q: q, **query)
    response
  end

  def search_names(user, q, **query)
    res = search(user, q, **query)
    expect(res).to have_http_status(:ok)
    JSON.parse(res.body).map { |row| row["name"] }
  end

  before { exclude!(soap, branch_a) }

  describe "the Products index in the excluded branch's context" do
    it "leaves the product out of the Active, Archived and All tabs and out of the counts" do
      towel.archive!
      soap.archive! # an excluded product archived later stays excluded

      expect(listed(owner, warehouse_id: branch_a.id, status: "active")).to be_empty
      expect(listed(owner, warehouse_id: branch_a.id, status: "archived")).to eq([ "Towel" ])
      expect(listed(owner, warehouse_id: branch_a.id, status: "all")).to eq([ "Towel" ])
      expect(summary_total(owner, warehouse_id: branch_a.id, status: "all")).to eq("1")
    end

    it "never returns it by name, SKU or barcode, nor through a stock-status filter" do
      %w[Soap soap-1 6291041500213].each do |q|
        expect(listed(owner, warehouse_id: branch_a.id, q: q, status: "all")).to be_empty
      end
      expect(listed(owner, warehouse_id: branch_a.id, stock_status: "out_of_stock")).to eq([ "Towel" ])
    end

    it "scopes the page's camera scanner to the branch" do
      sign_in owner
      get inventory_products_path(warehouse_id: branch_a.id)

      url = Nokogiri::HTML(response.body).at_css("[data-controller='camera-scanner']")["data-camera-scanner-lookup-url-value"]
      expect(url).to include("warehouse_id=#{branch_a.id}")
    end
  end

  describe "other contexts" do
    it "keeps the product in another branch, with every figure" do
      expect(listed(owner, warehouse_id: branch_b.id)).to contain_exactly("Soap", "Towel")
      expect(listed(owner, warehouse_id: branch_b.id, q: "6291041500213")).to eq([ "Soap" ])
      expect(summary_total(owner, warehouse_id: branch_b.id)).to eq("2")
    end

    it "keeps the business-wide catalogue (All warehouses) unchanged" do
      expect(listed(owner)).to contain_exactly("Soap", "Towel")
    end

    it "keeps a restricted viewer's All warehouses view while another of their warehouses carries it" do
      viewer = restricted_to(branch_a, branch_b)
      expect(listed(viewer)).to contain_exactly("Soap", "Towel")

      exclude!(soap, branch_b)
      expect(listed(viewer)).to eq([ "Towel" ])
    end
  end

  describe "a viewer restricted to the excluded branch" do
    let(:viewer) { restricted_to(branch_a) }

    it "never lists it, without any warehouse parameter" do
      expect(listed(viewer, status: "all")).to eq([ "Towel" ])
      expect(listed(viewer, q: "SOAP-1", status: "all")).to be_empty
    end

    it "cannot widen the context to another branch" do
      sign_in viewer
      get inventory_products_path(warehouse_id: branch_b.id)
      expect(response).to redirect_to(root_path)
    end
  end

  describe "barcode lookup (scanner)" do
    it "does not return the product in the excluded branch and says it is not available there" do
      [ "6291041500213", "soap-1" ].each do |code|
        res = lookup(owner, code, warehouse_id: branch_a.id)
        expect(res).to have_http_status(:not_found)
        expect(JSON.parse(res.body)).to eq("error" => "not_available_in_warehouse", "warehouse" => "Branch A")
      end
    end

    it "still answers not_found for an unknown code in a branch context" do
      res = lookup(owner, "0000000000000", warehouse_id: branch_a.id)
      expect(JSON.parse(res.body)).to eq("error" => "not_found")
    end

    it "returns it in another branch and without a branch context (document forms)" do
      expect(JSON.parse(lookup(owner, "6291041500213", warehouse_id: branch_b.id).body)["id"]).to eq(soap.id)
      expect(JSON.parse(lookup(owner, "6291041500213").body)["id"]).to eq(soap.id)
    end

    it "refuses a warehouse outside the viewer's reach" do
      res = lookup(restricted_to(branch_b), "6291041500213", warehouse_id: branch_a.id)
      expect(res).to have_http_status(:forbidden)
      expect(res.body).not_to include("Soap")
    end
  end

  describe "product search (pickers / autocomplete)" do
    it "never returns it by name, SKU or barcode in the excluded branch" do
      %w[soap SOAP-1 6291041500213].each do |q|
        expect(search_names(owner, q, warehouse_id: branch_a.id)).to be_empty
      end
      expect(search_names(owner, "", warehouse_id: branch_a.id)).to eq([ "Towel" ])
      expect(search_names(owner, "soap", warehouse_id: branch_a.id, kind: "all")).to be_empty
    end

    it "returns it in another branch and without a branch context" do
      expect(search_names(owner, "soap", warehouse_id: branch_b.id)).to eq([ "Soap" ])
      expect(search_names(owner, "soap")).to eq([ "Soap" ])
    end

    it "refuses a warehouse outside the viewer's reach" do
      expect(search(restricted_to(branch_b), "soap", warehouse_id: branch_a.id)).to have_http_status(:forbidden)
    end
  end

  describe "restoring" do
    it "brings the product back in that branch only after an explicit include" do
      exclude!(soap, branch_b)
      include!(soap, branch_a)

      expect(listed(owner, warehouse_id: branch_a.id)).to contain_exactly("Soap", "Towel")
      expect(JSON.parse(lookup(owner, "6291041500213", warehouse_id: branch_a.id).body)["id"]).to eq(soap.id)
      expect(search_names(owner, "soap", warehouse_id: branch_a.id)).to eq([ "Soap" ])

      expect(listed(owner, warehouse_id: branch_b.id)).to eq([ "Towel" ])
    end
  end

  it "changes no catalogue, availability or history row" do
    expect { listed(owner, warehouse_id: branch_a.id); lookup(owner, "6291041500213", warehouse_id: branch_a.id) }
      .not_to(change { [ Product.count, ProductWarehouseSetting.pluck(:id, :status), soap.reload.attributes ] })
  end
end
