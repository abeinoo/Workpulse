require "rails_helper"

# Soft-deleted attendance records (deleted_at set) are history: normal
# attendance operations use the work date's ACTIVE record only, a deleted one is
# never corrected, restored or reused, and it never blocks a new active record.
#
# One active record per employee and work date is the partial unique index
# (user_id, work_date) WHERE deleted_at IS NULL. Until that migration exists the
# full unique index still forbids a second row for the date, so the examples
# that create a record next to a deleted one are skipped (they name it).
RSpec.describe "Soft-deleted attendance records" do
  def self.partial_unique_index?
    ActiveRecord::Base.connection.indexes(:attendance_records).any? do |index|
      index.unique && index.columns == %w[user_id work_date] && index.where.to_s.include?("deleted_at IS NULL")
    end
  end

  def requires_partial_index!
    skip "needs the partial unique index (user_id, work_date) WHERE deleted_at IS NULL — migration not yet created" unless
      self.class.partial_unique_index?
  end

  around { |ex| travel_to(Time.zone.local(2026, 12, 5, 12, 0, 0)) { ex.run } }

  let(:business)  { create(:business, timezone: "Asia/Riyadh", business_day_start_hour: 0) }
  let(:tz)        { business.timezone_object }
  let(:branch)    { create(:branch, business: business) }
  let(:employee)  { create(:user, business: business, employee_code: "E100") }
  let(:hr)        { create(:user, business: business) }
  let(:work_date) { Date.new(2026, 12, 1) }
  let!(:assignment) do
    shift = Time.use_zone(business.timezone) do
      create(:shift, :fixed_time, business: business, start_time: "09:00", end_time: "18:00")
    end
    create(:shift_assignment, user: employee, branch: branch, shift: shift, effective_from: Date.new(2026, 1, 1))
  end

  def at(day, hour, min = 0) = tz.local(2026, 12, day, hour, min)

  def record_on(date = work_date, check_in: at(date.day, 9), check_out: at(date.day, 17), deleted: false)
    create(:attendance_record, user: employee, branch: branch, shift_assignment: assignment, date: date, work_date: date,
                               check_in_at: check_in, check_out_at: check_out, check_in_source: "device",
                               check_out_source: (check_out && "device"),
                               deleted_at: (Time.current if deleted), deleted_by: (hr if deleted))
  end

  def active_records(date = work_date) = AttendanceRecord.active.where(user: employee, work_date: date)

  describe "AttendanceRecord uniqueness" do
    it "counts only active records: a deleted one does not make a new record invalid" do
      record_on(deleted: true)
      fresh = build(:attendance_record, user: employee, branch: branch, shift_assignment: assignment, date: work_date,
                                        work_date: work_date, check_in_at: at(1, 8))
      fresh.validate
      expect(fresh.errors[:work_date]).to be_empty
    end

    it "still refuses a second active record" do
      record_on
      second = build(:attendance_record, user: employee, branch: branch, shift_assignment: assignment, date: work_date,
                                         work_date: work_date, check_in_at: at(1, 8))
      expect(second).not_to be_valid
      expect(second.errors[:work_date]).to be_present
    end

    it "the database guarantees one active record, even past the validations" do
      requires_partial_index!
      record_on
      second = build(:attendance_record, user: employee, branch: branch, shift_assignment: assignment, date: work_date,
                                         work_date: work_date, check_in_at: at(1, 8))
      expect { second.save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "keeps a deleted record valid and editable next to the active one" do
      requires_partial_index!
      deleted = record_on(deleted: true)
      record_on
      expect(deleted.reload.update(deletion_notes: "duplicate")).to be(true)
    end
  end

  describe "reads ignore deleted records" do
    it "the request form read: only a deleted record → a deleted marker, no punches" do
      record_on(deleted: true)
      day = Requests::RequestFormReads.attendance_day(user: employee, date: work_date)
      expect(day).to have_attributes(deleted?: true, record_id: nil, check_in_at: nil)
    end

    it "the request form read: the active record next to a deleted one" do
      requires_partial_index!
      record_on(deleted: true, check_in: at(1, 7))
      active = record_on(check_in: at(1, 9))
      expect(Requests::RequestFormReads.attendance_day(user: employee, date: work_date))
        .to have_attributes(deleted?: false, record_id: active.id, check_in_at: at(1, 9))
    end

    it "the recent check-ins hint skips deleted records" do
      record_on(deleted: true)
      expect(Requests::RequestFormReads.recent_check_ins(user: employee)).not_to have_key(work_date.iso8601)
    end

    it "payroll anomaly detection ignores a deleted incomplete record" do
      record_on(check_out: nil, deleted: true).update_columns(status: "incomplete")
      period = create(:payroll_period, business: business, period_year: 2026, period_month: 12, working_days: 22)
      entry  = create(:payroll_entry, payroll_period: period, user: employee)
      anomalies = Payroll::AnomalyDetector.new(period: period, entries: [ entry ]).detect
      expect(anomalies.map(&:code)).not_to include(:missing_checkouts)
    end

    it "check-out never closes a deleted open record" do
      deleted = record_on(Date.new(2026, 12, 5), check_out: nil, deleted: true, check_in: at(5, 9))
      result = Attendance::CheckOutService.call(user: employee, branch: branch)
      expect(result).not_to be_success
      expect(deleted.reload.check_out_at).to be_nil
    end

    it "a late-permission payroll effect skips a deleted record" do
      deleted = record_on(deleted: true)
      request = create(:employee_request, :late_permission, user: employee, requested_for_date: work_date,
                                                            status: :approved, duration_minutes: 30)
      expect { Payroll::PermissionApplier.call(request) }.not_to raise_error
      expect(Payroll::PermissionReverter.new(request).call).to eq(:reverted)
      expect(deleted.reload.deleted_at).to be_present
    end
  end

  describe "Manual Entry losing a creation race to the unique index" do
    before { allow_any_instance_of(AttendanceRecord).to receive(:save!).and_raise(ActiveRecord::RecordNotUnique) }

    it "single entry reports the duplicate instead of raising" do
      result = Attendance::ManualEntryService.call(employee: employee, created_by: hr, work_date: work_date,
                                                   check_in: "09:00", check_out: "17:00", notes: "x")
      expect(result).not_to be_success
      expect(result.error).to eq(I18n.t("attendance.manual.errors.duplicate"))
    end

    it "bulk entry rolls the batch back and reports the duplicate" do
      result = Attendance::BulkManualEntryService.new(
        rows: [ { "user_id" => employee.id, "work_date" => work_date.iso8601, "check_in" => "09:00", "check_out" => "17:00" } ],
        business: business, created_by: hr, allowed_user_ids: [ employee.id ]
      ).call
      expect(result.success).to be(false)
      expect(result.row_errors.flat_map(&:messages)).to include(I18n.t("attendance.manual.errors.duplicate"))
    end
  end

  describe "re-creating attendance after a soft deletion (the deleted record stays as history)" do
    before { requires_partial_index! }

    let!(:deleted) { record_on(deleted: true, check_in: at(1, 7), check_out: at(1, 15)) }

    def expect_history_kept
      expect(deleted.reload).to have_attributes(deleted_at: be_present, check_in_at: at(1, 7), check_out_at: at(1, 15))
    end

    it "Manual Entry creates a new active record" do
      result = Attendance::ManualEntryService.call(employee: employee, created_by: hr, work_date: work_date,
                                                   check_in: "09:00", check_out: "17:00", notes: "re-entered")
      expect(result).to be_success
      expect(active_records.sole).to have_attributes(check_in_at: at(1, 9))
      expect_history_kept
    end

    it "bulk Manual Entry creates a new active record" do
      result = Attendance::BulkManualEntryService.new(
        rows: [ { "user_id" => employee.id, "work_date" => work_date.iso8601, "check_in" => "09:00", "check_out" => "17:00" } ],
        business: business, created_by: hr, allowed_user_ids: [ employee.id ]
      ).call
      expect(result.created_count).to eq(1) if result.respond_to?(:created_count)
      expect(active_records.count).to eq(1)
      expect_history_kept
    end

    it "a biometric punch starts a new active record; the deleted one's punches are not carried over" do
      result = Attendance::PunchService.call(employee: employee, punched_at: at(1, 9, 5), business: business)
      expect(result).to be_success
      expect(active_records.sole).to have_attributes(check_in_at: at(1, 9, 5), check_out_at: nil)
      expect_history_kept
    end

    it "the CSV import creates a new active record" do
      csv    = "employee_code,time\nE100,2026-12-01 09:00\nE100,2026-12-01 17:00\n"
      parsed = Attendance::CsvImporter.parse(csv, business: business, allowed_user_ids: business.users.ids)
      log = AttendanceImportLog.create!(business: business, imported_by: hr, filename: "t.csv", status: "pending",
                                        total_rows: parsed.total_rows, imported_rows: 0, failed_rows_count: 0,
                                        metadata: { "preview" => parsed.rows })
      Attendance::CsvImporter.execute(log, allowed_user_ids: log.business.users.ids)
      expect(active_records.count).to eq(1)
      expect_history_kept
    end

    it "check-in creates a new active record" do
      deleted.update_columns(work_date: Date.new(2026, 12, 5), date: Date.new(2026, 12, 5))
      result = Attendance::CheckInService.call(user: employee, branch: branch)
      expect(result).to be_success
      expect(active_records(Date.new(2026, 12, 5)).count).to eq(1)
      expect(deleted.reload.deleted_at).to be_present
    end
  end

  describe "fingerprint corrections" do
    let(:reviewer) do
      role = create(:permission_role, business: business, permissions: %w[view_requests approve_requests],
                                      permission_scopes: { "approve_requests" => "all_branches" })
      create(:user, business: business, permission_role: role)
    end

    def submit(check_in, check_out)
      create(:employee_request, :punch_edit, user: employee, requested_for_date: work_date,
                                             requested_check_in_time: check_in, requested_check_out_time: check_out)
    end

    def approve(request) = Requests::Approver.approve(request: request, reviewed_by: reviewer, confirm_out_of_window: true)
    def cancel(request)  = Requests::Canceller.cancel(request: request, cancelled_by: reviewer, reason: "wrong")

    it "a legacy approval stores the exact record it changed, and its cancellation restores only that record" do
      record = record_on(check_in: at(1, 9, 40))
      legacy = create(:employee_request, :punch_correction, user: employee, correction_type: "wrong_check_in_time",
                                                            requested_for_date: work_date, proposed_time: "09:00")
      expect(approve(legacy)).to be_success
      expect(legacy.reload.attendance_record_id).to eq(record.id)

      expect(cancel(legacy)).to be_success
      expect(record.reload).to have_attributes(check_in_at: at(1, 9, 40), check_in_source: "device")
    end

    it "a legacy correction whose date only has a deleted record is refused; the deleted record is untouched" do
      deleted = record_on(deleted: true)
      legacy  = create(:employee_request, :punch_correction, user: employee, correction_type: "wrong_check_in_time",
                                                             requested_for_date: work_date, proposed_time: "08:30")
      result = approve(legacy)
      expect(result).not_to be_success
      expect(result.error).to eq("No attendance record found for #{work_date}")
      expect(deleted.reload).to have_attributes(check_in_at: at(1, 9), check_in_source: "device")
    end

    it "the record submitted against was deleted since: approval refused, nothing written" do
      record = record_on
      request = submit("08:30", nil)
      record.update_columns(deleted_at: Time.current)

      result = approve(request)
      expect(result).not_to be_success
      expect(result.error).to eq(I18n.t("requests.errors.approval_attendance_record_deleted"))
      expect(record.reload.check_in_at).to eq(at(1, 9))
    end

    it "cancellation refuses when the corrected record was deleted since — never restoring onto it" do
      record = record_on(check_in: at(1, 9, 40))
      request = submit("09:00", nil)
      expect(approve(request)).to be_success
      record.update_columns(deleted_at: Time.current)

      result = cancel(request)
      expect(result).not_to be_success
      expect(record.reload).to have_attributes(check_in_at: at(1, 9), deleted_at: be_present)
    end

    it "the assessment reports a deleted historical record for the reviewer" do
      record_on(deleted: true)
      request = submit("09:00", "17:00")
      expect(request.submitted_record_found).to be(false)
      expect(Requests::PunchCorrectionAssessment.for(request).deleted_record_exists?).to be(true)
    end

    context "with the partial unique index" do
      before { requires_partial_index! }

      it "approval creates a new active record next to the deleted one, and stores exactly that record" do
        deleted = record_on(deleted: true, check_in: at(1, 7))
        request = submit("09:00", "17:00")

        expect(approve(request)).to be_success
        expect(active_records.sole).to have_attributes(check_in_at: at(1, 9), check_out_at: at(1, 17))
        expect(request.reload.attendance_record_id).to eq(active_records.sole.id)
        expect(deleted.reload).to have_attributes(check_in_at: at(1, 7), deleted_at: be_present)
      end

      it "cancelling a created record soft-deletes it, after which the date can be entered again" do
        request = submit("09:00", "17:00")
        expect(approve(request)).to be_success
        created = active_records.sole
        expect(cancel(request)).to be_success
        expect(created.reload).to be_deleted

        result = Attendance::ManualEntryService.call(employee: employee, created_by: hr, work_date: work_date,
                                                     check_in: "09:10", check_out: "17:00", notes: "again")
        expect(result).to be_success
        expect(AttendanceRecord.where(user: employee, work_date: work_date).count).to eq(2)
        expect(active_records.count).to eq(1)
      end

      it "cancellation never touches another record of the date (the corrected one deleted, a new one entered)" do
        record = record_on(check_in: at(1, 9, 40))
        request = submit("09:00", nil)
        expect(approve(request)).to be_success
        record.update_columns(deleted_at: Time.current)
        other = record_on(check_in: at(1, 8, 50))

        expect(cancel(request)).not_to be_success
        expect(other.reload).to have_attributes(check_in_at: at(1, 8, 50), deleted_at: nil)
      end

      it "approval is refused when an active record was entered after the original was deleted" do
        record = record_on
        request = submit("08:30", nil)
        record.update_columns(deleted_at: Time.current)
        other = record_on(check_in: at(1, 8, 55))

        expect(approve(request)).not_to be_success
        expect(other.reload.check_in_at).to eq(at(1, 8, 55))
      end
    end
  end
end
