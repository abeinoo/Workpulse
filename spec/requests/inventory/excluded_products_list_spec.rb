require "rails_helper"

# "Excluded here (n)" on the Products index and the list behind it
# (Inventory::ProductsController#excluded): the products excluded from ONE
# warehouse in the viewer's Products reach, for whoever may include products
# there again (ProductWarehouseSettingPolicy#exclude?), each with Include
# again — the product card's own audited action
# (warehouse_product_availabilities#include_from_product), returning here.
RSpec.describe "Products excluded from a warehouse — list and Include again", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }

  def sales_warehouse(name)
    business.warehouses.create!(name: name, kind: "branch",
                                branch: create(:branch, business: business, name: "#{name} branch", branch_type: "sales"))
  end

  let!(:branch_a) { sales_warehouse("Branch A") }
  let!(:branch_b) { sales_warehouse("Branch B") }
  let!(:soap)     { business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 2, average_cost_price: 2) }
  let!(:towel)    { business.products.create!(name: "Towel", sku: "TWL-1", initial_cost_price: 5, average_cost_price: 5) }
  let!(:comb)     { business.products.create!(name: "Comb", sku: "CMB-1", initial_cost_price: 1, average_cost_price: 1) }

  def exclude!(product, warehouse)
    expect(Inventory::ProductAvailabilityManager.new(actor: owner).exclude(product_id: product.id, warehouse_id: warehouse.id)).to be_ok
  end

  # Signs in and settles the session with one harmless request.
  def act_as(user)
    sign_in user
    get root_path
  end

  def doc = Nokogiri::HTML(response.body)
  def link = doc.at_css("[data-testid='excluded-products-link']")
  def listed_rows = doc.css("[data-testid^='excluded-row-']").map { |row| row.at_css("a").text.strip }
  def index_names = doc.css(".product-cell__name").map { |a| a.text.strip }
  def status(product, warehouse) = ProductWarehouseSetting.find_by(product: product, warehouse: warehouse)&.status

  # View Products limited to Branch A + Manage Products' own (optional)
  # exclusion scope on Branch A — no warehouse permission at all.
  def branch_a_product_manager
    user_with_stock_permissions(business, :view_products, :manage_products).tap do |user|
      assign_warehouse!(user, branch_a)
      grant_optional_scope!(user, :manage_products, warehouses: [ branch_a ])
    end
  end

  def include_again(product, warehouse)
    post availability_inclusion_inventory_product_path(product),
         params: { warehouse_id: warehouse.id, return_to: "excluded_products" }
  end

  before do
    exclude!(soap, branch_a)
    exclude!(towel, branch_b) # another warehouse's exclusion
  end

  describe "the index link" do
    it "shows the selected warehouse's own count to a user who may include there" do
      act_as owner
      get inventory_products_path(warehouse_id: branch_a.id)
      expect(link.text.strip).to eq("Excluded here (1)")
      expect(link["href"]).to eq(excluded_inventory_products_path(warehouse_id: branch_a.id))

      exclude!(comb, branch_a)
      get inventory_products_path(warehouse_id: branch_a.id)
      expect(link.text.strip).to eq("Excluded here (2)")
    end

    it "shows it on a branch-restricted product manager's fixed branch page" do
      act_as branch_a_product_manager
      get inventory_products_path
      expect(doc.at_css("[data-testid='warehouse-context-fixed'] [data-testid='excluded-products-link']").text.strip)
        .to eq("Excluded here (1)")
    end

    it "is absent without one selected warehouse" do
      act_as owner
      get inventory_products_path
      expect(link).to be_nil
    end

    it "is absent for a viewer who may not include products in that warehouse" do
      act_as(user_with_stock_permissions(business, :view_products).tap { assign_warehouse!(_1, branch_a) })
      get inventory_products_path
      expect(response).to have_http_status(:ok)
      expect(link).to be_nil
    end

    it "is absent where manage_products' own scope is another warehouse" do
      user = user_with_stock_permissions(business, :view_products, :manage_products).tap do |u|
        assign_warehouse!(u, branch_a, branch_b)
        grant_optional_scope!(u, :manage_products, warehouses: [ branch_b ])
      end
      act_as user
      get inventory_products_path(warehouse_id: branch_a.id)
      expect(link).to be_nil
      get inventory_products_path(warehouse_id: branch_b.id)
      expect(link.text.strip).to eq("Excluded here (1)")
    end

    it "is absent for a warehouse that does not include products by default" do
      laundry = business.warehouses.create!(name: "Laundry WH", kind: "branch",
                                            branch: create(:branch, business: business, branch_type: "laundry"))
      act_as owner
      get inventory_products_path(warehouse_id: laundry.id)
      expect(response).to have_http_status(:ok)
      expect(link).to be_nil
    end

    it "is translated in Arabic" do
      owner.update!(preferred_locale: "ar")
      act_as owner
      get inventory_products_path(warehouse_id: branch_a.id)
      expect(link.text.strip).to eq("المستبعدة هنا (1)")
    end
  end

  describe "the excluded list" do
    it "lists only the products excluded from the selected warehouse" do
      other = create(:business)
      other_wh = other.warehouses.create!(name: "Foreign", kind: "central")
      foreign = other.products.create!(name: "Foreign soap", sku: "F-1", initial_cost_price: 1, average_cost_price: 1)
      Inventory::ProductAvailabilityManager.new(actor: create(:user, :owner, business: other))
                                           .exclude(product_id: foreign.id, warehouse_id: other_wh.id)

      act_as owner
      get excluded_inventory_products_path(warehouse_id: branch_a.id)
      expect(response).to have_http_status(:ok)
      expect(listed_rows).to eq([ "Soap" ])
      expect(doc.at_css("h1").text).to eq("Excluded from Branch A")
      expect(doc.at_css("[data-testid='excluded-count']").text.strip).to eq("1 product")
      expect(doc.at_css("[data-testid='include-#{soap.id}']")).to be_present
      expect(response.body).not_to include("Towel", "Foreign soap")

      get excluded_inventory_products_path(warehouse_id: branch_b.id)
      expect(listed_rows).to eq([ "Towel" ])
    end

    it "lists an archived excluded product with its badge" do
      soap.archive!
      act_as owner
      get excluded_inventory_products_path(warehouse_id: branch_a.id)
      expect(doc.at_css("[data-testid='excluded-row-#{soap.id}']").text).to include("Archived")
    end

    it "shows the empty state" do
      Inventory::ProductAvailabilityManager.new(actor: owner).include_pair(product_id: soap.id, warehouse_id: branch_a.id)
      act_as owner
      get inventory_products_path(warehouse_id: branch_a.id)
      expect(link.text.strip).to eq("Excluded here (0)")

      get excluded_inventory_products_path(warehouse_id: branch_a.id)
      expect(doc.at_css("[data-testid='excluded-empty']").text).to include("No excluded products", "Every product is available in Branch A.")
      expect(doc.at_css("table")).to be_nil
    end

    it "is translated in Arabic" do
      owner.update!(preferred_locale: "ar")
      act_as owner
      get excluded_inventory_products_path(warehouse_id: branch_a.id)
      expect(doc.at_css("h1").text).to eq("المنتجات المستبعدة من Branch A")
      expect(doc.at_css("[data-testid='include-#{soap.id}']").text.strip).to eq("إدراج مرة أخرى")
      expect(doc.at_css("[data-testid='excluded-count']").text.strip).to eq("منتج واحد")
    end

    it "takes the same number of queries whatever the number of rows" do
      act_as owner
      single = count_queries { get excluded_inventory_products_path(warehouse_id: branch_a.id) }
      exclude!(towel, branch_a)
      exclude!(comb, branch_a)
      several = count_queries { get excluded_inventory_products_path(warehouse_id: branch_a.id) }
      expect(listed_rows).to eq(%w[Comb Soap Towel])
      expect(several).to eq(single)
    end

    describe "access" do
      it "is refused to a viewer who may not include products there" do
        act_as(user_with_stock_permissions(business, :view_products).tap { assign_warehouse!(_1, branch_a) })
        get excluded_inventory_products_path(warehouse_id: branch_a.id)
        expect(response).to redirect_to(root_path)
      end

      it "refuses a warehouse outside the viewer's reach, and never lists it" do
        act_as branch_a_product_manager
        get excluded_inventory_products_path(warehouse_id: branch_b.id)
        expect(response).to redirect_to(root_path)
        expect(response.body).not_to include("Towel")
      end

      it "refuses another business's warehouse, even to an owner" do
        foreign = create(:business).warehouses.create!(name: "Foreign", kind: "central")
        act_as owner
        get excluded_inventory_products_path(warehouse_id: foreign.id)
        expect(response).to redirect_to(root_path)
      end

      it "refuses a warehouse that does not include products by default" do
        laundry = business.warehouses.create!(name: "Laundry WH", kind: "branch",
                                              branch: create(:branch, business: business, branch_type: "laundry"))
        act_as owner
        get excluded_inventory_products_path(warehouse_id: laundry.id)
        expect(response).to redirect_to(root_path)
      end

      it "opens a branch-restricted manager's own branch without a parameter" do
        act_as branch_a_product_manager
        get excluded_inventory_products_path
        expect(response).to have_http_status(:ok)
        expect(listed_rows).to eq([ "Soap" ])
      end
    end
  end

  describe "Include again" do
    it "includes the product in that warehouse only, audited, back on the list and in the product list" do
      exclude!(soap, branch_b)
      user = branch_a_product_manager
      act_as user

      expect { include_again(soap, branch_a) }.to change {
        AuditLog.where(auditable_type: "ProductWarehouseSetting", action: "availability_reactivate", actor_id: user.id).count
      }.by(1)
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(excluded_inventory_products_path(warehouse_id: branch_a.id))
      expect(status(soap, branch_a)).to eq("active")
      expect(status(soap, branch_b)).to eq("inactive")
      expect(status(towel, branch_b)).to eq("inactive")

      follow_redirect!
      expect(flash[:notice]).to eq("Soap is included in Branch A again, with its previous settings.")
      expect(doc.at_css("[data-testid='excluded-empty']")).to be_present

      get inventory_products_path
      expect(index_names).to contain_exactly("Comb", "Soap", "Towel")
      expect(link.text.strip).to eq("Excluded here (0)")
    end

    it "rejects a warehouse outside the user's exclusion scope, changing nothing" do
      exclude!(soap, branch_b)
      act_as branch_a_product_manager

      expect { include_again(soap, branch_b) }.not_to change(AuditLog, :count)
      expect(response).to have_http_status(:not_found)
      expect(status(soap, branch_b)).to eq("inactive")
    end

    it "rejects a viewer without an inclusion permission, changing nothing" do
      act_as(user_with_stock_permissions(business, :view_products).tap { assign_warehouse!(_1, branch_a) })

      expect { include_again(soap, branch_a) }.not_to change(AuditLog, :count)
      expect(response).to have_http_status(:redirect)
      expect(response).not_to redirect_to(excluded_inventory_products_path(warehouse_id: branch_a.id))
      expect(status(soap, branch_a)).to eq("inactive")
    end

    it "keeps the product page's own return targets unchanged" do
      act_as owner
      post availability_inclusion_inventory_product_path(soap), params: { warehouse_id: branch_a.id, return_to: "product_edit" }
      expect(response).to redirect_to(edit_inventory_product_path(soap, anchor: "availability"))
    end
  end
end
