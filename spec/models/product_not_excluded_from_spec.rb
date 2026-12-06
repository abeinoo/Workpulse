require "rails_helper"

RSpec.describe Product, ".not_excluded_from" do
  let(:business) { create(:business) }
  let(:north)    { business.warehouses.create!(name: "North", kind: "central") }
  let(:south)    { business.warehouses.create!(name: "South", kind: "central") }
  let!(:soap)    { business.products.create!(name: "Soap", sku: "S-1", average_cost_price: 1) }
  let!(:towel)   { business.products.create!(name: "Towel", sku: "T-1", average_cost_price: 1) }

  def row!(product, warehouse, status)
    ProductWarehouseSetting.create!(product: product, warehouse: warehouse, status: status,
                                    status_changed_at: (Time.current if status == "inactive"))
  end

  it "leaves out a product Inactive (excluded) in the one warehouse given" do
    row!(soap, north, "inactive")

    expect(described_class.not_excluded_from([ north.id ])).to contain_exactly(towel)
    expect(described_class.not_excluded_from([ south.id ])).to contain_exactly(soap, towel)
  end

  it "keeps Active and Not Configured pairs" do
    row!(soap, north, "active")

    expect(described_class.not_excluded_from([ north.id ])).to contain_exactly(soap, towel)
  end

  it "leaves a product out of several warehouses only when it is excluded from all of them" do
    row!(soap, north, "inactive")
    expect(described_class.not_excluded_from([ north.id, south.id ])).to contain_exactly(soap, towel)

    row!(soap, south, "inactive")
    expect(described_class.not_excluded_from([ north.id, south.id ])).to contain_exactly(towel)
  end

  it "changes nothing for the whole business (nil) or no warehouse" do
    row!(soap, north, "inactive")

    expect(described_class.not_excluded_from(nil)).to contain_exactly(soap, towel)
    expect(described_class.not_excluded_from([])).to contain_exactly(soap, towel)
  end
end
