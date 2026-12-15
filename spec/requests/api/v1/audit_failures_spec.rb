require "rails_helper"

# /api/v1/audit_failures — the R3.1 dashboard, read-only, operational fields only.
RSpec.describe "API v1 — audit failures", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let(:monitor)  { api_user_with(business, :monitor_audit_failures) }
  let(:outsider) { api_user_with(business, :manage_roles) }

  let(:secret_payload) do
    { "changes" => { "base_salary" => [ "4111.25", "5999.75" ] }, "metadata" => { "reason" => "SECRET-PERSONAL-NOTE" } }
  end

  def event_for(in_business, **attrs)
    create(:pending_audit_event, actor: create(:user, business: in_business), payload: secret_payload, **attrs)
  end

  let!(:pending)   { event_for(business, attempted_at: 2.hours.ago) }
  let!(:escalated) do
    event_for(business, attempted_at: 1.hour.ago, attempts: 3, consecutive_failures: 3, escalated_at: 30.minutes.ago,
                        last_error: "ActiveRecord::InvalidForeignKey", last_error_details: { "sqlstate" => "23503" })
  end
  let!(:foreign) { event_for(other, attempts: 3, consecutive_failures: 3, escalated_at: 1.hour.ago) }

  it "refuses the list without monitor_audit_failures (403)" do
    sign_in outsider
    get "/api/v1/audit_failures"
    expect_standard_error(:forbidden, code: "forbidden")
  end

  it "does not find an event without the permission" do
    sign_in outsider
    get "/api/v1/audit_failures/#{pending.id}"
    expect_standard_error(:not_found, code: "not_found")
  end

  it "lists the business's unresolved events with counts, never the payload or another business's" do
    sign_in monitor
    get "/api/v1/audit_failures", params: { page: 1, per_page: 10 }
    expect_standard_success
    expect(api_data.map { _1["id"] }).to eq([ escalated.id, pending.id ])
    expect(api_data.first).to include("status" => "escalated", "last_error" => "ActiveRecord::InvalidForeignKey",
                                      "last_error_details" => { "sqlstate" => "23503" })
    expect(response.parsed_body.dig("meta", "counts")).to eq("open" => 2, "escalated" => 1, "resolved" => 0)
    expect(response.body).not_to include("SECRET-PERSONAL-NOTE", "5999.75", "payload", "entry_key")
  end

  it "filters by status" do
    sign_in monitor
    get "/api/v1/audit_failures", params: { status: "escalated" }
    expect(api_data.map { _1["id"] }).to eq([ escalated.id ])
  end

  it "refuses an unknown status with 400" do
    sign_in monitor
    get "/api/v1/audit_failures", params: { status: "everything" }
    expect_standard_error(:bad_request, code: "bad_request")
  end

  it "shows an event with its attempts, without the payload" do
    sign_in monitor
    get "/api/v1/audit_failures/#{escalated.id}"
    expect_standard_success
    expect(api_data).to include("id" => escalated.id, "attempts" => 3, "attempt_records" => [])
    expect(response.body).not_to include("SECRET-PERSONAL-NOTE", "5999.75")
  end

  it "is a 404 for another business's event" do
    sign_in monitor
    get "/api/v1/audit_failures/#{foreign.id}"
    expect_standard_error(:not_found, code: "not_found")
  end

  it "is open to the owner without the permission" do
    sign_in create(:user, :owner, business: business)
    get "/api/v1/audit_failures"
    expect_standard_success
  end
end
