require "rails_helper"

# Nothing that signs a person in, and no phone number, is kept or logged
# anywhere by phone sign-in (docs/architecture/phone_otp_sign_in.md §10, §12).
RSpec.describe "Phone sign-in leakage", type: :request do
  include ActiveJob::TestHelper

  TABLES = %w[verification_challenges messaging_deliveries api_sessions api_access_tokens api_refresh_tokens audit_logs
              phone_sign_in_switch_events phone_session_generation_events user_phone_session_generation_events].freeze

  let(:number) { "+201012345678" }
  let(:log)    { StringIO.new }
  let(:user)   { phone_user!(number, status: "verified", business: create(:business, phone_country: "EG")) }

  # Everything the application logs while the block runs.
  def logging(level)
    loggers = [ Rails, ActiveRecord::Base, ActiveJob::Base, ActionController::Base ]
    originals = loggers.map(&:logger)
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(log, level: level))
    loggers.each { |target| target.logger = logger }
    yield
  ensure
    loggers.zip(originals) { |target, original| target.logger = original }
  end

  def stored
    TABLES.flat_map { |table| ActiveRecord::Base.connection.select_values("SELECT row_to_json(t)::text FROM #{table} t") }.join("\n")
  end

  # A start, a wrong code, a sign-in in the browser and one to tokens, a use and
  # a logout; returns every secret that was handed out.
  def whole_flow
    token, code = request_phone_code(number)
    verify_phone_session(token, code == "123456" ? "654321" : "123456")
    verify_phone_session(token, code)
    csrf = response.parsed_body.dig("data", "csrf_token")
    credential = cookies[phone_cookie_name]
    get "/api/v1/me", as: :json

    travel 61.seconds
    token, second = request_phone_code(number)
    verify_phone_tokens(token, second)
    pair = response.parsed_body.fetch("data").values_at("access_token", "refresh_token")
    delete "/api/v1/auth/phone_otp/session", headers: phone_write_headers(csrf), as: :json
    [ code, second, credential, csrf, *pair ].tap { |secrets| expect(secrets).to all(be_present) }
  end

  before do
    create_phone_switch!(enabled: true)
    user
  end

  it "keeps codes, credentials, CSRF tokens and tokens out of the database, the debug log, jobs and reports" do
    reports = []
    allow(Rails.error).to receive(:report) { |error, **options| reports << "#{error.message} #{options.inspect}" }
    jobs = []
    subscriber = ActiveSupport::Notifications.subscribe("enqueue.active_job") { |*, payload| jobs << payload[:job].serialize.inspect }
    secrets = logging(:debug) { whole_flow }

    expect(jobs).not_to be_empty
    expect(log.string).to include("phone_otps") | include("PhoneOtps") # control: the requests were logged
    { "database" => stored, "log" => log.string, "jobs" => jobs.join, "reports" => reports.join }.each do |place, text|
      secrets.each_with_index { |secret, index| expect(text.include?(secret)).to be(false), "secret #{index} found in the #{place}" }
    end
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  it "keeps the phone number out of the production-level log and every stored row of the flow" do
    logging(:info) { whole_flow }
    expect(log.string).to include("PhoneOtps")
    expect(log.string).not_to include("1012345678")
    expect(stored).not_to include("1012345678")
  end
end
