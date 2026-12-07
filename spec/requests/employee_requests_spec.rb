require "rails_helper"

RSpec.describe "EmployeeRequests", type: :request do
  let(:business)  { create(:business, timezone: "Asia/Riyadh") }
  let(:branch)    { create(:branch, business: business) }
  let(:employee)  { create(:user, business: business) }

  before { sign_in employee }

  # ──────────────────────────────────────────────────────────────
  # Punch Correction — creation
  # ──────────────────────────────────────────────────────────────
  describe "POST /employee_requests (fingerprint correction)" do
    let(:work_date) { Date.new(2026, 12, 1) }
    let(:tz)        { business.timezone_object }
    let!(:record) do
      create(:attendance_record, user: employee, date: work_date, work_date: work_date,
                                 check_in_at: tz.local(2026, 12, 1, 9, 15), check_out_at: tz.local(2026, 12, 1, 18, 10))
    end
    let(:valid_attributes) do
      { request_type: "punch_correction", requested_for_date: work_date.iso8601,
        requested_check_in_time: "09:00", requested_check_out_time: "18:10", reason: "Forgot to punch",
        acknowledge_out_of_window: "1" }
    end

    def submit(overrides = {})
      post employee_requests_path, params: { employee_request: valid_attributes.merge(overrides) }
    end

    def errors_text = Nokogiri::HTML(response.body).at_css(".form-error")&.text.to_s

    it "a departure-only correction on an overnight shift anchors on the recorded check-in" do
      record.update_columns(check_in_at: tz.local(2026, 12, 1, 19, 5), check_out_at: nil)
      expect { submit(requested_check_in_time: "", requested_check_out_time: "01:30") }
        .to change(EmployeeRequest, :count).by(1)
      expect(EmployeeRequest.last.punch_edit.changes).to eq(check_out: tz.local(2026, 12, 2, 1, 30))
    end

    it "creates the request from the changed time only, with the server's snapshot and no correction type" do
      expect { submit(correction_type: "missing_check_out", submitted_check_in_at: "2026-12-01T07:00") }
        .to change(EmployeeRequest, :count).by(1)
      expect(response).to redirect_to(employee_requests_path)

      req = EmployeeRequest.last
      expect(req).to have_attributes(punch_edit?: true, correction_type: nil, requested_check_in_time: "09:00",
                                     submitted_record_found: true, submitted_attendance_record_id: record.id,
                                     submitted_check_in_at: record.check_in_at, submitted_check_out_at: record.check_out_at,
                                     affects_payroll: false)
      expect(req.punch_edit.changes).to eq(check_in: tz.local(2026, 12, 1, 9))

      audit = AuditLog.find_by!(auditable: req, action: "create")
      expect(audit.metadata).to include(
        "work_date" => "2026-12-01", "changed_punches" => [ "check_in" ], "creates_record" => false,
        "original" => include("record_found" => true, "attendance_record_id" => record.id),
        "requested" => { "check_in_time" => "09:00", "check_out_time" => "18:10" }
      )
      expect(Time.iso8601(audit.metadata.dig("original", "check_in_at"))).to eq(record.check_in_at)
      expect(Time.iso8601(audit.metadata.dig("original", "check_out_at"))).to eq(record.check_out_at)
      expect(Time.iso8601(audit.metadata.dig("requested_at", "check_in"))).to eq(tz.local(2026, 12, 1, 9))
    end

    it "refuses a request that changes nothing" do
      expect { submit(requested_check_in_time: "09:15") }.not_to change(EmployeeRequest, :count)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(errors_text).to include(I18n.t("requests.errors.no_punch_change"))
    end

    it "requires the work date and notes (Notes wording, English and Arabic)" do
      expect { submit(requested_for_date: "") }.not_to change(EmployeeRequest, :count)
      expect(errors_text).to include("Requested for date can't be blank")

      submit(reason: "")
      expect(errors_text).to include("Notes can't be blank")

      employee.update!(preferred_locale: "ar")
      submit(reason: "")
      expect(errors_text).to include("ملاحظات مطلوبة")
    end

    it "refuses equal attendance and departure times and unparseable times" do
      expect { submit(requested_check_out_time: "09:00") }.not_to change(EmployeeRequest, :count)
      expect(errors_text).to include(I18n.t("requests.errors.departure_equals_attendance"))

      expect { submit(requested_check_in_time: "25:99") }.not_to change(EmployeeRequest, :count)
      expect(response).to have_http_status(:unprocessable_entity)
    end

    context "no attendance record for the work date" do
      before { record.destroy! }

      it "accepts both times (the record is created on approval)" do
        expect { submit(requested_check_in_time: "09:00", requested_check_out_time: "17:00") }
          .to change(EmployeeRequest, :count).by(1)
        expect(EmployeeRequest.last).to have_attributes(submitted_record_found: false, submitted_check_in_at: nil)
      end

      it "refuses a departure without an attendance time, with the Arabic message" do
        employee.update!(preferred_locale: "ar")
        expect { submit(requested_check_in_time: "", requested_check_out_time: "17:00") }.not_to change(EmployeeRequest, :count)
        expect(errors_text).to include(I18n.t("requests.errors.check_in_required_for_new_record", locale: :ar))
      end
    end

    it "accepts a work date whose only record is soft-deleted: it will create a new record" do
      record.update_columns(deleted_at: Time.current)
      expect { submit(requested_check_in_time: "09:00", requested_check_out_time: "17:00") }
        .to change(EmployeeRequest, :count).by(1)
      expect(EmployeeRequest.last).to have_attributes(submitted_record_found: false, submitted_attendance_record_id: nil)
    end

    it "renders the simplified form: no correction type, optional times, required work date and notes, the lookup wiring" do
      get new_employee_request_path(request_type: "punch_correction")

      page = Nokogiri::HTML(response.body)
      # The recorded attendance is shown read-only (no inputs), separately from
      # the requested corrections, which start empty.
      original = page.at_css("[data-testid='punch-original']")
      expect(original).to be_present
      expect(original.css("input, select, textarea")).to be_empty
      %w[original-work-date original-check-in original-check-out].each { |id| expect(original.at_css("[data-testid='#{id}']")).to be_present }
      %w[requested_check_in_time requested_check_out_time].each do |attr|
        expect(page.at_css("input[name='employee_request[#{attr}]']")["value"].to_s).to eq("")
      end
      expect(page.at_css("[name='employee_request[correction_type]']")).to be_nil
      expect(page.at_css("[name='employee_request[proposed_date]'], [name='employee_request[proposed_time]']")).to be_nil
      expect(page.at_css("input[name='employee_request[requested_for_date]'][required]")).to be_present
      expect(page.at_css("textarea[name='employee_request[reason]'][required]")).to be_present
      expect(page.at_css("input[name='employee_request[requested_check_in_time]'][data-punch-lookup-target='checkIn']")).to be_present
      expect(page.at_css("input[name='employee_request[requested_check_out_time]'][data-punch-lookup-target='checkOut']")).to be_present
      form = page.at_css("form[data-controller~='punch-lookup']")
      expect(form["data-punch-lookup-url-value"]).to eq(attendance_for_date_employee_requests_path)
      expect(response.body).to include(I18n.t("requests.new.overnight_hint"))
    end

    it "shows the Arabic labels, hint and no-record warning text" do
      employee.update!(preferred_locale: "ar")
      get new_employee_request_path(request_type: "punch_correction")

      [ "تاريخ العمل", "سجل الحضور الحالي", "الحضور المسجل حاليًا", "الانصراف المسجل حاليًا",
        "وقت الحضور المطلوب", "وقت الانصراف المطلوب", "ملاحظات",
        "اترك الحقل فارغًا إذا لم تكن تريد تعديل هذه البصمة.",
        "لا يوجد سجل حضور لهذا اليوم. سيتم إنشاء سجل حضور جديد بعد موافقة المدير على الطلب.",
        "لو وقت الانصراف أبكر من وقت الحضور، النظام هيعتبر الانصراف في اليوم التالي تلقائيًا، وده مناسب للورديات الليلية." ]
        .each { |text| expect(response.body).to include(text) }
      expect(response.body).not_to include("نوع التعديل")
    end
  end

  describe "GET /employee_requests/attendance_for_date" do
    let(:work_date) { Date.new(2026, 12, 1) }
    let(:tz)        { business.timezone_object }

    def lookup(**params)
      get attendance_for_date_employee_requests_path, params: { work_date: work_date.iso8601, **params }, as: :json
      response.parsed_body
    end

    it "returns the employee's own times for the work date" do
      create(:attendance_record, user: employee, date: work_date, work_date: work_date,
                                 check_in_at: tz.local(2026, 12, 1, 9, 15), check_out_at: tz.local(2026, 12, 1, 18, 10))
      expect(lookup).to eq("work_date" => "2026-12-01", "found" => true, "deleted" => false,
                           "check_in" => "09:15", "check_out" => "18:10")
    end

    it "a missing departure is null; no record leaves both empty" do
      create(:attendance_record, user: employee, date: work_date, work_date: work_date,
                                 check_in_at: tz.local(2026, 12, 1, 9, 15), check_out_at: nil)
      expect(lookup).to include("found" => true, "check_in" => "09:15", "check_out" => nil)
      expect(lookup(work_date: "2026-12-05")).to include("found" => false, "deleted" => false, "check_in" => nil, "check_out" => nil)
    end

    it "flags a deleted record and shows none of its times" do
      create(:attendance_record, user: employee, date: work_date, work_date: work_date,
                                 check_in_at: tz.local(2026, 12, 1, 9), deleted_at: Time.current)
      expect(lookup).to include("found" => false, "deleted" => true)
    end

    it "never returns another employee's attendance to someone who may not submit for them" do
      other = create(:user, business: business)
      create(:attendance_record, user: other, date: work_date, work_date: work_date, check_in_at: tz.local(2026, 12, 1, 7))
      expect(lookup(for_user_id: other.id)).to include("found" => false) # the employee's own (none)
    end

    it "returns an employee's attendance to an approver submitting on their behalf" do
      role = create(:permission_role, business: business, permissions: %w[view_requests approve_requests],
                                      permission_scopes: { "approve_requests" => "all_branches" })
      approver = create(:user, business: business, permission_role: role)
      create(:attendance_record, user: employee, date: work_date, work_date: work_date, check_in_at: tz.local(2026, 12, 1, 7))
      sign_in approver
      expect(lookup(for_user_id: employee.id)).to include("found" => true, "check_in" => "07:00")
    end

    it "rejects an invalid date" do
      get attendance_for_date_employee_requests_path, params: { work_date: "nope" }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Dashboard link pre-filling the form
  # ──────────────────────────────────────────────────────────────
  describe "GET /employee_requests/new — dashboard pre-fill" do
    it "pre-fills request_type and the work date from query params (no correction type any more)" do
      get new_employee_request_path,
          params: { request_type: "punch_correction", requested_for_date: Date.yesterday.iso8601,
                    correction_type: "missing_check_out" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("punch_correction")
      expect(response.body).to include(Date.yesterday.iso8601)
      expect(response.body).not_to include("missing_check_out")
    end

    it "ignores unknown request_type values" do
      get new_employee_request_path, params: { request_type: "unknown_type" }
      expect(response).to have_http_status(:ok)
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Locale — English
  # ──────────────────────────────────────────────────────────────
  describe "GET /employee_requests/new — English locale" do
    around { |ex| I18n.with_locale(:en) { ex.run } }

    it "shows Punch Correction as a request type option" do
      get new_employee_request_path
      expect(response.body).to include(I18n.t("requests.types.punch_correction", locale: :en))
    end

    it "shows all correction type options" do
      EmployeeRequest::CORRECTION_TYPES.each do |ct|
        expect(I18n.t("requests.correction_types.#{ct}", locale: :en)).to be_present
      end
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Locale — Arabic
  # ──────────────────────────────────────────────────────────────
  describe "Arabic locale translations" do
    it "has Arabic translation for punch_correction type" do
      expect(I18n.t("requests.types.punch_correction", locale: :ar)).to eq("طلب تعديل بصمة")
    end

    it "has Arabic translations for all correction types" do
      EmployeeRequest::CORRECTION_TYPES.each do |ct|
        translation = I18n.t("requests.correction_types.#{ct}", locale: :ar)
        expect(translation).not_to include("translation missing"), "Missing AR translation for #{ct}"
      end
    end

    it "has Arabic translation for the dashboard banner title" do
      expect(I18n.t("dashboard.missing_checkout.title", locale: :ar)).to eq("يبدو أنك نسيت تسجيل الانصراف أمس.")
    end

    it "has Arabic translation for the dashboard banner CTA" do
      expect(I18n.t("dashboard.missing_checkout.cta", locale: :ar)).to eq("طلب تعديل بصمة")
    end

    it "renders the form in Arabic when user has Arabic locale" do
      employee.update!(preferred_locale: "ar")
      get new_employee_request_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("طلب تعديل بصمة")
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Overnight punch correction — work date + punch date
  # ──────────────────────────────────────────────────────────────
  describe "POST /employee_requests (overnight fingerprint correction)" do
    let(:work_date) { Date.new(2026, 6, 1) }
    let(:tz)        { business.timezone_object }

    before do
      create(:shift_assignment, user: employee, branch: branch, effective_from: Date.new(2026, 5, 1),
             shift: create(:shift, :fixed_time, business: business,
                           start_time: Time.zone.parse("20:00"), end_time: Time.zone.parse("03:00")))
      create(:attendance_record, user: employee, date: work_date, work_date: work_date,
                                 check_in_at: tz.local(2026, 6, 1, 20), check_out_at: nil)
    end

    it "keeps the work date and dates a departure earlier than the attendance on the next day" do
      post employee_requests_path, params: { employee_request: {
        request_type: "punch_correction", requested_for_date: work_date.iso8601,
        requested_check_in_time: "20:00", requested_check_out_time: "04:00", reason: "Overnight shift"
      } }
      req = EmployeeRequest.last
      expect(req.requested_for_date).to eq(work_date)
      expect(req.punch_edit.changes).to eq(check_out: tz.local(2026, 6, 2, 4))
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Index: default ordering + filter bar
  # ──────────────────────────────────────────────────────────────
  describe "GET /employee_requests (index ordering + filters)" do
    let(:manager) do
      role = create(:permission_role, business: business,
                    permissions: %w[view_requests approve_requests],
                    permission_scopes: { "view_requests" => "all_branches" })
      create(:user, business: business, permission_role: role)
    end
    let(:other_employee) { create(:user, business: business, first_name: "Other", last_name: "Worker") }

    let!(:pending_old) { create(:employee_request, :late_permission, user: employee, status: :pending, created_at: 3.days.ago) }
    let!(:pending_new) { create(:employee_request, :late_permission, user: other_employee, status: :pending, created_at: 1.hour.ago) }
    let!(:approved)    { create(:employee_request, :early_leave,     user: employee, status: :approved) }
    let!(:rejected)    { create(:employee_request, :early_leave,     user: employee, status: :rejected) }

    it "orders pending first (newest first), then approved, then rejected" do
      sign_in manager
      get employee_requests_path

      body = response.body
      positions = [ pending_new, pending_old, approved, rejected ].map { |r| body.index(employee_request_path(r)) }
      expect(positions).to eq(positions.compact.sort) # already in ascending document order
      expect(positions).to all(be_present)
    end

    it "filters by status at the database level" do
      sign_in manager
      get employee_requests_path(status: "approved")

      expect(response.body).to include(employee_request_path(approved))
      expect(response.body).not_to include(employee_request_path(pending_old))
      expect(response.body).not_to include(employee_request_path(rejected))
    end

    it "filters by employee" do
      sign_in manager
      get employee_requests_path(user_id: other_employee.id)

      expect(response.body).to include(employee_request_path(pending_new))
      expect(response.body).not_to include(employee_request_path(pending_old))
    end

    it "renders active filter chips and a clear link when filters are applied" do
      sign_in manager
      get employee_requests_path(status: "approved")

      expect(response.body).to include("filter-chip")
      expect(response.body).to include(I18n.t("requests.filters.clear"))
      expect(response.body).to include(I18n.t("requests.statuses.approved"))
    end

    it "shows no chips when unfiltered" do
      sign_in manager
      get employee_requests_path

      expect(response.body).not_to include("filter-chip")
    end

    it "limits the employee filter dropdown to employees in the viewer's scope" do
      outsider_role = create(:permission_role, business: business,
                             permissions: %w[view_requests approve_requests],
                             permission_scopes: { "view_requests" => "selected_branches" })
      branch_mgr = create(:user, business: business, permission_role: outsider_role)
      br = create(:branch, business: business).tap { |b| manage_branch!(branch_mgr, b) }
      in_scope = create(:user, business: business, first_name: "Inscope", last_name: "Report")
      create(:shift_assignment, user: in_scope, branch: br,
             shift: create(:shift, :fixed_time, business: business))
      sign_in branch_mgr

      get employee_requests_path
      expect(response.body).to include("Inscope Report")        # selectable in the picker
      expect(response.body).not_to include("Other Worker")      # out of this manager's scope
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Manager review: reject with reason + employee visibility
  # ──────────────────────────────────────────────────────────────
  describe "manager review" do
    let(:manager) do
      role = create(:permission_role, business: business,
                    permissions: %w[view_requests approve_requests])
      create(:user, business: business, permission_role: role)
    end

    before do
      # Shift-driven membership: `manager` manages `branch`, employee assigned there.
      manage_branch!(manager, branch)
      create(:shift_assignment, user: employee, branch: branch,
             shift: create(:shift, :fixed_time, business: business))
    end

    it "stores reviewer, time and reason on reject" do
      request = create(:employee_request, :early_leave, user: employee, status: :pending)
      sign_in manager

      patch reject_employee_request_path(request),
            params: { response_note: "Insufficient coverage that day" }

      request.reload
      expect(request).to be_rejected
      expect(request.reviewed_by).to eq(manager)
      expect(request.reviewed_at).to be_present
      expect(request.response_note).to eq("Insufficient coverage that day")
    end

    it "shows the rejection reason to the requesting employee" do
      request = create(:employee_request, :salary_advance, user: employee,
                       status: :rejected, reviewed_by: manager,
                       reviewed_at: Time.current, response_note: "Over the limit")
      sign_in employee

      get employee_request_path(request)
      expect(response.body).to include("Over the limit")
      expect(response.body).to include(I18n.t("requests.rejection_reason"))
    end
  end

  # ──────────────────────────────────────────────────────────────
  # On-behalf-of picker honours the approver's data scope
  # ──────────────────────────────────────────────────────────────
  describe "on-behalf-of employee scope" do
    let!(:unmanaged) { create(:user, business: business, first_name: "Unmanaged", last_name: "Person") }

    it "lets a business-wide approver pick and submit for any business employee" do
      role = create(:permission_role, business: business,
                    permissions: %w[view_requests approve_requests],
                    permission_scopes: { "approve_requests" => "all_branches" })
      wide_approver = create(:user, business: business, permission_role: role)
      sign_in wide_approver

      get new_employee_request_path
      expect(response.body).to include("Unmanaged Person") # appears in the picker

      expect {
        post employee_requests_path, params: {
          for_user_id: unmanaged.id,
          employee_request: {
            request_type: "early_leave", duration_minutes: 30,
            requested_for_date: Date.current.iso8601, reason: "Doctor",
            for_user_id: unmanaged.id
          }
        }
      }.to change { EmployeeRequest.where(user: unmanaged).count }.by(1)
    end

    it "blocks a branch-scoped approver from submitting for an out-of-scope employee" do
      role = create(:permission_role, business: business,
                    permissions: %w[view_requests approve_requests],
                    permission_scopes: { "approve_requests" => "selected_branches" })
      restricted = create(:user, business: business, permission_role: role)
      sign_in restricted

      # The out-of-scope target is rejected by resolve_for_user (falls back to the
      # approver), so crucially NO request is created for the unmanaged employee.
      expect {
        post employee_requests_path, params: {
          for_user_id: unmanaged.id,
          employee_request: {
            request_type: "early_leave", duration_minutes: 30,
            requested_for_date: Date.current.iso8601, reason: "Doctor",
            for_user_id: unmanaged.id
          }
        }
      }.not_to change { EmployeeRequest.where(user: unmanaged).count }
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Early-leave display: minutes + requested departure time
  # ──────────────────────────────────────────────────────────────
  describe "early-leave display" do
    it "shows requested minutes on the detail page" do
      request = create(:employee_request, :early_leave, user: employee,
                       duration_minutes: 45, requested_for_date: Date.current)
      get employee_request_path(request)
      expect(response.body).to include(I18n.t("requests.show.minutes_requested"))
      expect(response.body).to include("45")
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Requester self-service cancel
  # ──────────────────────────────────────────────────────────────
  describe "PATCH /employee_requests/:id/cancel" do
    it "lets the requester cancel their own pending request" do
      request = create(:employee_request, :early_leave, user: employee, status: :pending)

      patch cancel_employee_request_path(request), params: { cancellation_reason: "No longer needed" }

      expect(response).to redirect_to(employee_request_path(request))
      request.reload
      expect(request.status).to eq("cancelled")
      expect(request.cancelled_by).to eq(employee)
      expect(request.cancellation_reason).to eq("No longer needed")
    end

    it "does NOT let a different employee cancel someone else's pending request" do
      viewer_role = create(:permission_role, business: business, permissions: %w[view_requests],
                           permission_scopes: { "view_requests" => "all_branches" })
      other = create(:user, business: business, permission_role: viewer_role)
      sign_in other
      request = create(:employee_request, :early_leave, user: employee, status: :pending)

      patch cancel_employee_request_path(request), params: { cancellation_reason: "x" }

      expect(response).to redirect_to(root_path)
      expect(request.reload.status).to eq("pending")
    end

    it "does NOT let the requester cancel their own rejected request" do
      request = create(:employee_request, :early_leave, user: employee, status: :rejected,
                       reviewed_at: Time.current)

      patch cancel_employee_request_path(request), params: { cancellation_reason: "x" }

      expect(response).to redirect_to(root_path)
      expect(request.reload.status).to eq("rejected")
    end

    it "lets an approver cancel an already-approved request" do
      role = create(:permission_role, business: business, permissions: %w[view_requests approve_requests],
                    permission_scopes: { "view_requests" => "all_branches", "approve_requests" => "all_branches" })
      manager = create(:user, business: business, permission_role: role)
      sign_in manager
      request = create(:employee_request, :early_leave, user: employee, status: :approved,
                       reviewed_at: Time.current)

      patch cancel_employee_request_path(request), params: { cancellation_reason: "Approved by mistake" }

      expect(request.reload.status).to eq("cancelled")
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Bulk "Mark Selected as Paid"
  # ──────────────────────────────────────────────────────────────
  describe "PATCH /employee_requests/bulk_pay" do
    let(:accountant) { create(:user, :accountant, business: business) }

    def approved_advance(amount: 1_000.0)
      create(:employee_request, :salary_advance, :approved, amount: amount,
             user: create(:user, business: business))
    end

    context "as an accountant who can pay advances" do
      before { sign_in accountant }

      it "marks the selected advances as paid and creates Advances" do
        r1 = approved_advance(amount: 1_000.0)
        r2 = approved_advance(amount: 2_000.0)

        expect {
          patch bulk_pay_employee_requests_path,
                params: { request_ids: [r1.id, r2.id], paid_at: Date.current.iso8601 }
        }.to change(Advance, :count).by(2)

        expect(r1.reload).to be_paid
        expect(r2.reload).to be_paid
        expect(response).to redirect_to(employee_requests_path)
        expect(flash[:notice]).to be_present
      end

      it "records a bulk audit log entry" do
        r1 = approved_advance

        expect {
          patch bulk_pay_employee_requests_path,
                params: { request_ids: [r1.id], paid_at: Date.current.iso8601, notes: "Cash" }
        }.to change { AuditLog.where(action: "bulk_pay_advances").count }.by(1)

        expect(r1.reload.response_note).to eq("Cash")
      end

      it "pays valid advances and reports skipped ones on partial failure" do
        valid    = approved_advance(amount: 1_000.0)
        pending  = create(:employee_request, :salary_advance, amount: 500.0,
                          user: create(:user, business: business))

        patch bulk_pay_employee_requests_path,
              params: { request_ids: [valid.id, pending.id], paid_at: Date.current.iso8601 }

        expect(valid.reload).to be_paid
        expect(pending.reload).to be_pending
        expect(flash[:notice]).to be_present
        expect(flash[:alert]).to be_present # skipped notice
      end

      it "shows an alert when none of the selected requests are payable" do
        pending = create(:employee_request, :salary_advance, amount: 500.0,
                         user: create(:user, business: business))

        patch bulk_pay_employee_requests_path, params: { request_ids: [pending.id] }

        expect(pending.reload).to be_approved.or be_pending
        expect(flash[:alert]).to be_present
        expect(flash[:notice]).to be_blank
      end

      it "cannot pay advances belonging to another business (out of scope)" do
        other_business = create(:business)
        foreign = create(:employee_request, :salary_advance, :approved, amount: 900.0,
                         user: create(:user, business: other_business))

        expect {
          patch bulk_pay_employee_requests_path, params: { request_ids: [foreign.id] }
        }.not_to change(Advance, :count)

        expect(foreign.reload).to be_approved
      end
    end

    context "as an employee without pay_advances permission" do
      before { sign_in employee }

      it "is not authorized and does not pay" do
        advance = approved_advance

        expect {
          patch bulk_pay_employee_requests_path, params: { request_ids: [advance.id] }
        }.not_to change(Advance, :count)

        expect(response).to redirect_to(root_path)
        expect(flash[:alert]).to eq(I18n.t("flash.not_authorized"))
        expect(advance.reload).to be_approved
      end
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Retired "Mark All Paid" (F-A3): it authorized the class with the
  # instance-level pay? and could never run; bulk_pay is the bulk payment.
  # ──────────────────────────────────────────────────────────────
  describe "retired PATCH /employee_requests/mark_all_paid" do
    it "is no longer routed" do
      expect { Rails.application.routes.recognize_path("/employee_requests/mark_all_paid", method: :patch) }
        .to raise_error(ActionController::RoutingError)
      expect(Rails.application.routes.url_helpers).not_to respond_to(:mark_all_paid_employee_requests_path)
    end

    it "answers 404 to an owner and pays nothing" do
      owner   = create(:user, :owner, business: business)
      advance = create(:employee_request, :salary_advance, :approved, amount: 1_000.0,
                       user: create(:user, business: business))
      sign_in owner

      expect { patch "/employee_requests/mark_all_paid" }.not_to change(Advance, :count)

      expect(response).to have_http_status(:not_found)
      expect(advance.reload).to be_approved
    end
  end
end
