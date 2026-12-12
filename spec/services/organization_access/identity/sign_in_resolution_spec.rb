require "rails_helper"

# SEC-SIGNIN-1 (docs/security/web_sign_in_identifier_branching_decision.md):
# which screen follows the typed identifier on the web sign-in.
RSpec.describe OrganizationAccess::Identity::SignInResolution do
  let(:business) { create(:business) }

  around do |example|
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rails.cache = original
  end

  # Typed text → the step-1 identifier (email, or phone with +20 / +966).
  def built(typed, country: "EG")
    builder = OrganizationAccess::Identity::SignInIdentifier
    typed.include?("@") ? builder.build(mode: "email", email: typed) : builder.build(mode: "phone", country: country, phone: typed)
  end

  def resolve(typed, ip: "10.0.0.1", country: "EG") = described_class.call(identifier: built(typed, country: country), ip: ip)
  def screen(typed, ip: "10.0.0.1", country: "EG") = resolve(typed, ip: ip, country: country).record&.screen

  describe "active account that can sign in → :password" do
    let!(:phone_user) { create(:user, :phone_only, business: business, phone_number: "01012345678") }
    let!(:email_user) { create(:user, business: business, email: "mona@example.com", phone_number: nil) }

    it "resolves a phone in any equivalent format" do
      %w[01012345678 +201012345678 201012345678 00201012345678 ٠١٠١٢٣٤٥٦٧٨].each do |format|
        expect(screen(format)).to eq(:password), format
      end
    end

    it "resolves an email case-insensitively, including an email-only account" do
      expect(screen("  MONA@Example.com ")).to eq(:password)
    end
  end

  describe "everything else → :new_to_work_pulse (one answer, no status disclosed)" do
    it "for an unknown phone and an unknown email" do
      expect(screen("01099999999")).to eq(:new_to_work_pulse)
      expect(screen("nobody@example.com")).to eq(:new_to_work_pulse)
    end

    it "for a deactivated account by phone or email" do
      create(:user, business: business, email: "gone@example.com", phone_number: "01055555555", active: false)
      expect(screen("01055555555")).to eq(:new_to_work_pulse)
      expect(screen("gone@example.com")).to eq(:new_to_work_pulse)
    end

    it "for an account still pending registration (no password)" do
      create(:user, :phone_only, :unregistered, business: business, phone_number: "01112345678")
      expect(screen("+201112345678")).to eq(:new_to_work_pulse)
    end

    it "for an ambiguous phone that matches two stored forms — never an arbitrary account" do
      create(:user, :phone_only, business: business, phone_number: "+201012345670")
      other = create(:user, :phone_only, business: create(:business), phone_number: "+201000000001")
      other.update_column(:phone_number, "201012345670")

      expect(User.find_by_phone_login("01012345670")).to be_nil
      expect(screen("01012345670")).to eq(:new_to_work_pulse)
    end
  end

  it "refuses a missing identifier (step 1 input with no valid shape) without looking anything up" do
    expect(OrganizationAccess::Identity::AccountLookup).not_to receive(:find)
    result = described_class.call(identifier: nil, ip: "10.0.0.1")
    expect(result.ok?).to be(false)
    expect(result.error).to eq(:invalid_identifier)
  end

  describe "Saudi numbers and stored formats" do
    it "finds a +966 account from the Saudi national number" do
      create(:user, :phone_only, business: business, phone_number: "+966501234567")
      result = resolve("0501234567", country: "SA")
      expect(result.record.screen).to eq(:password)
      expect(result.record.login).to eq("+966501234567")
    end

    it "finds an account stored in national 0-form through the second candidate, and Devise accepts that login" do
      user = create(:user, :phone_only, business: business, phone_number: "+966500000001")
      user.update_column(:phone_number, "0501234567")
      result = resolve("501234567", country: "SA")
      expect(result.record.screen).to eq(:password)
      expect(result.record.login).to eq("0501234567")
      expect(User.find_for_database_authentication(login: result.record.login)).to eq(user)
    end

    it "treats two accounts found by the two forms as ambiguous" do
      create(:user, :phone_only, business: business, phone_number: "+966501234567")
      other = create(:user, :phone_only, business: create(:business), phone_number: "+966500000002")
      other.update_column(:phone_number, "0501234567")
      expect(screen("0501234567", country: "SA")).to eq(:new_to_work_pulse)
    end
  end

  it "never creates or changes an account" do
    create(:user, business: business, email: "gone@example.com", active: false)
    expect { %w[gone@example.com 01099999999 new@example.com].each { resolve(_1) } }
      .not_to change { [ User.count, User.maximum(:updated_at) ] }
  end

  describe "sweep guard" do
    let!(:active) { create(:user, :phone_only, business: business, phone_number: "01012345678") }

    def sweep(count, ip: "10.0.0.1")
      count.times { |i| resolve("0109#{i.to_s.rjust(7, '0')}", ip: ip) }
    end

    it "stops disclosing for an IP after #{described_class::SWEEP_LIMIT} distinct identifiers in an hour" do
      sweep(described_class::SWEEP_LIMIT)
      expect(screen("01099999999")).to eq(:password)
      expect(screen("01012345678")).to eq(:password)
    end

    it "counts repeats once, so one branch's staff on a shared IP keep the normal answer" do
      100.times { resolve("01012345678") }
      expect(screen("01099999999")).to eq(:new_to_work_pulse)
    end

    it "is per IP and lifts after the window" do
      sweep(described_class::SWEEP_LIMIT + 1)
      expect(screen("01099999999", ip: "10.0.0.2")).to eq(:new_to_work_pulse)

      travel(described_class::SWEEP_WINDOW + 1.minute) do
        expect(screen("01099999999")).to eq(:new_to_work_pulse)
      end
    end

    it "keeps no identifier or IP in cache keys" do
      resolve("mona@example.com", ip: "10.0.0.9")
      keys = Rails.cache.instance_variable_get(:@data).keys.join(" ")
      expect(keys).not_to include("mona@example.com")
      expect(keys).not_to include("10.0.0.9")
    end
  end
end
