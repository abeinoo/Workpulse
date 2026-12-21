require "rails_helper"

# Production email readiness (F1 / F2, 2026-12-21).
RSpec.describe Deployment::EmailReadinessGuard do
  mailer_class = Struct.new(:delivery_method, :smtp_settings)

  let(:key) { "re_test_#{SecureRandom.hex(12)}" } # a fake key: never a real one in a spec
  let(:resend_env) { { "RESEND_API_KEY" => key } }
  let(:resend_mailer) { mailer_class.new(:smtp, MailDelivery::ResendSmtp.from_env(resend_env).smtp_settings) }
  let(:localhost_default) { mailer_class.new(:smtp, { address: "localhost", port: 25, enable_starttls_auto: true }) }

  # The production email channel as committed: adapter email, off, the one sender.
  def channel(enabled: false, live: false, sender: MailDelivery.sender({}))
    Messaging::Config.channel("email").with(adapter_name: "email", enabled: enabled, live_flag: live, sender: sender)
  end

  def problems(channel: self.channel, mailer: localhost_default, env: {}, email_sign_in: false)
    described_class.problems(channel: channel, mailer: mailer, env: env, email_sign_in: email_sign_in)
  end

  it "applies to production processes only" do
    expect(described_class.applies?(env: ActiveSupport::EnvironmentInquirer.new("production"), build_step: false)).to be(true)
    expect(described_class.applies?(env: ActiveSupport::EnvironmentInquirer.new("development"))).to be(false)
    expect(described_class.applies?(env: ActiveSupport::EnvironmentInquirer.new("test"))).to be(false)
  end

  it "does not apply during the image build's asset step (Deployment::BuildStep), and only then" do
    production = ActiveSupport::EnvironmentInquirer.new("production")
    expect(described_class.applies?(env: production, build_step: true)).to be(false)
    expect(described_class.applies?(env: production, build_step: false)).to be(true)
  end

  describe "the committed production configuration" do
    it "is live with email sign-in on: boots with the Resend key and transport, refuses without them" do
      production = Rails.application.config_for(:messaging, env: "production").deep_symbolize_keys
      allow(Messaging::Config).to receive(:raw).and_return(production)
      email = Messaging::Config.channel("email")
      expect(email).to have_attributes(adapter_name: "email", enabled: true, live_flag: true)
      email_sign_in = Rails.application.config_for(:authentication, env: "production")[:email_otp] == true

      expect(email_sign_in).to be(true)
      expect(problems(channel: email, mailer: resend_mailer, env: resend_env, email_sign_in: email_sign_in)).to eq([])
      expect(problems(channel: email, mailer: localhost_default, env: {}, email_sign_in: email_sign_in)).not_to be_empty
    end
  end

  describe "sender domain" do
    it "accepts the default sender and an override at 3asb.com" do
      expect(problems).to eq([])
      expect(problems(env: { "RESEND_FROM_EMAIL" => "Alerts <alerts@3asb.com>" },
                      channel: channel(sender: "Alerts <alerts@3asb.com>"))).to eq([])
    end

    it "refuses an override outside 3asb.com, in the environment or in the channel" do
      expect(problems(env: { "RESEND_FROM_EMAIL" => "x@workpulse.com" }).join).to include("must be an address at 3asb.com")
      expect(problems(channel: channel(sender: "x@mail.3asb.com")).join).to include("must be an address at 3asb.com")
    end
  end

  describe "F1: enabled or live email channel" do
    it "refuses an enabled channel without RESEND_API_KEY" do
      expect(problems(channel: channel(enabled: true))).to eq(
        [ "the email channel is enabled or live (config/messaging.yml) but RESEND_API_KEY is not set" ]
      )
    end

    it "refuses a live-flagged channel without RESEND_API_KEY (even if not enabled)" do
      expect(problems(channel: channel(live: true)).join).to include("RESEND_API_KEY is not set")
    end

    it "refuses a key while ActionMailer still uses its localhost:25 default (no silent fallback)" do
      found = problems(channel: channel(enabled: true), mailer: localhost_default, env: resend_env)
      expect(found.join).to include("ActionMailer is not using the Resend SMTP configuration")
    end

    it "accepts an enabled and live channel with the Resend configuration in effect" do
      expect(problems(channel: channel(enabled: true, live: true), mailer: resend_mailer, env: resend_env)).to eq([])
    end

    it "ignores a channel on another adapter (only the email adapter uses ActionMailer)" do
      fake = channel(enabled: true).with(adapter_name: "fake")
      expect(problems(channel: fake)).to eq([])
    end
  end

  describe "F2: email sign-in needs a live email channel" do
    it "refuses email sign-in while the channel is off (the 404-only combination)" do
      expect(problems(email_sign_in: true)).to eq(
        [ "email sign-in is on (config/authentication.yml email_otp) but the email channel is not live " \
          "(config/messaging.yml enabled + live, with the Resend SMTP configuration in effect)" ]
      )
    end

    it "refuses email sign-in on a channel marked live whose transport is not configured" do
      allow(Messaging::Adapters::Email).to receive(:delivery_configured?).and_return(false)
      found = problems(channel: channel(enabled: true, live: true), mailer: resend_mailer, env: resend_env, email_sign_in: true)
      expect(found.join).to include("email sign-in is on")
    end

    it "reports every problem at once (no key and no live channel)" do
      allow(Messaging::Adapters::Email).to receive(:delivery_configured?).and_return(false)
      found = problems(channel: channel(enabled: true, live: true), env: {}, email_sign_in: true)
      expect(found.size).to eq(2)
      expect(found.join).to include("RESEND_API_KEY is not set", "email sign-in is on")
    end

    it "accepts email sign-in with a live channel and the Resend configuration in effect" do
      allow(Messaging::Adapters::Email).to receive(:delivery_configured?).and_return(true)
      expect(problems(channel: channel(enabled: true, live: true), mailer: resend_mailer, env: resend_env,
                      email_sign_in: true)).to eq([])
    end
  end

  describe ".check!" do
    it "raises NotReady naming settings only, never a value" do
      expect {
        described_class.check!(channel: channel(enabled: true), mailer: localhost_default,
                               env: resend_env.merge("RESEND_FROM_EMAIL" => "x@workpulse.com"), email_sign_in: false)
      }.to raise_error(described_class::NotReady) { |error|
        expect(error.message).to start_with("Refusing to start: ")
        expect(error.message).not_to include(key, "x@workpulse.com", "localhost")
      }
    end

    it "passes silently when everything is consistent" do
      expect { described_class.check!(channel: channel, mailer: localhost_default, env: {}, email_sign_in: false) }
        .not_to raise_error
    end
  end

  it "is wired into every production boot by its initializer" do
    initializer = Rails.root.join("config/initializers/email_readiness_guard.rb").read
    expect(initializer).to include("Deployment::EmailReadinessGuard.check! if Deployment::EmailReadinessGuard.applies?")
    expect(initializer).to include("after_initialize")
  end
end
