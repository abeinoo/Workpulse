require "rails_helper"

RSpec.describe OrganizationAccess::Identity::Destination do
  let(:egypt)   { build(:business, phone_country: "EG") }
  let(:nowhere) { build(:business, phone_country: nil) }

  it "reads national-format numbers with the business phone country (D13)" do
    expect(described_class.canonical("01012345678", business: egypt)).to eq("+201012345678")
    expect(described_class.canonical("٠١٠١٢٣٤٥٦٧٨", business: egypt)).to eq("+201012345678")
  end

  it "never assumes a country when the business has none" do
    expect(described_class.canonical("01012345678", business: nowhere)).to be_nil
  end

  it "accepts international numbers without a business country" do
    expect(described_class.canonical("+201012345678", business: nowhere)).to eq("+201012345678")
    expect(described_class.canonical("00201012345678", business: nowhere)).to eq("+201012345678")
  end

  it "rejects invalid numbers" do
    expect(described_class.canonical("+20123", business: egypt)).to be_nil
    expect(described_class.canonical("", business: egypt)).to be_nil
  end

  it "lower-cases and validates emails" do
    expect(described_class.canonical(" A@Example.COM ", business: nowhere)).to eq("a@example.com")
    expect(described_class.canonical("not-an-email@", business: nowhere)).to be_nil
  end
end
