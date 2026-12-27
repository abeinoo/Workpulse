require "rails_helper"

RSpec.describe "API public business directory", type: :request do
  let!(:open_salon)   { registration_business(name: "Gedo Salon") }
  let!(:closed_salon) { create(:business, name: "Gedo Spa") }

  def search(q, **params)
    get "/api/v1/business_directory", params: { q: q, **params }
  end

  it "finds every active business by name, accepting join requests or not, without a session" do
    create(:business, name: "Elsewhere")
    search("gedo")

    expect(response).to have_http_status(:ok)
    expect(join_json["data"].map { |b| b["name"] }).to eq([ "Gedo Salon", "Gedo Spa" ])
    expect(join_json["data"].map { |b| b["accepting_requests"] }).to eq([ true, false ])
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  it "returns only the approved public fields, with an opaque id" do
    create(:branch, business: open_salon, active: true)
    create(:branch, business: open_salon, active: false)
    owner = create(:user, :owner, business: open_salon, first_name: "Private", email: "owner@example.test")
    search("Gedo Salon")

    entry = join_json["data"].sole
    expect(entry.keys).to match_array(%w[id name branch_count accepting_requests logo_url])
    expect(entry["branch_count"]).to eq(1)
    expect(entry["logo_url"]).to be_nil
    expect(entry["id"]).not_to eq(open_salon.id.to_s)
    expect(OrganizationAccess::BusinessDirectory.find(entry["id"])).to eq(open_salon)
    expect(response.body).not_to include(owner.email, "Private", open_salon.currency)
  end

  it "leaves out deactivated businesses" do
    closed_salon.update!(active: false)
    search("gedo")
    expect(join_json["data"].map { |b| b["name"] }).to eq([ "Gedo Salon" ])
  end

  it "refuses a query shorter than two characters, so the tenant list is never handed out" do
    search("g")
    expect(response).to have_http_status(:unprocessable_content)
    expect(join_json.dig("error", "details", 0, "field")).to eq("q")
    search("  ")
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "treats LIKE wildcards in the query as text" do
    search("%_")
    expect(join_json["data"]).to be_empty
  end

  it "paginates" do
    3.times { |i| create(:business, name: "Paged Salon #{i}") }
    search("paged", per_page: 2)
    expect(join_json["data"].size).to eq(2)
    expect(join_json.dig("meta", "pagination")).to include("page" => 1, "total" => 3, "total_pages" => 2, "next_page" => 2)

    search("paged", per_page: 2, page: 2)
    expect(join_json["data"].map { |b| b["name"] }).to eq([ "Paged Salon 2" ])
    search("paged", per_page: 500)
    expect(join_json.dig("meta", "pagination", "per_page")).to eq(50)
  end

  it "keeps the page to a fixed number of queries (no query per business)" do
    5.times { |i| create(:branch, business: create(:business, name: "Count Salon #{i}")) }
    queries = 0
    counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" || payload[:sql].start_with?("SAVEPOINT", "RELEASE") }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { search("count salon") }
    expect(join_json["data"].size).to eq(5)
    expect(queries).to be <= 5
  end

  describe "logos" do
    it "serves a raster logo through the API path, sandboxed" do
      open_salon.logo.attach(io: Rails.root.join("spec/fixtures/files/test_image.png").open, filename: "logo.png", content_type: "image/png")
      search("Gedo Salon")
      logo_url = join_json["data"].sole["logo_url"]
      expect(logo_url).to start_with("/api/v1/business_directory/")

      get logo_url
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("image/png")
      expect(response.headers["Content-Security-Policy"]).to include("sandbox")
      expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
    end

    it "never serves an SVG logo, and 404s an unknown or tampered id" do
      open_salon.logo.attach(io: StringIO.new("<svg xmlns='http://www.w3.org/2000/svg'><script>alert(1)</script></svg>"),
                             filename: "logo.svg", content_type: "image/svg+xml")
      search("Gedo Salon")
      expect(join_json["data"].sole["logo_url"]).to be_nil

      get "/api/v1/business_directory/#{directory_id(open_salon)}/logo"
      expect(response).to have_http_status(:not_found)
      get "/api/v1/business_directory/#{open_salon.id}/logo"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "rate limiting" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original
    end

    it "allows 120 searches per 15 minutes per IP, then answers 429" do
      120.times { get "/api/v1/business_directory", params: { q: "gedo" }, headers: { "REMOTE_ADDR" => "10.0.0.7" } }
      expect(response).to have_http_status(:ok)

      get "/api/v1/business_directory", params: { q: "gedo" }, headers: { "REMOTE_ADDR" => "10.0.0.7" }
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"]).to eq(15.minutes.to_i.to_s)

      get "/api/v1/business_directory", params: { q: "gedo" }, headers: { "REMOTE_ADDR" => "10.0.0.8" }
      expect(response).to have_http_status(:ok)
    end
  end
end
