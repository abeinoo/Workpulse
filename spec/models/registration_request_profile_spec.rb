require "rails_helper"

RSpec.describe RegistrationRequestProfile do
  let(:business) { registration_business }

  before { seed_job_titles(business) }

  def build(**overrides) = described_class.new(join_profile(**overrides)).tap { |p| p.business = business }

  it "applies the Employee Add Request's rules and messages" do
    profile = build(full_name: "Mona", national_id: "١٢٣", identity_card_expiry_date: "1990-01-01", date_of_birth: "1995-01-01")
    expect(profile).not_to be_valid
    expect(profile.errors.details[:full_name]).to include(error: :needs_two_parts)
    expect(profile.errors[:national_id]).to include(I18n.t("activerecord.errors.models.employee_data_request_revision.attributes.national_id.invalid_national_id"))
    expect(profile.errors.details[:identity_card_expiry_date]).to include(error: :before_birth)
    expect(described_class.human_attribute_name(:national_id)).to eq(EmployeeDataRequestRevision.human_attribute_name(:national_id))
  end

  it "normalizes Arabic-Indic digits like the employee form" do
    expect(build(national_id: "٢٩٥٠١٠١١٢٣٤٥٦٧").tap(&:valid?).national_id).to eq("29501011234567")
  end

  it "does not report the employee model's uniqueness errors to the applicant (D7)" do
    create(:user, business: create(:business), phone_number: "01001234567", identity_card_number: "29501011234567")
    expect(build).to be_valid
  end

  it "needs no hire date: the reviewer sets it at approval" do
    expect(join_profile).not_to have_key(:hire_date)
    expect(build).to be_valid
    expect(described_class::PERMITTED).not_to include(:hire_date)
  end

  it "takes no hire date from the applicant" do
    profile = build.tap { |p| p.hire_date = "2026-10-01" }
    profile.valid?
    expect(profile.errors.details[:hire_date]).to include(error: :present)
  end

  it "keeps the hire date required on a manager's Employee Add Request" do
    revision = EmployeeDataRequestRevision.new(hire_date: nil)
    revision.valid?
    expect(revision.errors.details[:hire_date]).to include(error: :blank)
  end

  it "takes an optional email, normalized and checked" do
    expect(build(email: " Mona@Example.TEST ").tap(&:valid?).email).to eq("mona@example.test")
    expect(build(email: nil)).to be_valid
    expect(build(email: "not-an-email").tap(&:valid?).errors.details[:email]).to include(hash_including(error: :invalid))
  end

  it "takes no job title from the applicant" do
    profile = build.tap { |p| p.job_title = "كوافير" }
    profile.valid?
    expect(profile.errors.details[:job_title]).to include(error: :present)
  end

  it "is immutable once created" do
    request = directory_request_for(business)
    expect { request.profile.update!(address: "Elsewhere") }.to raise_error(described_class::ImmutableProfileError)
    expect { request.profile.destroy }.to raise_error(described_class::ImmutableProfileError)
  end
end
