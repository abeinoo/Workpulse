require "rails_helper"

# Attendance management writes are limited to the employees the writing
# permission's own scope reaches — manage_attendance for edits and imports,
# delete_attendance for deletion — never the (possibly wider) view_attendance
# scope, and never view_attendance alone. Employee self-service (check-in /
# check-out) is unchanged. A refused write changes nothing.
RSpec.describe "Attendance management scope", type: :request do
  # Pinned to midday: the :checked_out factory checks out at 17:00 but checks in
  # 2 hours before "now"; a run between ~19:30 and midnight UTC moved the edited
  # check-in (now - 2h - 30min) past the check-out, and the edit was (correctly)
  # refused.
  around { |example| travel_to(Time.zone.local(2026, 12, 10, 12, 0, 0)) { example.run } }

  let(:business) { create(:business) }
  let(:branch_a) { create(:branch, business: business) }
  let(:branch_b) { create(:branch, business: business) }

  # Each factory record opens a current shift assignment, so its employee is a
  # member of that branch.
  let!(:record_a) { create(:attendance_record, :checked_out, user: create(:user, business: business), branch: branch_a) }
  let!(:record_b) { create(:attendance_record, :checked_out, user: create(:user, business: business), branch: branch_b) }

  # Sees every branch, manages (and deletes in) branch A only.
  let(:manager) do
    api_user_with(business, :view_attendance, :manage_attendance, :delete_attendance).tap do |user|
      role = user.permission_role
      set_branch_scope!(role, :view_attendance, PermissionRole::ALL_BRANCHES)
      set_branch_scope!(role, :manage_attendance, PermissionRole::SELECTED_BRANCHES, branches: [ branch_a ])
      set_branch_scope!(role, :delete_attendance, PermissionRole::SELECTED_BRANCHES, branches: [ branch_a ])
    end
  end

  let(:viewer) do
    api_user_with(business, :view_attendance).tap do |user|
      set_branch_scope!(user.permission_role, :view_attendance, PermissionRole::ALL_BRANCHES)
    end
  end

  let(:new_check_in) { (record_b.check_in_at - 30.minutes).iso8601 }

  def edit_params(record) = { attendance_record: { check_in_at: (record.check_in_at - 30.minutes).iso8601, reason: "Fix" } }

  def unchanged?(record)
    before = record.attributes.slice("check_in_at", "check_out_at", "status", "deleted_at")
    record.reload.attributes.slice("check_in_at", "check_out_at", "status", "deleted_at") == before &&
      record.attendance_adjustments.none?
  end

  shared_examples "a scoped edit" do |path_for|
    it "edits a record inside the manage_attendance scope" do
      sign_in manager
      original = record_a.check_in_at

      public_send(:patch, instance_exec(record_a, &path_for), params: edit_params(record_a))

      expect(record_a.reload.check_in_at).to be < original
      expect(record_a.attendance_adjustments.count).to eq(1)
    end

    it "refuses a record the manager can see but not manage, and changes nothing" do
      sign_in manager
      record_b.reload

      public_send(:patch, instance_exec(record_b, &path_for), params: edit_params(record_b))

      expect(unchanged?(record_b)).to be(true)
      expect(flash[:notice]).to be_nil
    end

    it "refuses view_attendance alone" do
      sign_in viewer
      record_a.reload

      public_send(:patch, instance_exec(record_a, &path_for), params: edit_params(record_a))

      expect(unchanged?(record_a)).to be(true)
    end

    it "refuses another business's record" do
      foreign = create(:attendance_record, :checked_out)
      sign_in manager

      public_send(:patch, instance_exec(foreign, &path_for), params: edit_params(foreign))

      expect(unchanged?(foreign)).to be(true)
    end
  end

  describe "PATCH /attendance_records/:id (web)" do
    include_examples "a scoped edit", ->(record) { "/attendance_records/#{record.id}" }
  end

  describe "PATCH /admin/attendance_records/:id (admin)" do
    include_examples "a scoped edit", ->(record) { "/admin/attendance_records/#{record.id}" }
  end

  describe "PATCH /api/v1/attendance_records/:id (API)" do
    include_examples "a scoped edit", ->(record) { "/api/v1/attendance_records/#{record.id}" }

    it "answers an out-of-scope edit 403 in the legacy envelope" do
      sign_in manager

      patch "/api/v1/attendance_records/#{record_b.id}", params: edit_params(record_b), as: :json

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "DELETE /attendance_records/:id (web)" do
    it "deletes a record inside the delete_attendance scope" do
      sign_in manager

      delete "/attendance_records/#{record_a.id}", params: { deletion_notes: "Duplicate" }

      expect(record_a.reload.deleted_at).to be_present
    end

    it "refuses a record outside the delete_attendance scope and deletes nothing" do
      sign_in manager
      record_b.reload

      delete "/attendance_records/#{record_b.id}", params: { deletion_notes: "Duplicate" }

      expect(unchanged?(record_b)).to be(true)
    end
  end

  describe "the records list" do
    it "offers Edit only for records inside the manage_attendance scope" do
      sign_in manager

      get "/attendance_records"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("/attendance_records/#{record_a.id}/edit")
      expect(response.body).not_to include("/attendance_records/#{record_b.id}/edit")
      expect(response.body).to include("/attendance_records/#{record_b.id}\"")
    end
  end

  describe "the edit form" do
    it "is refused for a record outside the manage_attendance scope" do
      sign_in manager

      get "/attendance_records/#{record_b.id}/edit"

      expect(response).not_to have_http_status(:ok)
    end
  end

  describe "biometric CSV import (admin)" do
    def upload(user)
      sign_in user
      csv = "employee_code,time\n" \
            "#{record_b.user.employee_code},#{(record_b.work_date - 1).strftime('%Y-%m-%d')} 09:00:00\n" \
            "#{record_b.user.employee_code},#{(record_b.work_date - 1).strftime('%Y-%m-%d')} 17:00:00\n" \
            "#{record_a.user.employee_code},#{(record_a.work_date - 1).strftime('%Y-%m-%d')} 09:00:00\n" \
            "#{record_a.user.employee_code},#{(record_a.work_date - 1).strftime('%Y-%m-%d')} 17:00:00\n"
      file = Rack::Test::UploadedFile.new(StringIO.new(csv), "text/csv", original_filename: "punches.csv")
      post "/admin/attendance_imports", params: { file: file }
      AttendanceImportLog.order(:id).last
    end

    it "accepts employees inside the manage_attendance scope and marks the rest invalid" do
      import = upload(manager)

      codes = import.valid_preview_rows.map { |row| row["employee_code"] }
      expect(codes).to contain_exactly(record_a.user.employee_code)
    end

    it "imports only employees inside the confirming user's scope" do
      import = upload(manager)

      expect { patch "/admin/attendance_imports/#{import.id}/confirm" }
        .not_to change { AttendanceRecord.where(user: record_b.user).count }
      expect(AttendanceRecord.where(user: record_a.user, work_date: record_a.work_date - 1)).to exist
    end

    it "re-checks the scope at confirmation, whoever uploaded the file" do
      owner_import = upload(create(:user, :owner, business: business))
      expect(owner_import.valid_preview_rows.size).to eq(2)

      sign_in manager
      expect { patch "/admin/attendance_imports/#{owner_import.id}/confirm" }
        .not_to change { AttendanceRecord.where(user: record_b.user).count }
    end
  end

  describe "employee self-service" do
    it "still lets an employee without management permissions check in at their own branch" do
      employee = create(:user, business: business, allow_mobile_attendance: true)
      shift = create(:shift, :fixed_time, business: business)
      create(:shift_assignment, user: employee, branch: branch_a, shift: shift, effective_from: 1.month.ago.to_date)
      sign_in employee

      expect { post "/api/v1/attendance/check_in", params: { branch_id: branch_a.id }, as: :json }
        .to change { AttendanceRecord.where(user: employee).count }.by(1)
    end

    it "never lets an employee edit their own record" do
      employee = record_a.user
      sign_in employee
      record_a.reload

      patch "/api/v1/attendance_records/#{record_a.id}", params: edit_params(record_a), as: :json

      expect(response).to have_http_status(:forbidden)
      expect(unchanged?(record_a)).to be(true)
    end
  end
end
