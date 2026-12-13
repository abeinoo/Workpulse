require "rails_helper"

RSpec.describe Payroll::AmountInput do
  it "returns an exact BigDecimal for a positive amount with at most 2 decimal places" do
    expect(described_class.parse("1234.56")).to eq(BigDecimal("1234.56"))
    expect(described_class.parse(" 0.1 ")).to eq(BigDecimal("0.1"))
    expect(described_class.parse(250)).to eq(BigDecimal("250"))
    expect(described_class.parse("9999999999.99")).to eq(BigDecimal("9999999999.99"))
    expect(described_class.parse("0.1")).to be_a(BigDecimal)
  end

  [ nil, "", "abc", "0", "-5", "10.005", "1e20", "10000000000.00", "Infinity", "NaN", [ "5" ], { a: 1 } ].each do |raw|
    it "refuses #{raw.inspect}" do
      expect(described_class.parse(raw)).to be_nil
    end
  end
end
