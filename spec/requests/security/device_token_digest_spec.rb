require "rails_helper"

# Biometric device tokens (P2-4, expand step):
# - devices are authenticated by the SHA-256 digest of the presented token;
# - a token is shown once, on the response that issues it (create / regenerate),
#   and never again; the device page shows no token;
# - rows written before the digest existed still authenticate (and get their
#   digest filled in), so installed devices keep working;
# - the punch endpoint is rate limited per device, and failed authentications
#   per IP — without ever refusing a valid token because of other failures.
RSpec.describe "Biometric device tokens", type: :request do
  let(:business) { create(:business) }
  let(:branch)   { create(:branch, business: business) }
  let(:manager)  { api_user_with(business, :manage_devices) }

  def punch(token: nil, header: "Authorization", ip: "10.1.1.1")
    headers = { "REMOTE_ADDR" => ip }
    headers[header] = header == "Authorization" ? "Bearer #{token}" : token if token
    post "/api/v1/attendance/punch", params: { employee_code: "NOPE", timestamp: Time.current.iso8601 },
                                     headers: headers, as: :json
  end

  def issued_token_on_page
    response.body[%r{data-testid="issued-device-token"[^>]*>([^<]+)</code>}, 1]
  end

  describe "issuing" do
    before { sign_in manager }

    it "shows a new device's token once, stores only its digest for lookup, and never shows it again" do
      post admin_biometric_devices_path, params: { biometric_device: { name: "Front door", branch_id: branch.id } }
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")

      token  = issued_token_on_page
      device = business.biometric_devices.find_by!(name: "Front door")
      expect(token).to be_present
      expect(device.token_digest).to eq(Digest::SHA256.hexdigest(token))

      get admin_biometric_device_path(device)
      expect(response.body).not_to include(token)
      expect(response.body).to include('data-testid="device-token-hidden"')
    end

    it "shows a regenerated token once; the old token stops working and the new one works" do
      device = create(:biometric_device, business: business, branch: branch)
      old_token = device.issued_token

      patch regenerate_token_admin_biometric_device_path(device)
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      new_token = issued_token_on_page
      expect(new_token).to be_present
      expect(new_token).not_to eq(old_token)
      expect(device.reload.token_digest).to eq(Digest::SHA256.hexdigest(new_token))

      get admin_biometric_device_path(device)
      expect(response.body).not_to include(new_token)

      punch(token: old_token)
      expect(response).to have_http_status(:unauthorized)
      punch(token: new_token)
      expect(response).not_to have_http_status(:unauthorized)
    end

    it "offers regeneration outside Turbo, with a confirmation" do
      device = create(:biometric_device, business: business)
      get admin_biometric_device_path(device)

      form = Nokogiri::HTML(response.body).at_css("form[action='#{regenerate_token_admin_biometric_device_path(device)}']")
      expect(form["data-turbo"]).to eq("false")
      expect(form["data-controller"]).to eq("submit-confirmation")
      expect(form["data-submit-confirmation-message-value"]).to eq(I18n.t("admin.biometric_devices.show.regenerate_confirm"))
    end
  end

  describe "device authentication" do
    let!(:device) { create(:biometric_device, business: business, branch: branch) }
    let(:token)   { device.issued_token }

    it "accepts the token as a Bearer header or X-Device-Token" do
      punch(token: token)
      expect(response).not_to have_http_status(:unauthorized)
      punch(token: token, header: "X-Device-Token")
      expect(response).not_to have_http_status(:unauthorized)
      expect(device.reload.last_seen_at).to be_present
    end

    it "refuses an unknown, blank or missing token" do
      [ "wrong-token", "", nil ].each do |value|
        punch(token: value)
        expect(response).to have_http_status(:unauthorized)
      end
    end

    it "refuses the token of an inactive device" do
      device.update!(active: false)
      punch(token: token)
      expect(response).to have_http_status(:unauthorized)
    end

    it "looks the device up by digest" do
      device.update_column(:token, "replaced-plaintext") # the plaintext column no longer matches
      punch(token: token)
      expect(response).not_to have_http_status(:unauthorized)
    end

    it "still authenticates a device written before the digest existed, and fills its digest in" do
      device.update_column(:token_digest, nil)
      punch(token: token)

      expect(response).not_to have_http_status(:unauthorized)
      expect(device.reload.token_digest).to eq(Digest::SHA256.hexdigest(token))
    end

    it "never writes the token to the log" do
      io  = StringIO.new
      tap = ActiveSupport::Logger.new(io)
      Rails.logger.broadcast_to(tap)
      begin
        punch(token: token)
        punch(token: token, header: "X-Device-Token")
        punch(token: "#{token}-wrong")
      ensure
        Rails.logger.stop_broadcasting_to(tap)
      end

      expect(io.string).not_to include(token)
    end
  end

  describe "rate limits" do
    let!(:device) { create(:biometric_device, business: business, branch: branch) }

    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original
    end

    it "answers repeated failed authentications from one IP with 429 after the limit" do
      Api::V1::BiometricBaseController::FAILED_AUTH_LIMIT.times { punch(token: "guess") }
      expect(response).to have_http_status(:unauthorized)

      punch(token: "guess")
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"]).to eq(5.minutes.to_i.to_s)
    end

    it "never refuses a valid token because of other failures from the same IP" do
      (Api::V1::BiometricBaseController::FAILED_AUTH_LIMIT + 5).times { punch(token: "stale-device") }

      punch(token: device.issued_token)
      expect(response).not_to have_http_status(:too_many_requests)
      expect(response).not_to have_http_status(:unauthorized)
    end

    it "limits requests per device" do
      key = "rate-limit:api/v1/punches:device:#{device.id}"
      Rails.cache.increment(key, Api::V1::BiometricBaseController::DEVICE_REQUESTS_PER_MINUTE, expires_in: 1.minute)

      punch(token: device.issued_token)
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"]).to eq(1.minute.to_i.to_s)
    end
  end
end
