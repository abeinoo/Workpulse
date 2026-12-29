require "rails_helper"
require "rake"

# Deployment::WhatsappReadiness / messaging:whatsapp:readiness
# (docs/operations/whatsapp_otp_activation.md §3). Read-only; Meta is replaced
# at the transport, every credential is a per-run placeholder.
RSpec.describe Deployment::WhatsappReadiness do
  let(:adapter) { Messaging::Adapters::MetaWhatsapp }
  let(:secrets) { [ MetaWhatsappHelpers::META_TEST_ACCESS_TOKEN, MetaWhatsappHelpers::META_TEST_SECRET, MetaWhatsappHelpers::META_TEST_VERIFY_TOKEN ] }

  def by_name(checks) = checks.to_h { |check| [ check.name, check ] }
  def text(checks) = checks.map(&:to_s).join("\n")

  # The Graph API as the readiness report reads it.
  def graph(phone_ids: [ "100000000000001" ], tier: "TIER_250", subscribed: 1, templates: nil, token_valid: true)
    templates ||= [
      { "name" => "test_auth_template", "language" => "en_US", "status" => "APPROVED", "category" => "AUTHENTICATION",
        "components" => [ { "type" => "FOOTER", "code_expiration_minutes" => 10 } ] },
      { "name" => "test_auth_template", "language" => "ar", "status" => "APPROVED", "category" => "AUTHENTICATION",
        "components" => [ { "type" => "BUTTONS", "buttons" => [ { "type" => "URL", "url" => "https://www.whatsapp.com/otp/code/?otp_type=COPY_CODE&code_expiration_minutes=10&code=otp{{1}}" } ] } ] }
    ]
    lambda do |request|
      body = case request.uri.path
      when %r{/debug_token\z} then { "data" => { "type" => "SYSTEM_USER", "is_valid" => token_valid, "expires_at" => 0,
                                                        "scopes" => %w[whatsapp_business_messaging whatsapp_business_management] } }
      when %r{/phone_numbers\z} then { "data" => phone_ids.map { |id| { "id" => id, "display_phone_number" => "+20 10 0000 0999",
                                                                               "status" => "CONNECTED", "quality_rating" => "GREEN",
                                                                               "messaging_limit_tier" => tier } } }
      when %r{/message_templates\z} then { "data" => templates }
      when %r{/subscribed_apps\z} then { "data" => Array.new(subscribed) { { "whatsapp_business_api_data" => { "name" => "3asb" } } } }
      end
      adapter::HttpResponse.new(code: 200, body: JSON.generate(body))
    end
  end

  def configured!(budget: 200)
    stub_meta_sending_configuration
    allow(Rails.application.credentials).to receive(:dig).with(:messaging, :meta_whatsapp).and_return(
      access_token: MetaWhatsappHelpers::META_TEST_ACCESS_TOKEN, phone_number_id: "100000000000001",
      app_secret: MetaWhatsappHelpers::META_TEST_SECRET, webhook_verify_token: MetaWhatsappHelpers::META_TEST_VERIFY_TOKEN,
      business_account_id: "200000000000002"
    )
    whatsapp = Messaging::Config.channel("whatsapp").with(adapter_name: "meta_whatsapp", daily_budget: budget)
    allow(Messaging::Config).to receive(:channel).and_call_original
    allow(Messaging::Config).to receive(:channel).with("whatsapp").and_return(whatsapp)
    allow(adapter).to receive(:network_allowed?).and_return(true)
  end

  it "fails on the shipped configuration and says why, without any secret" do
    stub_meta_credentials
    checks = by_name(described_class.report)

    expect(checks["credentials access_token"].status).to eq(:fail)
    expect(checks["providers api_version"]).to have_attributes(status: :fail, detail: /blank/)
    expect(checks["channel whatsapp adapter"]).to have_attributes(status: :fail, detail: "fake")
    expect(checks["network to Meta"].status).to eq(:fail)
    expect(checks["whatsapp code validity"]).to have_attributes(status: :pass, detail: "10 minutes")
    expect(described_class.ready?(checks.values)).to be(false)
  end

  it "passes the local checks for the activation shape, printing presence only" do
    configured!
    checks = described_class.report

    expect(checks.reject { |c| c.status == :pass }.map(&:name)).to be_empty # SMS is live (Fake) in the test environment
    expect(text(checks)).not_to include(*secrets)
    expect(text(checks)).not_to include("100000000000001", "200000000000002")
  end

  it "passes the remote checks against a correctly configured account" do
    configured!
    checks = adapter.with_transport(graph) { described_class.report(remote: true) }
    remote = checks.select { |c| c.name.start_with?("meta ") }

    expect(remote.map(&:status).uniq).to eq([ :pass ])
    expect(by_name(checks)["meta phone number id"].detail).to include("•••999")
    expect(text(checks)).not_to include(*secrets)
    expect(text(checks)).not_to include("0000 0999")
  end

  it "fails when the credential phone_number_id is not a number of the account (every send would fail)" do
    configured!
    checks = by_name(adapter.with_transport(graph(phone_ids: [ "999" ])) { described_class.report(remote: true) })

    expect(checks["meta phone number id"]).to have_attributes(status: :fail, detail: /not one of the 1 number/)
    expect(checks["meta phone number id"].detail).not_to include("999")
  end

  it "fails without a webhook subscription and warns when the budget exceeds Meta's messaging limit" do
    configured!(budget: 1000)
    checks = by_name(adapter.with_transport(graph(subscribed: 0)) { described_class.report(remote: true) })

    expect(checks["meta webhook subscription"]).to have_attributes(status: :fail, detail: /never arrive/)
    expect(checks["meta messaging limit"]).to have_attributes(status: :warn, detail: /exceeds 250/)
  end

  it "warns on a template that shows no expiry and fails on one that is not approved or shows another expiry" do
    configured!
    templates = [
      { "name" => "test_auth_template", "language" => "en_US", "status" => "APPROVED", "category" => "AUTHENTICATION",
        "components" => [ { "type" => "FOOTER", "code_expiration_minutes" => 5 } ] },
      { "name" => "test_auth_template", "language" => "ar", "status" => "PAUSED", "category" => "AUTHENTICATION",
        "components" => [ { "type" => "BODY" } ] }
    ]
    checks = by_name(adapter.with_transport(graph(templates: templates)) { described_class.report(remote: true) })

    expect(checks["meta template en expiry"]).to have_attributes(status: :fail, detail: "5 minutes")
    expect(checks["meta template ar (ar)"]).to have_attributes(status: :fail, detail: /PAUSED/)
    expect(checks["meta template ar expiry"].status).to eq(:warn)
  end

  it "checks a separate approved template per locale, one request per template name" do
    configured!
    allow(Messaging::Config).to receive(:provider).with("meta_whatsapp").and_return(
      api_version: "v27.0",
      templates: { verification_code: { languages: { en: { name: "workpulse_login_otp", language: "en" },
                                                     ar: { name: "workpulse_ar_login_otp", language: "ar" } } } }
    )
    expiry = [ { "type" => "FOOTER", "code_expiration_minutes" => 10 } ]
    templates = [
      { "name" => "workpulse_login_otp", "language" => "en", "status" => "APPROVED", "category" => "AUTHENTICATION",
        "components" => expiry },
      { "name" => "workpulse_ar_login_otp", "language" => "ar", "status" => "APPROVED", "category" => "AUTHENTICATION",
        "components" => expiry },
      { "name" => "workpulse_login_otp", "language" => "ar", "status" => "REJECTED", "category" => "AUTHENTICATION",
        "components" => expiry }
    ]
    names = []
    meta = graph(templates: templates)
    recording = lambda do |request|
      names << Rack::Utils.parse_query(request.uri.query)["name"] if request.uri.path.end_with?("/message_templates")
      meta.call(request)
    end
    checks = by_name(adapter.with_transport(recording) { described_class.report(remote: true) })

    expect(names).to eq(%w[workpulse_login_otp workpulse_ar_login_otp])
    expect(checks["template verification_code"]).to have_attributes(
      status: :pass, detail: "en→workpulse_login_otp (en), ar→workpulse_ar_login_otp (ar)"
    )
    expect(checks["meta template en (en)"].status).to eq(:pass)
    expect(checks["meta template ar (ar)"].status).to eq(:pass)
    expect(checks["meta template ar expiry"]).to have_attributes(status: :pass, detail: "10 minutes")
  end

  it "makes no remote request outside production" do
    configured!
    allow(adapter).to receive(:network_allowed?).and_return(false)
    transport = ->(_) { raise "no request expected" }

    checks = adapter.with_transport(transport) { described_class.report(remote: true) }
    expect(by_name(checks)["meta remote checks"]).to have_attributes(status: :fail, detail: /outside production/)
  end

  describe "rake messaging:whatsapp:readiness" do
    before(:all) { Rails.application.load_tasks unless Rake::Task.task_defined?("messaging:whatsapp:readiness") }

    it "prints one line per check and the verdict, without secrets" do
      configured!
      task = Rake::Task["messaging:whatsapp:readiness"]
      task.reenable
      output = StringIO.new
      original = $stdout
      $stdout = output
      task.invoke
    ensure
      $stdout = original
      expect(output.string).to include("PASS", "READY (no FAIL)", "otp:phone_sign_in:status")
      expect(output.string).not_to include(*secrets)
    end
  end
end
