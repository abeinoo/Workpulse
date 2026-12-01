require "rails_helper"

# The fingerprint correction without a correction type, end to end: the review
# screen (work date, current vs requested punches, what changes), approval
# (only the changed punches; a missing record created), the concurrency guard,
# cancellation, payroll safety, permissions and the audit trail.
RSpec.describe "Fingerprint correction: review, approval and cancellation", type: :request do
  let(:business) { create(:business, timezone: "Asia/Riyadh", business_day_start_hour: 0) }
  let(:branch)   { create(:branch, business: business) }
  let(:employee) { create(:user, business: business, first_name: "Sara", last_name: "Nasser", preferred_locale: "ar") }
  let(:manager) do
    role = create(:permission_role, business: business, permissions: %w[view_requests approve_requests])
    create(:user, business: business, permission_role: role, preferred_locale: "ar")
  end
  let(:riyadh)    { ActiveSupport::TimeZone["Asia/Riyadh"] }
  let(:work_date) { Date.new(2026, 12, 1) }

  def at(day, hour, min = 0) = riyadh.local(2026, 12, day, hour, min)

  let!(:assignment) do
    shift = Time.use_zone(business.timezone) do
      create(:shift, :fixed_time, business: business, start_time: "09:00", end_time: "18:00")
    end
    create(:shift_assignment, user: employee, branch: branch, effective_from: Date.new(2026, 1, 1), shift: shift)
  end

  def record_with(check_in:, check_out:, user: employee, date: work_date)
    create(:attendance_record, user: user, branch: branch, shift_assignment: (assignment if user == employee),
                               date: date, work_date: date, check_in_at: check_in, check_out_at: check_out,
                               check_in_source: "device", check_out_source: (check_out && "device"),
                               status: check_out ? "present" : "incomplete")
  end

  # Through the form (the server reads the record itself); acknowledges the
  # window warning — covered in employee_request_attendance_window_spec.rb.
  def submit(check_in, check_out, as: employee)
    sign_in as
    expect {
      post employee_requests_path, params: { employee_request: {
        request_type: "punch_correction", requested_for_date: work_date.iso8601,
        requested_check_in_time: check_in, requested_check_out_time: check_out, reason: "نسيت البصمة",
        acknowledge_out_of_window: "1"
      } }
    }.to change(EmployeeRequest, :count).by(1)
    EmployeeRequest.last
  end

  def show(request, as: manager, **params)
    sign_in as
    get employee_request_path(request, params)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def approve(request, **params)
    sign_in manager
    patch approve_employee_request_path(request), params: { confirm_out_of_window: "1", **params }
    request.reload
  end

  def cell(doc, testid) = doc.at_css("[data-testid='#{testid}']")&.text&.squish

  before { branch.update_column(:branch_manager_id, manager.id) }

  describe "review screen" do
    it "shows the work date, the current and requested punches, and marks only the changed one (Arabic)" do
      record_with(check_in: at(1, 9, 15), check_out: at(1, 18, 10))
      doc = show(submit("09:00", "18:10"))

      expect(cell(doc, "compare-work-date")).to eq("تاريخ العمل 1 ديسمبر 2026")
      expect(doc.at_css("[data-testid='punch-comparison'] thead").text.squish).to include("الحالي").and include("المطلوب")
      expect(cell(doc, "compare-current-check-in")).to eq("09:15 AM")
      expect(cell(doc, "compare-current-check-out")).to eq("06:10 PM")
      expect(cell(doc, "compare-requested-check-in")).to eq("09:00 AM")
      expect(cell(doc, "compare-requested-check-out")).to eq("—")
      expect(cell(doc, "compare-target-check-in")).to eq("سيتم تعديلها")
      expect(cell(doc, "compare-unchanged-check-out")).to eq("لن يتغير")
      expect(doc.at_css("[data-testid='compare-check-in']")["class"]).to include("punch-compare__row--target")
      expect(doc.at_css("[data-testid='compare-check-out']")["class"].to_s).not_to include("punch-compare__row--target")
      expect(doc.at_css("[data-testid='creates-record-warning']")).to be_nil
    end

    it "shows a missing departure as not found, the one to add, with its next-day date" do
      record_with(check_in: at(1, 19, 5), check_out: nil)
      doc = show(submit("19:05", "03:00"))

      expect(cell(doc, "compare-missing-check-out")).to eq("غير موجود")
      expect(cell(doc, "compare-target-check-out")).to eq("سيتم إضافتها")
      expect(cell(doc, "compare-requested-check-out")).to eq("03:00 AM اليوم التالي — 2 ديسمبر 2026")
      expect(cell(doc, "compare-unchanged-check-in")).to eq("لن يتغير")
    end

    it "without a record: both punches not found, and the reviewer is told a record will be created" do
      doc = show(submit("09:00", "17:00"))

      expect(cell(doc, "compare-missing-check-in")).to eq("غير موجود")
      expect(cell(doc, "compare-missing-check-out")).to eq("غير موجود")
      expect(cell(doc, "compare-no-record")).to eq(I18n.t("requests.show.no_attendance_record", locale: :ar))
      expect(cell(doc, "creates-record-warning")).to eq(I18n.t("requests.show.compare.creates_record_reviewer", locale: :ar))
      expect(cell(doc, "compare-target-check-in")).to eq("سيتم إضافتها")
    end

    it "warns the reviewer when the record changed after submission" do
      record = record_with(check_in: at(1, 9, 15), check_out: nil)
      request = submit("09:15", "18:00")
      record.update_columns(check_out_at: at(1, 17, 55))

      expect(cell(show(request), "attendance-changed-warning")).to eq(I18n.t("requests.errors.approval_attendance_changed", locale: :ar))
    end

    it "offers the reviewer both times, prefilled with the employee's, and no correction type" do
      record_with(check_in: at(1, 9, 15), check_out: nil)
      doc = show(submit("09:15", "18:00"))

      form = doc.at_css("form[action$='/approve']")
      expect(form.at_css("input[name='approved_check_in_time']")["value"]).to eq("09:15")
      expect(form.at_css("input[name='approved_check_out_time']")["value"]).to eq("18:00")
      expect(form.at_css("input[name='approved_at']")).to be_nil
      expect(doc.at_css("[data-testid='review-correction-type']")).to be_nil
    end

    it "shows the employee the same comparison, without the reviewer-only checks" do
      record_with(check_in: at(1, 9, 5), check_out: nil)
      doc = show(submit("09:05", "18:00"), as: employee)

      expect(cell(doc, "compare-missing-check-out")).to eq("غير موجود")
      expect(doc.at_css("[data-testid='attendance-window']")).to be_nil
      expect(doc.at_css("form[action$='/approve']")).to be_nil
    end

    it "keeps the legacy single-punch display and datetime review for requests with a correction type" do
      record_with(check_in: at(1, 9, 5), check_out: nil)
      legacy = create(:employee_request, :punch_correction, user: employee, correction_type: "missing_check_out",
                                                            requested_for_date: work_date, proposed_time: "18:00")
      doc = show(legacy)

      expect(doc.at_css("input[name='approved_at']")["value"]).to eq("2026-12-01T18:00")
      expect(cell(doc, "review-correction-type")).to include(I18n.t("requests.correction_types.missing_check_out", locale: :ar))
      expect(cell(doc, "compare-requested-check-out")).to eq("1 ديسمبر 2026 — 06:00 PM")
      expect(cell(doc, "compare-target-check-out")).to eq("سيتم تعديلها")
    end
  end

  describe "approval applies only the changed punches" do
    it "only the attendance: the departure keeps its value and source" do
      record = record_with(check_in: at(1, 9, 40), check_out: at(1, 18))
      request = submit("09:00", "18:00")

      expect { approve(request) }.not_to change(AttendanceRecord, :count)

      expect(request).to have_attributes(status: "approved", approved_check_in_at: at(1, 9), approved_check_out_at: nil,
                                         attendance_record_id: record.id)
      expect(record.reload).to have_attributes(check_in_at: at(1, 9), check_in_source: "admin_manual",
                                               check_out_at: at(1, 18), check_out_source: "device")
    end

    it "only the departure: the attendance keeps its value and source" do
      record = record_with(check_in: at(1, 9, 5), check_out: nil)
      request = submit("09:05", "18:00")

      approve(request)

      expect(record.reload).to have_attributes(check_in_at: at(1, 9, 5), check_in_source: "device",
                                               check_out_at: at(1, 18), check_out_source: "admin_manual")
    end

    it "both" do
      record = record_with(check_in: at(1, 9, 40), check_out: at(1, 17))
      approve(submit("09:00", "18:00"))
      expect(record.reload).to have_attributes(check_in_at: at(1, 9), check_out_at: at(1, 18))
    end

    it "an overnight departure lands on the next day, the work date unchanged" do
      record = record_with(check_in: at(1, 19, 5), check_out: nil)
      approve(submit("19:05", "03:00"))
      expect(record.reload).to have_attributes(check_out_at: at(2, 3), work_date: work_date)
    end

    it "the reviewer's changed time is applied with the overnight rule and recorded as a reviewer change" do
      record = record_with(check_in: at(1, 19, 5), check_out: nil)
      request = submit("19:05", "03:00")

      approve(request, approved_check_out_time: "02:30")

      expect(record.reload.check_out_at).to eq(at(2, 2, 30))
      change = request.reviewer_time_changes.sole
      expect(change).to have_attributes(field: :check_out, proposed: "03:00", approved: "02:30")
      audit = AuditLog.find_by!(auditable: request, action: "approve")
      expect(audit.metadata["reviewer"]).to include("modified" => true, "check_out_time" => "02:30",
                                                    "reviewer_id" => manager.id)
    end

    it "a time the reviewer sets back to the original is not applied" do
      record = record_with(check_in: at(1, 9, 40), check_out: at(1, 17))
      request = submit("09:00", "18:00")

      approve(request, approved_check_in_time: "09:40")

      expect(request).to have_attributes(approved_check_in_at: nil, approved_check_out_at: at(1, 18))
      expect(record.reload).to have_attributes(check_in_at: at(1, 9, 40), check_in_source: "device", check_out_at: at(1, 18))
    end

    it "restoring every time leaves nothing to apply: refused, nothing written" do
      record = record_with(check_in: at(1, 9, 40), check_out: at(1, 17))
      request = submit("09:00", "17:00")

      approve(request, approved_check_in_time: "09:40")

      expect(request).to be_pending
      expect(flash[:alert]).to eq(I18n.t("requests.errors.approval_no_punch_change", locale: :ar))
      expect(record.reload.check_in_at).to eq(at(1, 9, 40))
    end

    it "refuses a reviewer departure not after the attendance, applying nothing" do
      record = record_with(check_in: at(1, 9, 40), check_out: at(1, 17))
      request = submit("09:00", "18:00")

      approve(request, approved_check_in_time: "19:00", approved_check_out_time: "17:00")

      expect(request).to have_attributes(status: "pending", approved_check_in_at: nil, original_check_in_at: nil)
      expect(record.reload).to have_attributes(check_in_at: at(1, 9, 40), check_out_at: at(1, 17))
    end

    it "audits the work date, originals, requested and applied values" do
      record = record_with(check_in: at(1, 9, 40), check_out: at(1, 17))
      request = submit("09:00", "17:00")
      approve(request)

      meta = AuditLog.find_by!(auditable: request, action: "approve").metadata
      expect(meta).to include("work_date" => "2026-12-01", "changed_punches" => [ "check_in" ], "record_created" => false,
                              "attendance_record_id" => record.id)
      expect(meta["requested"]).to eq("check_in_time" => "09:00", "check_out_time" => "17:00", "changed_punches" => [ "check_in" ])
      expect(Time.iso8601(meta.dig("original", "check_in_at"))).to eq(at(1, 9, 40))
      expect(Time.iso8601(meta.dig("applied", "check_in"))).to eq(at(1, 9))
      expect(meta.dig("reviewer", "modified")).to be(false)
    end
  end

  describe "no attendance record: approval creates it" do
    it "creates the record with the work date and times (overnight rule), audited as created by the correction" do
      request = submit("22:00", "04:00")

      expect { approve(request) }.to change(AttendanceRecord, :count).by(1)

      record = AttendanceRecord.find_by!(user: employee, work_date: work_date)
      expect(record).to have_attributes(check_in_at: at(1, 22), check_out_at: at(2, 4), check_in_source: "admin_manual",
                                        shift_assignment_id: assignment.id, branch_id: branch.id, created_by_id: manager.id)
      expect(record.attendance_adjustments.sole).to have_attributes(field_name: "punch_correction_create", adjusted_by_id: manager.id)
      expect(AuditLog.find_by!(auditable: request, action: "approve").metadata)
        .to include("record_created" => true, "attendance_record_id" => record.id)
      expect(request.reload).to be_created_attendance_record
      expect(request.attendance_record_id).to eq(record.id)
    end

    it "creates a record with only an attendance (missing departure stays missing)" do
      approve(submit("09:00", ""))
      expect(AttendanceRecord.find_by!(user: employee, work_date: work_date)).to have_attributes(check_in_at: at(1, 9), check_out_at: nil)
    end

    it "refuses when a record appeared since submission — never overwritten, never duplicated" do
      request = submit("09:00", "17:00")
      appeared = record_with(check_in: at(1, 8, 55), check_out: nil)

      expect { approve(request) }.not_to change(AttendanceRecord, :count)

      expect(request).to be_pending
      expect(flash[:alert]).to eq(I18n.t("requests.errors.approval_attendance_changed", locale: :ar))
      expect(appeared.reload).to have_attributes(check_in_at: at(1, 8, 55), check_out_at: nil)
    end

    it "a record created concurrently between the check and the insert is caught by the unique index" do
      request = submit("09:00", "17:00")
      allow(Attendance::PunchCorrectionEffects).to receive(:record_for).and_wrap_original do |original, *args, **kwargs|
        found = original.call(*args, **kwargs)
        if found.nil? && kwargs[:lock] && !AttendanceRecord.exists?(user: employee, work_date: work_date)
          record_with(check_in: at(1, 8, 55), check_out: nil) # another writer, after the locked read
        end
        found
      end

      result = Requests::Approver.approve(request: request, reviewed_by: manager, confirm_out_of_window: true)

      expect(result).not_to be_success
      expect(result.error).to eq(I18n.t("requests.errors.approval_attendance_changed"))
      # Never two records for the date. (The simulated writer ran inside the
      # approval's transaction, so it rolled back with it; a real one commits
      # on its own connection and stays.)
      expect(AttendanceRecord.where(user: employee, work_date: work_date).count).to be <= 1
      expect(AttendanceRecord.where(user: employee, work_date: work_date, check_in_at: at(1, 9))).not_to exist
      expect(request.reload).to be_pending
    end

    it "is refused in a finalized payroll period, creating nothing" do
      request = submit("09:00", "17:00")
      create(:payroll_period, business: business, period_year: 2026, period_month: 12, working_days: 22, status: "finalized")

      expect { approve(request) }.not_to change(AttendanceRecord, :count)
      expect(request).to be_pending
    end
  end

  describe "concurrency with the existing record" do
    it "refuses when the record's punches changed since submission, writing nothing" do
      record = record_with(check_in: at(1, 9, 15), check_out: nil)
      request = submit("09:00", "")
      record.update_columns(check_out_at: at(1, 18, 5))

      approve(request)

      expect(request).to be_pending
      expect(flash[:alert]).to eq(I18n.t("requests.errors.approval_attendance_changed", locale: :ar))
      expect(record.reload).to have_attributes(check_in_at: at(1, 9, 15), check_out_at: at(1, 18, 5))
    end

    it "refuses when the record was deleted since submission" do
      record = record_with(check_in: at(1, 9, 15), check_out: nil)
      request = submit("09:00", "")
      record.update_columns(deleted_at: Time.current)

      approve(request)
      expect(request).to be_pending
    end

    it "the attendance effect itself refuses a changed record (the check under the row lock)" do
      record = record_with(check_in: at(1, 9, 15), check_out: nil)
      request = submit("09:00", "")
      request.update_columns(status: "approved", approved_check_in_at: at(1, 9), reviewed_by_id: manager.id)
      record.update_columns(check_in_at: at(1, 9, 20))

      result = Requests::PunchCorrectionApplier.call(request: request, actor: manager)

      expect(result).not_to be_success
      expect(result.error).to eq(I18n.t("requests.errors.approval_attendance_changed"))
      expect(record.reload.check_in_at).to eq(at(1, 9, 20))
    end
  end

  describe "cancellation" do
    def cancel(request)
      sign_in manager
      patch cancel_employee_request_path(request), params: { cancellation_reason: "طلب خاطئ" }
      request.reload
    end

    it "restores every changed punch from the snapshot" do
      record = record_with(check_in: at(1, 9, 40), check_out: at(1, 17))
      request = submit("09:00", "18:00")
      approve(request)
      expect(record.reload).to have_attributes(check_in_at: at(1, 9), check_out_at: at(1, 18))

      expect(cancel(request)).to be_cancelled
      expect(record.reload).to have_attributes(check_in_at: at(1, 9, 40), check_in_source: "device",
                                               check_out_at: at(1, 17), check_out_source: "device")
    end

    it "restores only the changed punch" do
      record = record_with(check_in: at(1, 9, 40), check_out: at(1, 17))
      request = submit("09:00", "17:00")
      approve(request)
      record.update_columns(check_out_at: at(1, 17, 30)) # changed meanwhile by someone else

      cancel(request)

      expect(record.reload).to have_attributes(check_in_at: at(1, 9, 40), check_out_at: at(1, 17, 30))
    end

    it "removes a record the correction created (soft delete, audited), never destroying it" do
      request = submit("09:00", "17:00")
      approve(request)
      record = AttendanceRecord.find_by!(user: employee, work_date: work_date)

      expect { cancel(request) }.not_to change(AttendanceRecord, :count)

      expect(request).to be_cancelled
      expect(record.reload).to be_deleted
      expect(AuditLog.find_by(auditable: record, action: "delete_attendance")).to be_present
      expect(AuditLog.find_by(auditable: request, action: "cancel")).to be_present
    end

    it "shows the applied values next to the punches before the correction" do
      record_with(check_in: at(1, 9, 40), check_out: nil)
      request = submit("09:00", "")
      approve(request)
      doc = show(request)

      expect(doc.at_css("[data-testid='punch-comparison'] thead").text).to include("قبل التعديل").and include("المُطبَّق")
      expect(cell(doc, "compare-current-check-in")).to eq("09:40 AM")
      expect(cell(doc, "compare-requested-check-in")).to eq("09:00 AM")
      expect(cell(doc, "compare-target-check-in")).to eq("تم التعديل")
      expect(cell(doc, "compare-missing-check-out")).to eq("غير موجود")
    end
  end

  describe "payroll" do
    it "recalculates the employee's existing entry in an open period, inside the approval" do
      record_with(check_in: at(1, 9, 40), check_out: at(1, 18))
      request = submit("09:00", "18:00")
      period = create(:payroll_period, business: business, period_year: 2026, period_month: 12, working_days: 22,
                                       status: "draft")
      create(:payroll_entry, payroll_period: period, user: employee)
      allow(Payroll::EntryRecalculator).to receive(:call).and_call_original

      approve(request)

      expect(request).to be_approved
      expect(Payroll::EntryRecalculator).to have_received(:call).with(user: employee, period: period, triggered_by: manager)
    end

    it "never touches a paid period's attendance" do
      record = record_with(check_in: at(1, 9, 40), check_out: at(1, 18))
      request = submit("09:00", "18:00")
      create(:payroll_period, business: business, period_year: 2026, period_month: 12, working_days: 22, status: "paid")

      approve(request)

      expect(request).to be_pending
      expect(record.reload.check_in_at).to eq(at(1, 9, 40))
    end
  end

  describe "permissions" do
    it "the employee cannot approve; a view-only user gets no review form; rejection still works" do
      record = record_with(check_in: at(1, 9, 5), check_out: nil)
      request = submit("09:05", "18:00")

      sign_in employee
      patch approve_employee_request_path(request)
      expect(request.reload).to be_pending

      viewer = create(:user, business: business,
                             permission_role: create(:permission_role, business: business, permissions: %w[view_requests],
                                                                       permission_scopes: { "view_requests" => "business" }))
      doc = show(request, as: viewer)
      expect(doc.at_css("form[action$='/approve']")).to be_nil
      expect(doc.at_css("[data-testid='punch-comparison']")).to be_present

      sign_in manager
      patch reject_employee_request_path(request), params: { response_note: "لا يوجد ما يثبت" }
      expect(request.reload).to be_rejected
      expect(record.reload.check_out_at).to be_nil
      expect(AuditLog.find_by(auditable: request, action: "reject")).to be_present
    end
  end
end
