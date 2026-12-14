require "rails_helper"

# /api/v1 attendance record writes: manual entry, bulk entry, soft delete
# (Api::V1::AttendanceEntriesController over the attendance services).
RSpec.describe "API v1 — attendance entries", type: :request do
  around { |example| travel_to(Time.zone.local(2026, 12, 10, 12, 0, 0)) { example.run } }

  let(:business) { create(:business) }
  let(:branch_a) { create(:branch, business: business) }
  let(:branch_b) { create(:branch, business: business) }
  let(:today)    { BusinessDay.current(context: business) }

  def member_of(branch)
    biz = branch.business
    create(:user, business: biz).tap do |user|
      create(:shift_assignment, user: user, branch: branch, shift: create(:shift, :fixed_time, business: biz),
                                effective_from: today - 30)
    end
  end

  let!(:inside)  { member_of(branch_a) }
  let!(:outside) { member_of(branch_b) }

  # Manages and deletes attendance in branch A only.
  let(:manager) do
    api_user_with(business, :view_attendance, :manage_attendance, :delete_attendance).tap do |user|
      role = user.permission_role
      set_branch_scope!(role, :view_attendance, PermissionRole::ALL_BRANCHES)
      set_branch_scope!(role, :manage_attendance, PermissionRole::SELECTED_BRANCHES, branches: [ branch_a ])
      set_branch_scope!(role, :delete_attendance, PermissionRole::SELECTED_BRANCHES, branches: [ branch_a ])
    end
  end

  def entry(user, **over)
    { attendance_record: { user_id: user.id, work_date: (today - 1).iso8601, check_in: "09:00", check_out: "17:00" }.merge(over) }
  end

  describe "POST /api/v1/attendance_records (manual entry)" do
    before { sign_in manager }

    it "creates an audited record for an employee inside the entry scope" do
      expect { post "/api/v1/attendance_records", params: entry(inside), as: :json }
        .to change(AttendanceRecord, :count).by(1)

      expect_standard_success(:created)
      record = AttendanceRecord.find(api_data["id"])
      expect(record).to have_attributes(user_id: inside.id, work_date: today - 1, check_in_source: "admin_manual",
                                        created_by_id: manager.id)
      expect(api_data["check_in_at"]).to be_present
    end

    it "treats a check-out before the check-in as the next day (overnight)" do
      post "/api/v1/attendance_records", params: entry(inside, check_in: "20:00", check_out: "04:00"), as: :json

      expect_standard_success(:created)
      record = AttendanceRecord.find(api_data["id"])
      expect(record.check_out_at.to_date).to eq(record.check_in_at.to_date + 1)
    end

    it "answers an employee outside the entry scope with 404 and writes nothing" do
      expect { post "/api/v1/attendance_records", params: entry(outside), as: :json }
        .not_to change(AttendanceRecord, :count)
      expect_standard_error(:not_found, code: "not_found")
    end

    it "answers another business's employee with 404" do
      alien = member_of(create(:branch, business: create(:business)))
      post "/api/v1/attendance_records", params: entry(alien), as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST /api/v1/attendance_records/bulk" do
    before { sign_in manager }

    it "creates every row, or none when one row is invalid" do
      rows = [ entry(inside)[:attendance_record], entry(inside, work_date: (today - 2).iso8601)[:attendance_record] ]
      expect { post "/api/v1/attendance_records/bulk", params: { rows: rows }, as: :json }
        .to change(AttendanceRecord, :count).by(2)
      expect_standard_success(:created)
      expect(api_data).to include("created" => 2)

      bad = [ entry(inside, work_date: (today - 3).iso8601)[:attendance_record], entry(outside)[:attendance_record] ]
      expect { post "/api/v1/attendance_records/bulk", params: { rows: bad }, as: :json }
        .not_to change(AttendanceRecord, :count)
      expect_standard_error(:unprocessable_content, code: "validation_failed")
      expect(api_json.dig("error", "details").map { _1["field"] }).to include("rows.1")
    end

    it "answers a malformed or oversized body with 400" do
      post "/api/v1/attendance_records/bulk", params: { rows: "nope" }, as: :json
      expect_standard_error(:bad_request, code: "bad_request")

      post "/api/v1/attendance_records/bulk", params: { rows: [] }, as: :json
      expect(response).to have_http_status(:bad_request)
    end
  end

  describe "DELETE /api/v1/attendance_records/:id" do
    # The factory opens each record's own shift assignment at its branch.
    let!(:record_a) { create(:attendance_record, :checked_out, user: create(:user, business: business), branch: branch_a) }
    let!(:record_b) { create(:attendance_record, :checked_out, user: create(:user, business: business), branch: branch_b) }

    before { sign_in manager }

    it "soft-deletes a record inside the delete_attendance scope, with its audit entry" do
      delete "/api/v1/attendance_records/#{record_a.id}", params: { reason: "Duplicate punch" }, as: :json

      expect_standard_success
      expect(record_a.reload.deleted_at).to be_present
      expect(AuditLog.where(auditable: record_a, action: "delete_attendance")).to exist
    end

    it "refuses a record the manager can see but may not delete, and changes nothing" do
      delete "/api/v1/attendance_records/#{record_b.id}", as: :json

      expect_standard_error(:forbidden, code: "forbidden")
      expect(record_b.reload.deleted_at).to be_nil
    end

    # A deleted record leaves the policy scope (AttendanceRecordPolicy::Scope: active only).
    it "answers an already deleted record with 404" do
      delete "/api/v1/attendance_records/#{record_a.id}", as: :json
      delete "/api/v1/attendance_records/#{record_a.id}", as: :json
      expect_standard_error(:not_found, code: "not_found")
    end
  end

  it "refuses every write without manage_attendance" do
    viewer = api_user_with(business, :view_attendance, scopes: { "view_attendance" => "all_branches" })
    sign_in viewer

    expect { post "/api/v1/attendance_records", params: entry(inside), as: :json }.not_to change(AttendanceRecord, :count)
    expect_standard_error(:forbidden, code: "forbidden")

    post "/api/v1/attendance_records/bulk", params: { rows: [ entry(inside)[:attendance_record] ] }, as: :json
    expect(response).to have_http_status(:forbidden)
  end
end
