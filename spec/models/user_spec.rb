require "rails_helper"

RSpec.describe User, type: :model do
  subject(:user) { build(:user) }

  # ── Associations ──────────────────────────────────────────────────────────
  describe "associations" do
    it { is_expected.to belong_to(:business) }
    it { is_expected.to belong_to(:permission_role).optional }
    # History refuses the user's deletion (F-A5): spec/models/user_deletion_guard_spec.rb.
    it { is_expected.to have_many(:salary_profiles).dependent(:restrict_with_error) }
    it { is_expected.to have_many(:shift_assignments).dependent(:destroy) }
    it { is_expected.to have_many(:attendance_records).dependent(:restrict_with_error) }
    it { is_expected.to have_many(:employee_requests).dependent(:restrict_with_error) }
    it { is_expected.to have_many(:advances).dependent(:restrict_with_error) }
    it { is_expected.to have_many(:payroll_entries).dependent(:restrict_with_error) }
  end

  # ── Validations ───────────────────────────────────────────────────────────
  describe "validations" do
    it { is_expected.to validate_presence_of(:first_name) }
    it { is_expected.to validate_presence_of(:last_name) }

    describe "email uniqueness" do
      it "rejects a duplicate email (case-insensitive)" do
        create(:user, email: "same@example.com")
        duplicate = build(:user, email: "SAME@EXAMPLE.COM")
        expect(duplicate).not_to be_valid
        expect(duplicate.errors[:email]).to be_present
      end

      it "accepts a blank email (phone-only user)" do
        expect(build(:user, :phone_only)).to be_valid
      end

      it "rejects a malformed email" do
        expect(build(:user, email: "not-an-email")).not_to be_valid
      end
    end

    describe "phone_number uniqueness" do
      it "rejects a duplicate phone number" do
        create(:user, :with_phone, phone_number: "+966500000001")
        duplicate = build(:user, :phone_only, phone_number: "+966500000001")
        expect(duplicate).not_to be_valid
        expect(duplicate.errors[:phone_number]).to be_present
      end

      it "allows blank phone number" do
        expect(build(:user)).to be_valid
      end
    end

    describe "phone_or_email_present" do
      it "is invalid when both email and phone_number are blank" do
        user = build(:user, email: nil, phone_number: nil)
        expect(user).not_to be_valid
        expect(user.errors[:base]).to include("Phone number or email must be present")
      end

      it "is valid with only email" do
        expect(build(:user, phone_number: nil)).to be_valid
      end

      it "is valid with only phone_number" do
        expect(build(:user, :phone_only)).to be_valid
      end
    end

    describe "password" do
      it "validates minimum length when password is set" do
        expect(build(:user, password: "short", password_confirmation: "short")).not_to be_valid
      end

      it "skips password validation when password is blank" do
        user = build(:user, :unregistered)
        user.valid?
        expect(user.errors[:password]).to be_empty
      end
    end
  end

  # ── employee_code ─────────────────────────────────────────────────────────
  describe "employee_code" do
    let(:business) { create(:business) }

    it "accepts a blank employee_code" do
      expect(build(:user, business: business, employee_code: nil)).to be_valid
    end

    it "strips leading/trailing whitespace on normalization" do
      u = build(:user, business: business, employee_code: "  EMP001  ")
      u.valid?
      expect(u.employee_code).to eq("EMP001")
    end

    it "normalizes blank strings to nil" do
      u = build(:user, business: business, employee_code: "   ")
      u.valid?
      expect(u.employee_code).to be_nil
    end

    it "rejects a duplicate employee_code within the same business (case-insensitive)" do
      create(:user, business: business, employee_code: "EMP001")
      duplicate = build(:user, business: business, employee_code: "emp001")
      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:employee_code]).to be_present
    end

    it "allows the same employee_code in a different business" do
      other_business = create(:business)
      create(:user, business: business,       employee_code: "EMP001")
      user_other_biz  = build(:user, business: other_business, employee_code: "EMP001")
      expect(user_other_biz).to be_valid
    end

    it "auto-generates a code when created with a blank employee_code" do
      u = create(:user, business: business, employee_code: nil)
      expect(u.employee_code).to be_present
    end
  end

  # ── employee_code auto-generation ───────────────────────────────────────────
  describe "employee_code auto-generation" do
    def make(business, code: nil)
      create(:user, business: business, employee_code: code)
    end

    it "assigns the configured starting number to the first employee" do
      business = create(:business, employee_code_start: 500)
      expect(make(business).employee_code).to eq("500")
    end

    it "increments sequentially for subsequent employees" do
      business = create(:business, employee_code_start: 500)
      expect([ make(business), make(business), make(business) ].map(&:employee_code))
        .to eq(%w[500 501 502])
    end

    it "bases the next code on the highest existing code, not the count" do
      business = create(:business, employee_code_start: 1)
      make(business, code: "500")
      make(business, code: "501")
      make(business, code: "700")
      expect(make(business).employee_code).to eq("701")
    end

    it "ignores non-numeric legacy codes when computing the maximum" do
      business = create(:business, employee_code_start: 1)
      make(business, code: "EMP-001")
      make(business, code: "500")
      expect(make(business).employee_code).to eq("501")
    end

    it "never drops below the starting number when existing codes are lower" do
      business = create(:business, employee_code_start: 500)
      make(business, code: "100")
      expect(make(business).employee_code).to eq("500")
    end

    it "does not overwrite an explicitly provided code" do
      business = create(:business, employee_code_start: 500)
      expect(make(business, code: "9000").employee_code).to eq("9000")
      expect(make(business, code: "ABC").employee_code).to eq("ABC")
    end

    it "keeps an existing code unchanged on update" do
      business = create(:business, employee_code_start: 500)
      u = make(business)
      expect { u.update!(first_name: "Renamed") }.not_to change { u.reload.employee_code }
    end

    it "generates independently per business" do
      biz_a = create(:business, employee_code_start: 500)
      biz_b = create(:business, employee_code_start: 1000)
      expect(make(biz_a).employee_code).to eq("500")
      expect(make(biz_b).employee_code).to eq("1000")
    end

    it "acquires a per-business advisory lock while generating (race-safety)" do
      business = create(:business, employee_code_start: 1)
      conn = User.connection
      allow(conn).to receive(:execute).and_call_original
      make(business)
      expect(conn).to have_received(:execute)
        .with(a_string_matching(/pg_advisory_xact_lock\(#{User::EMPLOYEE_CODE_LOCK_NAMESPACE}, #{business.id}\)/))
    end

    it "produces unique, non-colliding codes the DB index accepts" do
      business = create(:business, employee_code_start: 1)
      codes = Array.new(5) { make(business).employee_code }
      expect(codes).to eq(%w[1 2 3 4 5])
      expect(codes.uniq).to eq(codes)
    end
  end

  # ── Identity card ─────────────────────────────────────────────────────────
  describe "identity_card_number" do
    it "accepts a blank value" do
      expect(build(:user, identity_card_number: nil)).to be_valid
    end

    it "strips whitespace and upcases on normalization" do
      u = build(:user, identity_card_number: "  a1234567  ")
      u.valid?
      expect(u.identity_card_number).to eq("A1234567")
    end

    it "rejects a value shorter than 5 characters" do
      expect(build(:user, identity_card_number: "AB1")).not_to be_valid
    end

    it "rejects a value longer than 30 characters" do
      expect(build(:user, identity_card_number: "A" * 31)).not_to be_valid
    end

    it "rejects a duplicate identity card number" do
      create(:user, identity_card_number: "UNIQUE1234")
      duplicate = build(:user, identity_card_number: "unique1234")
      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:identity_card_number]).to be_present
    end
  end

  # ── Phone normalizer ──────────────────────────────────────────────────────
  describe "phone_number normalization" do
    it "preserves the leading + and strips non-digit characters" do
      u = build(:user, :phone_only, phone_number: "+966 05 123 4567")
      u.valid?
      expect(u.phone_number).to eq("+966051234567")
    end

    it "strips non-digit characters without + prefix" do
      u = build(:user, :phone_only, phone_number: "05-123-4567")
      u.valid?
      expect(u.phone_number).to eq("051234567")
    end

    it "does nothing when phone_number is blank" do
      u = build(:user, phone_number: "")
      u.valid?
      expect(u.phone_number).to eq("")
    end
  end

  # ── Devise authentication gate ────────────────────────────────────────────
  describe "#active_for_authentication?" do
    it "returns true for an active user" do
      expect(build(:user, active: true).active_for_authentication?).to be true
    end

    it "returns false for an inactive user" do
      expect(build(:user, active: false).active_for_authentication?).to be false
    end
  end

  describe "#inactive_message" do
    it "returns :inactive for a deactivated user" do
      expect(build(:user, active: false).inactive_message).to eq(:inactive)
    end
  end

  # ── Scopes ────────────────────────────────────────────────────────────────
  describe "scopes" do
    let!(:active_user)   { create(:user) }
    let!(:inactive_user) { create(:user, :inactive) }

    describe ".active" do
      it "returns only active users" do
        expect(User.active).to include(active_user)
        expect(User.active).not_to include(inactive_user)
      end
    end

    describe ".inactive" do
      it "returns only inactive users" do
        expect(User.inactive).to include(inactive_user)
        expect(User.inactive).not_to include(active_user)
      end
    end
  end

  # ── .find_for_database_authentication ────────────────────────────────────
  describe ".find_for_database_authentication" do
    let!(:email_user) do
      create(:user, email: "ahmed@example.com", phone_number: nil)
    end
    let!(:phone_user) do
      create(:user, :phone_only, phone_number: "+966501234567")
    end

    it "finds a user by email" do
      expect(User.find_for_database_authentication(login: "ahmed@example.com")).to eq(email_user)
    end

    it "finds a user by email case-insensitively" do
      expect(User.find_for_database_authentication(login: "AHMED@EXAMPLE.COM")).to eq(email_user)
    end

    it "finds a user by phone number" do
      expect(User.find_for_database_authentication(login: "+966501234567")).to eq(phone_user)
    end

    it "strips whitespace around the login" do
      expect(User.find_for_database_authentication(login: "  ahmed@example.com  ")).to eq(email_user)
    end

    it "returns nil for an unrecognised login" do
      expect(User.find_for_database_authentication(login: "nobody@example.com")).to be_nil
    end

    it "returns nil for a blank login" do
      expect(User.find_for_database_authentication(login: "")).to be_nil
    end

    context "with an Egyptian mobile stored in national form" do
      let!(:egyptian_user) { create(:user, :phone_only, phone_number: "01012345678") }

      [ "01012345678", "+201012345678", "201012345678", "00201012345678", "+20 101 234 5678", "٠١٠١٢٣٤٥٦٧٨" ].each do |typed|
        it "finds the user when the phone is typed as #{typed.inspect}" do
          expect(User.find_for_database_authentication(login: typed)).to eq(egyptian_user)
        end
      end

      it "does not find a different Egyptian number" do
        expect(User.find_for_database_authentication(login: "+201012345679")).to be_nil
      end
    end

    it "still finds non-Egyptian numbers only in their own international forms" do
      expect(User.find_for_database_authentication(login: "00966501234567")).to eq(phone_user)
      expect(User.find_for_database_authentication(login: "0501234567")).to be_nil
    end

    it "returns nil for a login with no digits instead of matching on an empty phone" do
      expect(User.find_for_database_authentication(login: "abc")).to be_nil
    end

    context "when two accounts store the same number in different formats" do
      let!(:national) { create(:user, :phone_only, phone_number: "01112345678") }
      let!(:international) { create(:user, :phone_only, phone_number: "+201112345678") }

      it "prefers the exact stored value" do
        expect(User.find_for_database_authentication(login: "01112345678")).to eq(national)
        expect(User.find_for_database_authentication(login: "+201112345678")).to eq(international)
      end

      it "refuses to pick one for an ambiguous format" do
        expect(User.find_for_database_authentication(login: "201112345678")).to be_nil
      end
    end
  end


  # ── Instance methods ──────────────────────────────────────────────────────
  describe "#full_name" do
    it "concatenates first_name and last_name" do
      user = build(:user, first_name: "Ahmed", last_name: "Al-Zahrani")
      expect(user.full_name).to eq("Ahmed Al-Zahrani")
    end
  end

  describe "#owner?" do
    let(:business) { create(:business) }

    it "returns true when the user is the business owner" do
      owner = create(:user, :owner, business: business)
      expect(owner.owner?).to be true
    end

    it "returns false for a regular staff member" do
      staff = create(:user, business: business)
      expect(staff.owner?).to be false
    end
  end

  describe "#can?" do
    let(:business) { create(:business) }

    it "returns true for any permission when the user is the owner" do
      owner = create(:user, :owner, business: business)
      expect(owner.can?(:view_payroll)).to be true
      expect(owner.can?(:manage_employees)).to be true
    end

    it "returns false when the user has no permission role" do
      staff = create(:user, business: business)
      expect(staff.can?(:view_payroll)).to be false
    end

    it "delegates to the permission_role when present" do
      role = create(:permission_role, business: business, permissions: %w[view_payroll])
      staff = create(:user, business: business, permission_role: role)
      expect(staff.can?(:view_payroll)).to be true
      expect(staff.can?(:manage_payroll)).to be false
    end
  end

  # 2026-12-06: branch / area manager assignments were removed; branch access
  # comes only from the role's branch scopes (OrganizationAccess::BranchAccess).
  describe "#branch_access" do
    let(:business) { create(:business) }

    it "resolves the permission's branch scope on the user's role" do
      manager = create(:user, :branch_manager, business: business)
      branch  = Branch.find_by!(business: business, name: "Test Branch #{manager.id}")
      expect(manager.branch_access(:view_employees).branch_ids).to eq([ branch.id ])
    end

    it "gives a plain employee no branch" do
      expect(create(:user, business: business).branch_access(:view_employees).branch_ids).to eq([])
    end

    it "no longer offers the manager-assignment readers" do
      expect(User.new).not_to respond_to(:manages_branch?, :manages_area?, :managed_branch_ids, :area_managed_branch_ids)
    end
  end

  describe "#profile_completion_percentage" do
    let(:business) { create(:business) }

    it "returns 0 when only required fields are set" do
      user = build_stubbed(:user,
        business:                business,
        phone_number:            nil,
        email:                   nil,
        job_title:               nil,
        department:              nil,
        hire_date:               nil,
        employment_type:         nil,
        emergency_contact_name:  nil,
        emergency_contact_phone: nil,
        identity_card_number:    nil
      )
      allow(user.profile_photo).to receive(:attached?).and_return(false)
      expect(user.profile_completion_percentage).to eq(0)
    end

    it "returns 100 when all completion fields are set" do
      user = build_stubbed(:user,
        business:                business,
        phone_number:            "+966500000001",
        email:                   "full@example.com",
        job_title:               "Engineer",
        department:              Department.new(name: "Engineering", business: business),
        hire_date:               Date.new(2024, 1, 1),
        employment_type:         "full_time",
        emergency_contact_name:  "Dad",
        emergency_contact_phone: "+966500000002",
        identity_card_number:    "A12345678"
      )
      allow(user.profile_photo).to receive(:attached?).and_return(true)
      expect(user.profile_completion_percentage).to eq(100)
    end

    it "returns a percentage proportional to filled fields" do
      user = build_stubbed(:user,
        business:                business,
        phone_number:            "+966500000001",
        email:                   nil,
        job_title:               "Engineer",
        department:              nil,
        hire_date:               nil,
        employment_type:         nil,
        emergency_contact_name:  nil,
        emergency_contact_phone: nil,
        identity_card_number:    nil
      )
      allow(user.profile_photo).to receive(:attached?).and_return(false)
      # 2 of 10 filled = 20%
      expect(user.profile_completion_percentage).to eq(20)
    end

    it "returns between 0 and 100" do
      user = build_stubbed(:user, business: business)
      allow(user.profile_photo).to receive(:attached?).and_return(false)
      expect(user.profile_completion_percentage).to be_between(0, 100)
    end
  end

  describe "#profile_completion_grade" do
    let(:business) { create(:business) }

    it "returns :complete for >= 90%" do
      user = build_stubbed(:user, business: business)
      allow(user).to receive(:profile_completion_percentage).and_return(95)
      expect(user.profile_completion_grade).to eq(:complete)
    end

    it "returns :partial for 60-89%" do
      user = build_stubbed(:user, business: business)
      allow(user).to receive(:profile_completion_percentage).and_return(70)
      expect(user.profile_completion_grade).to eq(:partial)
    end

    it "returns :incomplete for < 60%" do
      user = build_stubbed(:user, business: business)
      allow(user).to receive(:profile_completion_percentage).and_return(30)
      expect(user.profile_completion_grade).to eq(:incomplete)
    end
  end

  describe "employment_type enum" do
    it "accepts valid employment types" do
      User::EMPLOYMENT_TYPES.each do |type|
        user = build_stubbed(:user, employment_type: type)
        expect(user.employment_type).to eq(type)
      end
    end

    it "allows nil employment_type" do
      user = build_stubbed(:user, employment_type: nil)
      expect(user.employment_type).to be_nil
    end
  end
end
