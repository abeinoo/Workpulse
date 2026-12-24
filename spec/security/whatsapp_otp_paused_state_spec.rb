require "rails_helper"

# The paused WhatsApp / phone OTP state (owner, 2026-12-24;
# docs/architecture/whatsapp_otp_pause_and_resume.md §8). These guarantees hold
# until the owner explicitly authorizes activation; change this file only then.
#
#   * phone sign-in is OFF, and no per-business override reaches past the global
#     switch (owner decision D4);
#   * no WhatsApp message can be sent by normal application activity;
#   * nothing activates by itself from Meta readiness or environment settings;
#   * password login stays on.
RSpec.describe "WhatsApp OTP paused state: off by default, nothing sent", type: :request do
  include ActiveJob::TestHelper

  let(:flags) { OrganizationAccess::Identity::Flags }
  let(:meta)  { Messaging::Adapters::MetaWhatsapp }

  def config_for(file, rails_env, env = {})
    stub_const("ENV", ENV.to_h.except("DEVELOPMENT_WHATSAPP_DELIVERY", "DEVELOPMENT_EMAIL_DELIVERY").merge(env))
    allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new(rails_env))
    Rails.application.config_for(file, env: rails_env).deep_symbolize_keys
  end

  describe "shipped production configuration" do
    it "keeps both phone channels on the fake adapter, disabled and not live, even with the development opt-in set" do
      [ {}, { "DEVELOPMENT_WHATSAPP_DELIVERY" => "meta" } ].each do |env|
        channels = config_for(:messaging, "production", env)[:channels]
        %i[whatsapp sms].each do |channel|
          expect(channels[channel]).to include(adapter: "fake", enabled: false, live: false), "#{channel} #{env}"
        end
      end
    end

    it "has no Meta API version, so the Meta adapter is not configured to send" do
      expect(config_for(:messaging, "production").dig(:providers, :meta_whatsapp, :api_version)).to be_nil
    end

    it "keeps every OTP flow default off and leaves phone sign-in to the database switch" do
      flows = config_for(:otp, "production")[:flows]
      expect(flows.values).to all(be(false))
      expect(flows).not_to have_key(:phone_sign_in)
    end

    it "keeps password login on" do
      expect(config_for(:authentication, "production")).to include(password_login: true)
    end
  end

  describe "global switch and per-business overrides (D4)" do
    let(:business) { create(:business, phone_country: "EG") }
    let!(:user) { phone_user!("+201012345678", status: "verified", business: business) }

    def phone_start!(number)
      Messaging::Adapters::Fake.clear!
      perform_enqueued_jobs do
        post "/api/v1/auth/phone_otp", params: { phone: number }, headers: phone_browser_headers, as: :json
      end
    end

    it "answers 404 and sends nothing on a database built from db/schema.rb (no switch row), override on included" do
      enable_otp_flow(business, :phone_sign_in)
      expect(PhoneSignInSwitch.current).to be_nil
      phone_start!(user.phone_number)
      expect(response).to have_http_status(:not_found)
      expect(Messaging::Adapters::Fake.inbox).to be_empty
      expect(Verification::Challenge.count).to eq(0)
    end

    it "answers 404 and sends nothing while the switch is OFF, whatever every business's override says" do
      create_phone_switch!
      enable_otp_flow(business, :phone_sign_in)
      enable_otp_flow(create(:business, phone_country: "EG"), :phone_sign_in)
      phone_start!(user.phone_number)
      expect(response).to have_http_status(:not_found)
      expect(Messaging::Adapters::Fake.inbox).to be_empty
      expect(Verification::Challenge.count).to eq(0)
      expect(Business.all.map { |each| flags.enabled?(:phone_sign_in, business: each) }).to all(be(false))
    end

    it "does not activate because WhatsApp became live or Meta became ready: only the audited switch can" do
      create_phone_switch!
      enable_otp_flow(business, :phone_sign_in)
      allow(Messaging).to receive(:live?).and_return(true)
      allow(meta).to receive(:live_capable?).and_return(true)
      expect(flags.phone_sign_in_ready?).to be(true)
      expect(flags.phone_sign_in_offered?).to be(false)
      expect(flags.enabled?(:phone_sign_in, business: business)).to be(false)
    end
  end

  describe "the Meta adapter outside production" do
    let(:request) do
      Net::HTTP::Post.new(URI("https://graph.facebook.com/v27.0/1/messages")).tap { |post| post.body = { to: "201012345678" }.to_json }
    end

    it "refuses every HTTP request in test, even with the development opt-in variable set" do
      stub_const("ENV", ENV.to_h.merge("DEVELOPMENT_WHATSAPP_DELIVERY" => "meta"))
      expect(Development::WhatsappDelivery.enabled?).to be(false)
      expect(meta.network_allowed?).to be(false)
      expect { meta.send(:http_request, request) }.to raise_error(meta::NetworkRefused, /production only/)
    end

    it "ignores the development opt-in in test and production" do
      %w[test production].each do |rails_env|
        env = { "DEVELOPMENT_WHATSAPP_DELIVERY" => "meta" }
        expect(Development::WhatsappDelivery.enabled?(env: env, rails_env: rails_env)).to be(false), rails_env
        expect(Development::WhatsappDelivery.network_allowed?(env: env, rails_env: rails_env)).to be(false), rails_env
      end
    end

    it "lets the manual WhatsApp smoke test send nothing here" do
      outcome = Messaging::SmokeTest.whatsapp(destination: "+201012345678")
      expect(outcome).to have_attributes(status: :refused, error_code: "not_production")
    end
  end
end
