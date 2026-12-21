# Test-only Meta WhatsApp configuration and payloads. Every value here is a
# placeholder generated for the example: no real credential, phone number id,
# template or callback URL (docs/operations/meta_whatsapp_configuration.md).
module MetaWhatsappHelpers
  META_TEST_SECRET       = "test-app-secret-#{SecureRandom.hex(8)}".freeze
  META_TEST_VERIFY_TOKEN = "test-verify-token-#{SecureRandom.hex(8)}".freeze
  META_TEST_ACCESS_TOKEN = "test-access-token-#{SecureRandom.hex(8)}".freeze

  # Stubs messaging.meta_whatsapp credentials (nothing is read from or written
  # to config/credentials). Pass only the keys the example needs.
  def stub_meta_credentials(**values)
    allow(Rails.application.credentials).to receive(:dig).and_call_original
    allow(Rails.application.credentials).to receive(:dig).with(:messaging, :meta_whatsapp).and_return(values)
  end

  def stub_meta_callback_credentials
    stub_meta_credentials(app_secret: META_TEST_SECRET, webhook_verify_token: META_TEST_VERIFY_TOKEN)
  end

  # Credentials and provider settings that make the adapter able to send.
  # languages: application locale → Meta language code (one per locale).
  def stub_meta_sending_configuration(api_version: "v27.0", template_name: "test_auth_template",
                                      languages: { en: "en_US", ar: "ar" })
    stub_meta_credentials(access_token: META_TEST_ACCESS_TOKEN, phone_number_id: "100000000000001",
                          app_secret: META_TEST_SECRET, webhook_verify_token: META_TEST_VERIFY_TOKEN)
    allow(Messaging::Config).to receive(:provider).and_call_original
    allow(Messaging::Config).to receive(:provider).with("meta_whatsapp").and_return(
      { api_version: api_version, templates: { verification_code: { name: template_name, languages: languages } } }
    )
  end

  # A Meta "messages" change carrying statuses (and optionally inbound messages).
  def meta_notification(statuses: [], messages: nil, field: "messages", object: "whatsapp_business_account")
    value = { "messaging_product" => "whatsapp",
              "metadata" => { "display_phone_number" => "15550000000", "phone_number_id" => "100000000000001" } }
    value["statuses"] = statuses if statuses.any?
    value["messages"] = messages if messages
    { "object" => object,
      "entry" => [ { "id" => "200000000000002", "changes" => [ { "field" => field, "value" => value } ] } ] }
  end

  def meta_status(wamid, status, timestamp: Time.current.to_i, error_code: nil)
    entry = { "id" => wamid, "status" => status, "timestamp" => timestamp.to_s, "recipient_id" => "201012345678" }
    if error_code
      entry["errors"] = [ { "code" => error_code, "title" => "Message undeliverable",
                            "message" => "Message undeliverable", "error_data" => { "details" => "details" } } ]
    end
    entry
  end

  def meta_signature(raw_body, secret: META_TEST_SECRET)
    "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret, raw_body)}"
  end
end

RSpec.configure { |config| config.include MetaWhatsappHelpers }
