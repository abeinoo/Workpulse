require "rails_helper"

# POST /inventory/stock_counts/:stock_count_id/submissions — the counting
# screen's auto-save. JSON only (never a redirect), the same authorization as
# the count sheet (StockCountPolicy#update?, the warehouse's counting scope),
# and the service's rules: server-side time and baseline, a changed quantity
# saved as a new submission (latest wins), idempotent retries.
RSpec.describe "Stock count submissions (auto-save)", type: :request do
  let(:business)  { create(:business) }
  let!(:warehouse) { business.warehouses.create!(name: "Main") }
  let!(:annex)    { business.warehouses.create!(name: "Annex") }
  let!(:shampoo)  { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10) }
  let(:counter)   { user_with_stock_permissions(business, :view_stock_count_reports, :manage_stock_counts, name: "Counter") }
  let(:count)     { record_stock_count!(business: business, warehouse: warehouse, counter: counter, lines: []) }
  let(:item)      { count.items.find_by!(product: shampoo) }

  before do
    r = business.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
    r.items.build(product: shampoo, quantity: 20, unit_cost: 10)
    Inventory::GoodsReceiptPoster.new(r).call
  end

  def submit(as:, **params)
    sign_in as
    post inventory_stock_count_submissions_path(count), params: { item_id: item.id, **params }, as: :json
    response.parsed_body
  end

  it "saves the quantity with the server's baseline and returns the stored row" do
    body = submit(as: counter, counted_quantity: "18", client_request_id: "r1", expected_revision: 0,
                  system_quantity: "999", counted_at: "2020-01-01T00:00:00Z")   # client values are ignored
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/json")
    expect(body).to include("ok" => true, "replayed" => false)
    expect(body["item"]).to include("id" => item.id, "counted_quantity" => "18", "system_quantity" => "20",
                                    "difference" => "-2", "difference_sign" => -1, "revision" => 1, "physical" => true,
                                    "counted_by" => counter.full_name)
    expect(item.reload).to have_attributes(counted_quantity: 18, system_quantity: 20)
    expect(item.counted_at).to be_within(1.minute).of(Time.current)
  end

  it "replays a retried request and acknowledges the same quantity, without duplicates" do
    submit(as: counter, counted_quantity: "18", client_request_id: "r1")
    expect { submit(as: counter, counted_quantity: "18", client_request_id: "r1") }.not_to change(StockCountSubmission, :count)
    expect(response.parsed_body).to include("ok" => true, "replayed" => true)
  end

  it "saves a changed quantity as a new submission and returns only the latest count" do
    submit(as: counter, counted_quantity: "30", client_request_id: "r1")
    body = submit(as: counter, counted_quantity: "28", client_request_id: "r2", expected_revision: 1)
    expect(response).to have_http_status(:ok)
    expect(body["item"]).to include("counted_quantity" => "28", "difference" => "+8", "revision" => 2)
    expect(body["item"].keys).not_to include("previous_quantity", "history", "submissions")   # latest only
    expect(item.submissions.pluck(:revision, :kind, :counted_quantity)).to eq([ [ 1, "count", 30 ], [ 2, "recount", 28 ] ])
  end

  it "ignores any recount flag or reason a client sends" do
    submit(as: counter, counted_quantity: "30")
    submit(as: counter, counted_quantity: "28", expected_revision: 1, recount: true, reason: "anything")
    expect(response).to have_http_status(:ok)
    expect(item.reload.counted_quantity).to eq(28)
  end

  # Regression (dev, 2026-11-30): a database that still held the dropped
  # recount-reason check refused the second submission with PG::CheckViolation
  # and the endpoint answered an HTML 500 — shown as "server unreachable".
  it "answers a database refusal as JSON (not saved, reported), writing nothing" do
    submit(as: counter, counted_quantity: "30")
    allow_any_instance_of(Inventory::StockCountSubmissionWriter).to receive(:write!)
      .and_raise(ActiveRecord::CheckViolation.new("violates check constraint \"stock_count_submissions_recount_reason_check\""))
    expect(Rails.error).to receive(:report).with(an_instance_of(ActiveRecord::CheckViolation), hash_including(handled: true))

    body = submit(as: counter, counted_quantity: "28", expected_revision: 1)
    expect(response).to have_http_status(:internal_server_error)
    expect(response.media_type).to eq("application/json")
    expect(body).to include("ok" => false, "code" => "save_failed", "error" => I18n.t("inventory.stock_counts.errors.save_failed"))
    expect(item.reload.counted_quantity).to eq(30)
    expect(item.submissions.count).to eq(1)
  end

  it "stores a changed quantity (kind recount) with no reason at all" do
    submit(as: counter, counted_quantity: "30")
    submit(as: counter, counted_quantity: "28", expected_revision: 1)
    expect(response).to have_http_status(:ok)
    expect(item.submissions.last).to have_attributes(kind: "recount", counted_quantity: 28)
    expect(StockCountSubmission.column_names).not_to include("reason")
  end

  it "answers 409 with the stored row when the revision is stale" do
    submit(as: counter, counted_quantity: "18", client_request_id: "r1")
    body = submit(as: counter, counted_quantity: "15", client_request_id: "r2", expected_revision: 0)
    expect(response).to have_http_status(:conflict)
    expect(body).to include("ok" => false, "code" => "stale")
    expect(body["item"]).to include("counted_quantity" => "18", "revision" => 1)
    expect(item.submissions.count).to eq(1)
  end

  it "answers 422 with the message for an invalid quantity" do
    body = submit(as: counter, counted_quantity: "2.5")
    expect(response).to have_http_status(:unprocessable_entity)
    expect(body).to include("ok" => false, "code" => "invalid")
    expect(body["error"]).to include("SH-1")
  end

  it "refuses (403, StockCountPolicy#update?) once the count is no longer editable" do
    expect(submit(as: counter, counted_quantity: "18")["ok"]).to be(true)
    complete_stock_count!(count, counter)
    body = submit(as: counter, counted_quantity: "17", expected_revision: 1)
    expect(response).to have_http_status(:forbidden)
    expect(body["ok"]).to be(false)
    expect(item.reload.submissions.count).to eq(1)
  end

  describe "authorization (JSON, never a redirect)" do
    it "refuses a user who may only view counts" do
      viewer = user_with_stock_permissions(business, :view_stock_count_reports, name: "Viewer")
      body = submit(as: viewer, counted_quantity: "18")
      expect(response).to have_http_status(:forbidden)
      expect(body).to include("ok" => false, "code" => "forbidden")
      expect(StockCountSubmission.count).to eq(0)
    end

    it "refuses a user without any inventory access" do
      nobody = create(:user, business: business)
      submit(as: nobody, counted_quantity: "18")
      expect(response).to have_http_status(:forbidden)
      expect(response.media_type).to eq("application/json")
    end

    it "hides a count in a warehouse outside the counter's scope" do
      elsewhere = user_with_stock_permissions(business, :view_stock_count_reports, :manage_stock_counts,
                                              name: "Annex counter", warehouses: [ annex ])
      submit(as: elsewhere, counted_quantity: "18")
      expect(response).to have_http_status(:not_found)
      expect(StockCountSubmission.count).to eq(0)
    end

    it "hides another business's count" do
      outsider = create(:user, :owner, business: create(:business))
      submit(as: outsider, counted_quantity: "18")
      expect(response).to have_http_status(:not_found)
      expect(StockCountSubmission.count).to eq(0)
    end

    it "refuses an item of another count" do
      other = record_stock_count!(business: business, warehouse: warehouse, counter: counter, lines: [])
      sign_in counter
      post inventory_stock_count_submissions_path(count), params: { item_id: other.items.first.id, counted_quantity: "1" }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["code"]).to eq("not_found")
    end

    it "answers 401 to a signed-out request" do
      post inventory_stock_count_submissions_path(count), params: { item_id: item.id, counted_quantity: "18" }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
