require "rails_helper"

RSpec.describe EmployeeRequest, type: :model do
  describe "associations" do
    it { is_expected.to belong_to(:user) }
    it { is_expected.to belong_to(:reviewed_by).class_name("User").optional }
    it { is_expected.to have_one(:advance).dependent(:destroy) }
  end

  describe ".sorted_for_review" do
    let(:business) { create(:business) }
    let(:user)     { create(:user, business: business) }

    it "orders pending → approved → rejected → other, newest first within each group" do
      old_pending = create(:employee_request, :late_permission, user: user, status: :pending, created_at: 3.days.ago)
      new_pending = create(:employee_request, :late_permission, user: user, status: :pending, created_at: 1.hour.ago)
      approved    = create(:employee_request, :early_leave,     user: user, status: :approved)
      rejected    = create(:employee_request, :early_leave,     user: user, status: :rejected)
      paid        = create(:employee_request, :salary_advance,  user: user, status: :paid)

      ordered = EmployeeRequest.where(user: user).sorted_for_review.to_a

      expect(ordered).to eq([ new_pending, old_pending, approved, rejected, paid ])
    end
  end

  describe "index filter scopes" do
    let(:business) { create(:business) }
    let(:user)     { create(:user, business: business) }

    describe ".with_status" do
      it "filters by status and is a no-op when blank" do
        pending  = create(:employee_request, :late_permission, user: user, status: :pending)
        approved = create(:employee_request, :early_leave, user: user, status: :approved)

        expect(EmployeeRequest.with_status("pending")).to contain_exactly(pending)
        expect(EmployeeRequest.with_status("")).to contain_exactly(pending, approved)
      end
    end

    describe ".for_user" do
      it "filters by user_id and is a no-op when blank" do
        other = create(:user, business: business)
        mine  = create(:employee_request, :late_permission, user: user)
        create(:employee_request, :late_permission, user: other)

        expect(EmployeeRequest.for_user(user.id)).to contain_exactly(mine)
        expect(EmployeeRequest.for_user(nil).count).to eq(2)
      end
    end

    describe ".requested_on_or_after / .requested_on_or_before" do
      it "filters by the requested_for_date range" do
        early = create(:employee_request, :late_permission, user: user, requested_for_date: Date.new(2026, 6, 1))
        late  = create(:employee_request, :early_leave,     user: user, requested_for_date: Date.new(2026, 6, 20))

        expect(EmployeeRequest.requested_on_or_after(Date.new(2026, 6, 10))).to contain_exactly(late)
        expect(EmployeeRequest.requested_on_or_before(Date.new(2026, 6, 10))).to contain_exactly(early)
      end
    end

    describe ".for_branch" do
      it "filters to employees currently assigned to the branch" do
        branch   = create(:branch, business: business)
        assigned = create(:user, business: business)
        create(:shift_assignment, user: assigned, branch: branch,
               shift: create(:shift, :fixed_time, business: business))

        in_branch  = create(:employee_request, :late_permission, user: assigned)
        out_branch = create(:employee_request, :late_permission, user: user)

        result = EmployeeRequest.for_branch(branch.id)
        expect(result).to include(in_branch)
        expect(result).not_to include(out_branch)
      end
    end
  end

  describe "validations" do
    subject { build(:employee_request) }

    it { is_expected.to validate_presence_of(:request_type) }
    it { is_expected.to validate_presence_of(:requested_for_date) }
    it { is_expected.to validate_presence_of(:reason) }

    context "salary_advance requires amount" do
      it "is invalid without amount" do
        req = build(:employee_request, :salary_advance, amount: nil)
        expect(req).not_to be_valid
        expect(req.errors[:amount]).to be_present
      end

      it "is invalid with non-positive amount" do
        req = build(:employee_request, :salary_advance, amount: 0)
        expect(req).not_to be_valid
      end

      it "is valid with a positive amount" do
        expect(build(:employee_request, :salary_advance)).to be_valid
      end
    end

    context "non-salary_advance does not require amount" do
      it "is valid without amount" do
        expect(build(:employee_request, :late_permission)).to be_valid
      end
    end
  end

  # Legacy corrections (correction type + one proposed punch): stored requests
  # keep their rules; they are saved in the legacy context (no creation rules).
  describe "legacy punch_correction validations" do
    def legacy(**attrs) = build(:employee_request, :punch_correction, **attrs)

    it "is valid with all required fields" do
      expect(legacy.valid?(:legacy_punch_correction)).to be(true)
      expect(legacy).to be_legacy_punch_correction
    end

    %i[correction_type proposed_time requested_for_date].each do |attr|
      it "is invalid without #{attr}" do
        req = legacy(attr => nil)
        expect(req.valid?(:legacy_punch_correction)).to be(false)
        expect(req.errors[attr]).to be_present
      end
    end

    it "is invalid without reason (shown as Notes)" do
      req = legacy(reason: nil)
      expect(req.valid?(:legacy_punch_correction)).to be(false)
      expect(req.errors.full_messages).to include("Notes can't be blank")
      expect(I18n.with_locale(:ar) { req.valid?(:legacy_punch_correction); req.errors.full_messages }).to include("ملاحظات مطلوبة")
    end

    it "keeps the Reason wording for other request types" do
      req = build(:employee_request, :late_permission, reason: nil)
      req.validate
      expect(req.errors.full_messages).to include("Reason can't be blank")
    end

    it "accepts all four correction_type values and requires no duration or amount" do
      EmployeeRequest::CORRECTION_TYPES.each do |ct|
        expect(legacy(correction_type: ct, duration_minutes: nil, amount: nil).valid?(:legacy_punch_correction)).to be(true)
      end
    end

    it "stays legacy after saving and on later updates" do
      req = create(:employee_request, :punch_correction)
      expect(req.update(status: "rejected", reviewed_at: Time.current)).to be(true)
      expect(req.reload).to have_attributes(legacy_punch_correction?: true, punch_edit?: false, correction_type: "missing_check_out")
    end
  end

  # A fingerprint correction as submitted today: the work date's times,
  # compared with the record read on the server at submission.
  describe "punch edit (no correction type)" do
    let(:business)  { create(:business, timezone: "Asia/Riyadh") }
    let(:employee)  { create(:user, business: business) }
    let(:work_date) { Date.new(2026, 12, 1) }
    let(:tz)        { business.timezone_object }

    def at(day, hour, min = 0) = tz.local(2026, 12, day, hour, min)

    def record(check_in: at(1, 9, 15), check_out: at(1, 18, 10))
      create(:attendance_record, user: employee, date: work_date, work_date: work_date,
                                 check_in_at: check_in, check_out_at: check_out)
    end

    def edit_request(check_in, check_out, **attrs)
      build(:employee_request, :punch_edit, user: employee, requested_for_date: work_date,
                                            requested_check_in_time: check_in, requested_check_out_time: check_out, **attrs)
    end

    def changes_of(req) = req.tap(&:validate).punch_edit.changes

    describe "the submission snapshot (server-side, never client values)" do
      it "captures the work date's record and clears what only legacy requests carry" do
        rec = record
        req = edit_request("09:00", "18:10", correction_type: "missing_check_in", proposed_time: "07:00")
        req.validate
        expect(req).to have_attributes(submitted_record_found: true, submitted_attendance_record_id: rec.id,
                                       submitted_check_in_at: at(1, 9, 15), submitted_check_out_at: at(1, 18, 10),
                                       correction_type: nil, proposed_time: nil, proposed_date: nil, punch_edit?: true)
      end

      it "ignores submitted original values" do
        record
        req = edit_request("09:00", "18:10", submitted_check_in_at: at(1, 7), submitted_record_found: false)
        req.validate
        expect(req).to have_attributes(submitted_check_in_at: at(1, 9, 15), submitted_record_found: true)
      end

      it "reads only the employee's record for the work date" do
        create(:attendance_record, user: create(:user, business: business), date: work_date, work_date: work_date,
                                   check_in_at: at(1, 8))
        create(:attendance_record, user: employee, date: work_date + 1, work_date: work_date + 1, check_in_at: at(2, 8))
        req = edit_request("09:00", nil)
        req.validate
        expect(req).to have_attributes(submitted_record_found: false, submitted_check_in_at: nil)
      end
    end

    describe "which punches change" do
      before { record }

      it "only the attendance" do
        expect(changes_of(edit_request("09:00", "18:10"))).to eq(check_in: at(1, 9))
      end

      it "only the departure" do
        expect(changes_of(edit_request("09:15", "18:30"))).to eq(check_out: at(1, 18, 30))
      end

      it "both" do
        expect(changes_of(edit_request("09:00", "18:30"))).to eq(check_in: at(1, 9), check_out: at(1, 18, 30))
      end

      it "a blank time keeps the punch (a punch is never removed)" do
        expect(changes_of(edit_request("09:00", ""))).to eq(check_in: at(1, 9))
      end

      it "an unchanged punch keeps its exact moment (seconds included)" do
        record_with_seconds = AttendanceRecord.last
        record_with_seconds.update_columns(check_in_at: at(1, 9, 15) + 37.seconds)
        req = edit_request("09:15", "18:30")
        expect(changes_of(req).keys).to eq([ :check_out ])
        expect(req.punch_edit.final_at(:check_in)).to eq(at(1, 9, 15) + 37.seconds)
      end

      it "refuses a request that changes nothing" do
        req = edit_request("09:15", "18:10")
        expect(req).not_to be_valid
        expect(req.errors[:base]).to include(I18n.t("requests.errors.no_punch_change"))
      end

      it "adds a missing departure" do
        AttendanceRecord.last.update_columns(check_out_at: nil)
        expect(changes_of(edit_request("09:15", "18:00"))).to eq(check_out: at(1, 18))
      end

      it "requires notes" do
        req = edit_request("09:00", "18:10", reason: "")
        expect(req).not_to be_valid
        expect(req.errors.details[:notes]).to include(error: :blank)
      end
    end

    describe "overnight shifts" do
      it "a changed departure earlier than the existing attendance is the next day" do
        record(check_in: at(1, 19, 5), check_out: nil)
        expect(changes_of(edit_request("19:05", "03:00"))).to eq(check_out: at(2, 3))
      end

      it "both changed: the departure follows the new attendance" do
        record(check_in: at(1, 8), check_out: at(1, 16))
        expect(changes_of(edit_request("22:00", "04:00"))).to eq(check_in: at(1, 22), check_out: at(2, 4))
      end

      it "only the attendance changed: the existing departure keeps its date and time" do
        record(check_in: at(1, 20), check_out: at(2, 3))
        req = edit_request("19:00", "03:00")
        expect(changes_of(req)).to eq(check_in: at(1, 19))
        expect(req.punch_edit.final_at(:check_out)).to eq(at(2, 3))
      end

      it "crosses month and year boundaries" do
        req = build(:employee_request, :punch_edit, user: employee, requested_for_date: Date.new(2026, 12, 31),
                                                    requested_check_in_time: "21:00", requested_check_out_time: "05:00")
        expect(changes_of(req)[:check_out]).to eq(tz.local(2027, 1, 1, 5))
      end

      it "refuses equal attendance and departure times" do
        record
        req = edit_request("09:00", "09:00")
        expect(req).not_to be_valid
        expect(req.errors[:requested_check_out_time]).to include(I18n.t("requests.errors.departure_equals_attendance"))
      end

      it "refuses a new attendance after the existing departure (no auto-shift)" do
        record(check_in: at(1, 9), check_out: at(1, 17))
        req = edit_request("18:00", "17:00")
        expect(req).not_to be_valid
        expect(req.errors[:base]).to include(I18n.t("requests.errors.check_out_not_after_check_in"))
      end
    end

    describe "no attendance record for the work date" do
      it "is valid with an attendance time (a new record on approval)" do
        req = edit_request("09:00", "17:00")
        expect(req).to be_valid
        expect(req.punch_edit).to have_attributes(creates_record?: true, changes: { check_in: at(1, 9), check_out: at(1, 17) })
      end

      it "requires an attendance time (Arabic message), never inventing one" do
        req = edit_request(nil, "17:00")
        expect(req).not_to be_valid
        expect(I18n.with_locale(:ar) { req.validate; req.errors.full_messages })
          .to include("وقت الحضور #{I18n.t('requests.errors.check_in_required_for_new_record', locale: :ar)}")
      end

      it "a date with only a soft-deleted record reads as no record (a new one on approval; the deleted one is history)" do
        deleted = record
        deleted.update_columns(deleted_at: Time.current)
        req = edit_request("09:00", "17:00")
        expect(req).to be_valid
        expect(req).to have_attributes(submitted_record_found: false, submitted_attendance_record_id: nil,
                                       submitted_check_in_at: nil)
        expect(req.punch_edit).to have_attributes(creates_record?: true, changes: { check_in: at(1, 9), check_out: at(1, 17) })
      end
    end

    it "a reviewer's time set back to the original is no longer a correction" do
      record
      req = edit_request("09:00", "18:30")
      req.save!
      expect(req.punch_edit(check_in_time: "09:15", check_out_time: "18:30").changes).to eq(check_out: at(1, 18, 30))
      expect(req.punch_edit(check_in_time: "09:15", check_out_time: "18:10").error).to eq(:no_change)
    end
  end

  describe "affects_payroll derivation" do
    it "is false for salary_advance" do
      req = create(:employee_request, :salary_advance)
      expect(req.affects_payroll).to be false
    end

    it "is true for late_permission" do
      req = create(:employee_request, :late_permission)
      expect(req.affects_payroll).to be true
    end

    it "is true for early_leave" do
      req = create(:employee_request, :early_leave)
      expect(req.affects_payroll).to be true
    end

    it "is false for punch_correction" do
      req = create(:employee_request, :punch_correction)
      expect(req.affects_payroll).to be false
    end
  end

  describe "shift type compatibility" do
    let(:business) { create(:business) }
    let(:user)     { create(:user, business: business) }
    let(:date)     { Date.current + 1.day }

    context "employee on a fixed_time shift" do
      before do
        shift = create(:shift, :fixed_time, business: business)
        create(:shift_assignment, user: user, shift: shift, effective_from: 1.month.ago.to_date)
      end

      it "allows late_permission requests" do
        req = build(:employee_request, :late_permission, user: user, requested_for_date: date)
        expect(req).to be_valid
      end

      it "allows early_leave requests" do
        req = build(:employee_request, :early_leave, user: user, requested_for_date: date)
        expect(req).to be_valid
      end
    end

    context "employee on an hour_based shift" do
      before do
        shift = create(:shift, :hour_based, business: business)
        create(:shift_assignment, user: user, shift: shift, effective_from: 1.month.ago.to_date)
      end

      it "rejects late_permission requests" do
        req = build(:employee_request, :late_permission, user: user, requested_for_date: date)
        expect(req).not_to be_valid
        expect(req.errors[:request_type]).to be_present
      end

      it "still allows early_leave requests" do
        req = build(:employee_request, :early_leave, user: user, requested_for_date: date)
        expect(req).to be_valid
      end

      it "still allows salary_advance requests" do
        req = build(:employee_request, :salary_advance, user: user, requested_for_date: date)
        expect(req).to be_valid
      end
    end

    context "employee with no active shift assignment" do
      it "does not block any request type" do
        req = build(:employee_request, :late_permission, user: user, requested_for_date: date)
        expect(req).to be_valid
      end
    end
  end

  describe ".approved_minutes" do
    let(:business) { create(:business) }
    let(:user)     { create(:user, business: business) }
    let(:date)     { Date.current + 1.day }

    it "returns duration_minutes for an approved late_permission" do
      create(:employee_request, :late_permission, :approved,
             user: user, requested_for_date: date, duration_minutes: 45)
      expect(EmployeeRequest.approved_minutes(user: user, date: date, type: "late_permission")).to eq(45)
    end

    it "returns 0 for a pending request" do
      create(:employee_request, :late_permission,
             user: user, requested_for_date: date, duration_minutes: 30)
      expect(EmployeeRequest.approved_minutes(user: user, date: date, type: "late_permission")).to eq(0)
    end

    it "returns 0 when the date does not match" do
      create(:employee_request, :late_permission, :approved,
             user: user, requested_for_date: date, duration_minutes: 30)
      expect(EmployeeRequest.approved_minutes(user: user, date: date + 1.day, type: "late_permission")).to eq(0)
    end

    it "returns 0 for salary_advance (affects_payroll is false)" do
      create(:employee_request, :salary_advance, :approved,
             user: user, requested_for_date: date)
      expect(EmployeeRequest.approved_minutes(user: user, date: date, type: "salary_advance")).to eq(0)
    end

    it "returns duration_minutes for an approved early_leave request" do
      create(:employee_request, :early_leave, :approved,
             user: user, requested_for_date: date, duration_minutes: 60)
      expect(EmployeeRequest.approved_minutes(user: user, date: date, type: "early_leave")).to eq(60)
    end
  end

  describe "monthly permission limit" do
    let(:business) { create(:business) }
    let(:user)     { create(:user, business: business) }
    let(:branch)   { create(:branch, business: business) }
    let(:date)     { Date.current.beginning_of_month + 5.days }
    let(:shift)    { create(:shift, :fixed_time, business: business,
                            max_late_permission_minutes: 120,
                            max_early_leave_permission_minutes: 60) }

    before do
      create(:shift_assignment, user: user, shift: shift, branch: branch,
             effective_from: date.beginning_of_month, effective_to: nil)
    end

    it "is valid when duration is within the shift's monthly limit" do
      req = build(:employee_request, :late_permission, user: user,
                  requested_for_date: date, duration_minutes: 60)
      expect(req).to be_valid
    end

    it "is invalid when duration exceeds the shift's remaining monthly limit" do
      create(:employee_request, :late_permission, :approved, user: user,
             requested_for_date: date, duration_minutes: 100)
      req = build(:employee_request, :late_permission, user: user,
                  requested_for_date: date + 1.day, duration_minutes: 30)
      expect(req).not_to be_valid
      expect(req.errors[:duration_minutes]).to be_present
    end

    it "is valid when the shift has no limit configured (nil)" do
      shift.update!(max_late_permission_minutes: nil)
      req = build(:employee_request, :late_permission, user: user,
                  requested_for_date: date, duration_minutes: 9999)
      expect(req).to be_valid
    end

    context "business-level fallback when shift has no limit" do
      before { shift.update!(max_late_permission_minutes: nil) }

      it "enforces the business limit when the shift limit is nil" do
        business.update!(max_late_permission_minutes: 30)
        req = build(:employee_request, :late_permission, user: user,
                    requested_for_date: date, duration_minutes: 50)
        expect(req).not_to be_valid
        expect(req.errors[:duration_minutes]).to be_present
      end

      it "skips enforcement when both shift and business limits are nil" do
        business.update!(max_late_permission_minutes: nil)
        req = build(:employee_request, :late_permission, user: user,
                    requested_for_date: date, duration_minutes: 9999)
        expect(req).to be_valid
      end
    end

    context "employee without a shift assignment" do
      before { ShiftAssignment.where(user: user).delete_all }

      it "falls back to the business limit when no shift is assigned" do
        business.update!(max_late_permission_minutes: 30)
        req = build(:employee_request, :late_permission, user: user,
                    requested_for_date: date, duration_minutes: 50)
        expect(req).not_to be_valid
      end

      it "is valid when neither shift nor business has a limit" do
        req = build(:employee_request, :late_permission, user: user,
                    requested_for_date: date, duration_minutes: 9999)
        expect(req).to be_valid
      end
    end
  end

  describe "within_advance_limit" do
    context "monthly employee" do
      # Monthly employees are entitled to their full base_amount regardless of
      # worked days: 50% of 4_000 = 2_000 available.
      let(:business) { create(:business, max_salary_advance_percentage: 50, working_days_per_month: 10) }
      let(:user)     { create(:user, business: business) }
      let(:branch)   { create(:branch, business: business) }

      before { create(:salary_profile, :monthly, user: user, base_amount: 4_000) }

      it "is valid when amount is within the available limit" do
        req = build(:employee_request, :salary_advance, user: user, amount: 1_000)
        expect(req).to be_valid
      end

      it "is valid when amount exactly equals the available limit" do
        req = build(:employee_request, :salary_advance, user: user, amount: 2_000)
        expect(req).to be_valid
      end

      it "is invalid when amount exceeds the available limit" do
        req = build(:employee_request, :salary_advance, user: user, amount: 2_500)
        expect(req).not_to be_valid
        expect(req.errors[:amount]).to be_present
      end

      it "does not require any worked days to be available" do
        # No attendance records created at all this cycle.
        req = build(:employee_request, :salary_advance, user: user, amount: 1_000)
        expect(req).to be_valid
      end

      it "is valid when business has no advance percentage configured" do
        business.update!(max_salary_advance_percentage: nil)
        req = build(:employee_request, :salary_advance, user: user, amount: 99_999)
        expect(req).to be_valid
      end

      it "is invalid with a clear error when user has no salary profile" do
        SalaryProfile.where(user: user).delete_all
        req = build(:employee_request, :salary_advance, user: user, amount: 100)
        expect(req).not_to be_valid
        expect(req.errors[:amount]).to be_present
      end

      it "makes the full salary available at a 100% limit" do
        business.update!(max_salary_advance_percentage: 100)
        req = build(:employee_request, :salary_advance, user: user, amount: 4_000)
        expect(req).to be_valid
      end

      it "allows no advance at all at a 0% limit" do
        business.update!(max_salary_advance_percentage: 0.01)
        req = build(:employee_request, :salary_advance, user: user, amount: 1)
        expect(req).not_to be_valid
      end

      it "deducts outstanding advances before checking limit" do
        existing = create(:employee_request, :salary_advance, :approved, user: user, amount: 1_500)
        create(:advance, user: user, remaining_amount: 1_500, employee_request: existing)
        existing.update!(status: "paid")
        # max = 2_000; outstanding = 1_500; available = 500 → 600 should fail
        req = build(:employee_request, :salary_advance, user: user, amount: 600)
        expect(req).not_to be_valid
        expect(req.errors[:amount]).to be_present

        # ...but the remaining 500 should still be requestable.
        req2 = build(:employee_request, :salary_advance, user: user, amount: 500)
        expect(req2).to be_valid
      end
    end

    context "daily employee" do
      # 500 EGP/day rate, complete days on the 1st–10th of the month, 50% limit.
      # The calculator counts complete days from the 1st up to TODAY, so the clock
      # is pinned (BUG-038: unpinned, the 1st–9th of every month saw fewer days).
      # On the 14th all ten days count → 2_500 available.
      let(:today) { Date.new(2026, 9, 14) }
      around { |example| travel_to(Time.zone.local(today.year, today.month, today.day, 12, 0, 0)) { example.run } }

      let(:business) { create(:business, max_salary_advance_percentage: 50) }
      let(:user)     { create(:user, business: business) }
      let(:branch)   { create(:branch, business: business) }

      before do
        create(:salary_profile, :daily, user: user, base_amount: 500)
        assignment = create(:shift_assignment, user: user, branch: branch,
                            shift: create(:shift, :fixed_time, business: business),
                            effective_from: 1.year.ago.to_date)
        10.times do |i|
          date = Date.current.beginning_of_month + i.days
          create(:attendance_record, :checked_out, user: user, branch: branch,
                 shift_assignment: assignment, date: date, work_date: date)
        end
      end

      it "is valid when amount is within the available limit" do
        req = build(:employee_request, :salary_advance, user: user, amount: 2_500)
        expect(req).to be_valid
      end

      it "is invalid when amount exceeds the available limit" do
        req = build(:employee_request, :salary_advance, user: user, amount: 2_501)
        expect(req).not_to be_valid
        expect(req.errors[:amount]).to be_present
      end

      context "on the last day of the month" do
        let(:today) { Date.new(2026, 9, 30) }

        it "still counts the same ten days" do
          expect(build(:employee_request, :salary_advance, user: user, amount: 2_500)).to be_valid
          expect(build(:employee_request, :salary_advance, user: user, amount: 2_501)).not_to be_valid
        end
      end

      context "early in the month, before most of those days" do
        let(:today) { Date.new(2026, 9, 3) }

        it "counts only the days up to today (1st–3rd → 750 available)" do
          expect(build(:employee_request, :salary_advance, user: user, amount: 750)).to be_valid
          expect(build(:employee_request, :salary_advance, user: user, amount: 751)).not_to be_valid
        end
      end
    end
  end

  describe "scopes" do
    let(:business)        { create(:business) }
    let(:branch)          { create(:branch, business: business) }
    let(:branch_employee) { create(:user, business: business) }
    let!(:pending)  { create(:employee_request, user: branch_employee) }
    let!(:approved) { create(:employee_request, :approved, user: branch_employee) }
    let!(:other)    { create(:employee_request) }

    let(:shift) { create(:shift, :fixed_time, business: business) }
    before { create(:shift_assignment, user: branch_employee, branch: branch, shift: shift) }

    describe ".pending_for_branch" do
      it "returns pending requests for employees assigned to the branch (shift-driven)" do
        result = EmployeeRequest.pending_for_branch([branch.id])
        expect(result).to include(pending)
        expect(result).not_to include(approved, other)
      end
    end

    describe ".for_business" do
      it "returns requests whose user belongs to the business" do
        result = EmployeeRequest.for_business(business)
        expect(result).to include(pending, approved)
        expect(result).not_to include(other)
      end
    end
  end

  describe "#reviewer_time_changes" do
    def punch(type, proposed:, approved:, reviewed: true)
      build(:employee_request, :punch_correction, correction_type: type,
            proposed_time: proposed, approved_time: approved,
            reviewed_at: (Time.current if reviewed))
    end

    it "is empty when the reviewer approved the proposed time as-is" do
      expect(punch("wrong_check_in_time", proposed: "15:10", approved: "15:10").reviewer_time_changes).to be_empty
      expect(punch("wrong_check_in_time", proposed: "15:10", approved: "15:10:00").reviewer_time_changes).to be_empty
    end

    it "is empty for legacy approvals with no approved_time" do
      expect(punch("missing_check_out", proposed: "17:00", approved: nil).reviewer_time_changes).to be_empty
    end

    it "is empty before review" do
      expect(punch("wrong_check_in_time", proposed: "15:10", approved: "02:07", reviewed: false).reviewer_time_changes).to be_empty
    end

    it "reports a check-in change with the original proposed and reviewed values" do
      change = punch("wrong_check_in_time", proposed: "15:10", approved: "02:07").reviewer_time_changes.sole
      expect(change).to have_attributes(field: :check_in, proposed: "15:10", approved: "02:07", date_changed?: false)
    end

    it "reports a check-out change" do
      change = punch("missing_check_out", proposed: "14:05", approved: "18:30").reviewer_time_changes.sole
      expect(change).to have_attributes(field: :check_out, proposed: "14:05", approved: "18:30", date_changed?: false)
    end

    it "reports a date-only change with the proposal preserved" do
      req = punch("missing_check_out", proposed: "01:30", approved: nil)
      req.assign_attributes(proposed_date: Date.new(2026, 9, 13),
                            approved_punch_at: ActiveSupport::TimeZone["Asia/Riyadh"].local(2026, 9, 14, 1, 30))
      change = req.reviewer_time_changes.sole
      expect(change).to have_attributes(proposed_date: Date.new(2026, 9, 13), approved_date: Date.new(2026, 9, 14),
                                        proposed: "01:30", approved: "01:30",
                                        date_changed?: true, time_changed?: false)
    end

    it "is empty when the reviewer kept both the proposed date and time" do
      req = punch("missing_check_out", proposed: "01:30", approved: "01:30")
      req.assign_attributes(proposed_date: Date.new(2026, 9, 14),
                            approved_punch_at: ActiveSupport::TimeZone["Asia/Riyadh"].local(2026, 9, 14, 1, 30))
      expect(req.reviewer_time_changes).to be_empty
    end
  end

  describe "#final_punch_date / #final_punch_time" do
    it "derives from the reviewer's single datetime, else the proposal, then the work date" do
      req = build(:employee_request, :punch_correction, requested_for_date: Date.new(2026, 9, 13),
                  proposed_date: nil, proposed_time: "01:30")
      expect([ req.final_punch_date, req.final_punch_time ]).to eq([ Date.new(2026, 9, 13), "01:30" ])
      req.assign_attributes(proposed_date: Date.new(2026, 9, 14))
      expect(req.final_punch_date).to eq(Date.new(2026, 9, 14))
      # Stored as one datetime; split in the business timezone (Riyadh, UTC+3).
      req.assign_attributes(approved_punch_at: Time.utc(2026, 9, 14, 23, 0))
      expect([ req.final_punch_date, req.final_punch_time ]).to eq([ Date.new(2026, 9, 15), "02:00" ])
    end

    it "does not apply to non punch-correction requests" do
      expect(build(:employee_request, :early_leave, reviewed_at: Time.current).reviewer_time_changes).to be_empty
    end
  end
end
