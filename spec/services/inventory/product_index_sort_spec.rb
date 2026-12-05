require "rails_helper"

RSpec.describe Inventory::ProductIndexSort do
  describe ".resolve" do
    it "accepts every allow-listed key with valuation access" do
      described_class::SORTS.each do |key|
        expect(described_class.resolve(key, valuation_visible: true)).to eq(key)
      end
    end

    it "falls back to name A–Z for anything else" do
      [ nil, "", "name", "products.name DESC", "1; DROP TABLE products", [ "stock_desc" ], { a: 1 } ].each do |value|
        expect(described_class.resolve(value, valuation_visible: true)).to eq("name_asc")
      end
    end

    it "drops the cost sorts without valuation access" do
      expect(described_class.resolve("cost_asc", valuation_visible: false)).to eq("name_asc")
      expect(described_class.resolve("cost_desc", valuation_visible: false)).to eq("name_asc")
      expect(described_class.resolve("stock_desc", valuation_visible: false)).to eq("stock_desc")
    end
  end

  describe ".options" do
    it "lists the cost sorts only with valuation access" do
      expect(described_class.options(valuation_visible: true)).to include("cost_asc", "cost_desc")
      expect(described_class.options(valuation_visible: false)).not_to include("cost_asc", "cost_desc")
      expect(described_class.options(valuation_visible: false).size).to eq(described_class::SORTS.size - 2)
    end
  end

  describe "#apply" do
    let(:business) { create(:business) }

    it "never puts the requested value into SQL" do
      sql = described_class.new(described_class.resolve("x'); DROP TABLE products; --", valuation_visible: true),
                                business: business, warehouse_ids: nil, low_stock_ids: []).apply(business.products).to_sql
      expect(sql).not_to include("DROP")
      expect(sql).to include("ORDER BY products.name ASC, products.id ASC")
    end

    it "binds the low-stock ids safely" do
      sql = described_class.new("low_stock_first", business: business, warehouse_ids: nil, low_stock_ids: [ 3, 7 ])
                           .apply(business.products).to_sql
      expect(sql).to include("CASE WHEN products.id IN (3,7) THEN 0 ELSE 1 END")
    end
  end
end
