require "rails_helper"

# Step 1 input of the web sign-in (SEC-SIGNIN-1): Egypt / Saudi Arabia country
# codes only, the code combined with the national number, or an email.
RSpec.describe OrganizationAccess::Identity::SignInIdentifier do
  def phone(number, country: "EG") = described_class.build(mode: "phone", country: country, phone: number)

  it "offers exactly Egypt (+20, the default) and Saudi Arabia (+966)" do
    expect(described_class.countries.map { _1.slice(:code, :dial) })
      .to eq([ { code: "EG", dial: "20" }, { code: "SA", dial: "966" } ])
    expect(described_class::DEFAULT_COUNTRY).to eq("EG")
    expect(described_class.country(nil)).to eq("EG")
    expect(described_class.country("US")).to eq("EG")
  end

  it "combines the Egyptian code with the national number, with or without the trunk 0" do
    %w[01012345678 1012345678 ٠١٠١٢٣٤٥٦٧٨].push("010 1234 5678").each do |typed|
      id = phone(typed)
      expect(id.login).to eq("+201012345678"), typed
      expect(id.display).to eq("+20 1012345678")
      expect(id.candidates).to eq(%w[+201012345678 01012345678])
    end
  end

  it "recognises the selected country's code typed without + in front of a full mobile number" do
    expect(phone("201012345678").login).to eq("+201012345678")
    expect(phone("966501234567", country: "SA").login).to eq("+966501234567")
  end

  it "combines the Saudi code with the national number" do
    %w[0501234567 501234567].each do |typed|
      id = phone(typed, country: "SA")
      expect(id.login).to eq("+966501234567")
      expect(id.candidates).to eq(%w[+966501234567 0501234567])
      expect(id.country).to eq("SA")
    end
  end

  it "accepts a number typed with its own +20 / +966 / 00 prefix, whichever country is selected" do
    expect(phone("+966501234567").login).to eq("+966501234567")
    expect(phone("00966501234567").country).to eq("SA")
    expect(phone("+20 101 234 5678", country: "SA").login).to eq("+201012345678")
  end

  it "refuses any other country, unknown country codes and implausible lengths" do
    expect(phone("+447911123456")).to be_nil
    expect(phone("0044 7911 123456")).to be_nil
    expect(phone("01012345678", country: "US")).to be_nil
    expect(phone("123")).to be_nil
    expect(phone("")).to be_nil
    expect(phone("abc")).to be_nil
  end

  it "builds an email identifier, or nil for a malformed one" do
    id = described_class.build(mode: "email", email: "  Mona@Example.com ")
    expect(id.kind).to eq(:email)
    expect(id.login).to eq("Mona@Example.com")
    expect(described_class.build(mode: "email", email: "mona@")).to be_nil
  end

  it "keys throttles by identity: equivalent inputs share one key" do
    key = ->(**a) { described_class.rate_limit_key(mode: "phone", **a) }
    expect(key.call(country: "EG", phone: "01012345678")).to eq(key.call(country: "SA", phone: "+201012345678"))
    expect(described_class.rate_limit_key(mode: "email", email: "A@b.co")).to eq(described_class.rate_limit_key(mode: "email", email: "a@B.co"))
  end
end
