require "rails_helper"

RSpec.describe Messaging::Adapters::Email do
  let(:message) do
    Messaging::Templates::Message.new(subject: "Your code", body: "Code 481516", template: "spec_probe", variables: {})
  end

  it "delivers synchronously through ActionMailer (nothing enqueued)" do
    enqueued = -> { ActiveJob::Base.queue_adapter.enqueued_jobs.size }
    expect {
      result = described_class.deliver(channel: "email", destination: "a@example.com", message: message)
      expect(result).to be_sent
    }.to change { ActionMailer::Base.deliveries.size }.by(1).and(change(&enqueued).by(0))

    mail = ActionMailer::Base.deliveries.last
    expect(mail.to).to eq([ "a@example.com" ])
    expect(mail.subject).to eq("Your code")
    expect(mail.body.to_s).to eq("Code 481516")
  ensure
    ActionMailer::Base.deliveries.clear
  end

  it "keeps the mail body out of the log even at DEBUG level" do
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    logger.level = ::Logger::DEBUG
    original = ActionMailer::Base.logger
    ActionMailer::Base.logger = logger
    described_class.deliver(channel: "email", destination: "a@example.com", message: message)
    expect(io.string).not_to include("481516")
  ensure
    ActionMailer::Base.logger = original
    ActionMailer::Base.deliveries.clear
  end

  # A rejected or revoked Resend API key: Net::SMTPAuthenticationError is not an
  # SMTPFatalError, so it must be classified explicitly as a permanent provider
  # failure (counts towards the breaker; no retry with a fresh code).
  it "treats an SMTP authentication failure as a permanent provider failure, without leaking details" do
    response = Net::SMTP::Response.parse("535 Authentication credentials invalid re_secret_key")
    allow(Messaging::Mailer).to receive(:plain_message).and_raise(Net::SMTPAuthenticationError.new(response))
    result = described_class.deliver(channel: "email", destination: "a@example.com", message: message)
    expect(result).to be_failed
    expect(result).to have_attributes(retryable: false, failure_kind: :provider,
                                      error_code: "rejected:Net::SMTPAuthenticationError")
    expect(result).to be_channel_failure
    expect(result.error_code).not_to include("re_secret_key", "a@example.com")
  end

  it "keeps a temporary SMTP failure retryable" do
    response = Net::SMTP::Response.parse("421 Service not available")
    allow(Messaging::Mailer).to receive(:plain_message).and_raise(Net::SMTPServerBusy.new(response))
    result = described_class.deliver(channel: "email", destination: "a@example.com", message: message)
    expect(result).to have_attributes(status: :failed, retryable: true, failure_kind: :transient)
  end

  # F1 (2026-12-21): able to reach a person only when ActionMailer really delivers.
  describe "delivery readiness" do
    mailer_class = Struct.new(:delivery_method, :smtp_settings)
    let(:resend_env) { { "RESEND_API_KEY" => "re_test_#{SecureRandom.hex(8)}" } }
    let(:resend_settings) { MailDelivery::ResendSmtp.from_env(resend_env).smtp_settings }
    let(:localhost_default) { mailer_class.new(:smtp, { address: "localhost", port: 25, enable_starttls_auto: true }) }

    it "keeps the test delivery method usable in test and development (unchanged behaviour)" do
      expect(described_class.delivery_configured?).to be(true) # this suite: delivery_method :test
      expect(described_class.live_capable?).to be(true)
      expect(described_class.delivery_configured?(mailer: mailer_class.new(:test, {}), production: false)).to be(true)
    end

    it "in production, is configured only with the Resend SMTP configuration in effect" do
      stub_const("ENV", ENV.to_h.merge(resend_env))
      resend = mailer_class.new(:smtp, resend_settings)
      expect(described_class.delivery_configured?(mailer: resend, production: true)).to be(true)
    end

    it "in production, refuses ActionMailer's localhost:25 default, a missing key and any non-SMTP method" do
      stub_const("ENV", ENV.to_h.except("RESEND_API_KEY"))
      expect(described_class.delivery_configured?(mailer: localhost_default, production: true)).to be(false)
      expect(described_class.delivery_configured?(mailer: mailer_class.new(:smtp, resend_settings), production: true)).to be(false)
      expect(described_class.delivery_configured?(mailer: mailer_class.new(:test, {}), production: true)).to be(false)
      expect(described_class.delivery_configured?(mailer: mailer_class.new(:sendmail, {}), production: true)).to be(false)
    end

    it "never treats the localhost:25 default as configured, in any environment" do
      expect(described_class.delivery_configured?(mailer: localhost_default, production: false)).to be(false)
    end

    it "is not live-capable while delivery is unconfigured" do
      allow(described_class).to receive(:delivery_configured?).and_return(false)
      expect(described_class.live_capable?).to be(false)
    end

    it "skips (never hands the mail to a transport) when called directly while unconfigured" do
      allow(described_class).to receive(:delivery_configured?).and_return(false)
      expect(Messaging::Mailer).not_to receive(:plain_message)
      result = described_class.deliver(channel: "email", destination: "a@example.com", message: message)
      expect(result).to have_attributes(status: :skipped, retryable: false, error_code: "channel_unconfigured")
      expect(ActionMailer::Base.deliveries).to be_empty
    end
  end

  it "returns a sanitized failure when the mailer raises" do
    allow(Messaging::Mailer).to receive(:plain_message).and_raise(Errno::ECONNREFUSED, "smtp to a@example.com: Code 481516")
    result = described_class.deliver(channel: "email", destination: "a@example.com", message: message)
    expect(result).to be_failed
    expect(result.error_code).to eq("unreachable:Errno::ECONNREFUSED")
  end
end
