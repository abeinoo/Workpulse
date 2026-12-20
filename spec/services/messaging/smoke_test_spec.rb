require "rails_helper"

# Operator email delivery check (docs/operations/resend_email_configuration.md §5).
RSpec.describe Messaging::SmokeTest do
  let(:sender) { "3asb <no-reply@3asb.com>" }

  before do
    channel = Messaging::Config.channel("email")
    allow(Messaging::Config).to receive(:channel).and_call_original
    allow(Messaging::Config).to receive(:channel).with("email").and_return(channel.with(sender: sender))
  end

  after { ActionMailer::Base.deliveries.clear }

  it "sends one fixed message with no code to the recipient and returns only status and reference" do
    outcome = nil
    expect { outcome = described_class.email(recipient: " operator@example.com ") }
      .to change { ActionMailer::Base.deliveries.size }.by(1)

    expect(outcome).to be_accepted
    expect(outcome.reference).to match(/\A[A-Z0-9]{8}\z/)
    expect(outcome.to_h.keys).to contain_exactly(:status, :reference, :error_code)

    mail = ActionMailer::Base.deliveries.last
    expect(mail.to).to eq([ "operator@example.com" ])
    expect(mail[:from].value).to eq(sender)
    expect(mail.subject).to eq("3asb email delivery test (ref #{outcome.reference})")
    expect(mail.body.to_s).to include("It contains no code and needs no action.")
    expect(mail.body.to_s).not_to match(/\b\d{6}\b/) # never anything that looks like a one-time code
  end

  it "writes no database row and leaves the circuit breaker alone" do
    expect { described_class.email(recipient: "operator@example.com") }
      .not_to change { [ Messaging::Delivery.count, Messaging::ChannelState.count ] }
  end

  it "works while the email channel is not live, without making it live" do
    expect(Messaging.live?("email")).to be(true) # the test env marks it live; production keeps it off
    allow(Messaging).to receive(:live?).and_return(false)
    expect(described_class.email(recipient: "operator@example.com")).to be_accepted
  end

  it "refuses an invalid recipient, a missing sender and SMTP without Resend settings, sending nothing" do
    expect(described_class.email(recipient: "not-an-email").to_h).to eq(status: :refused, reference: nil, error_code: "invalid_recipient")
    expect(described_class.email(recipient: "a@b.example,c@d.example").error_code).to eq("invalid_recipient")
    expect(described_class.email(recipient: "#{'a' * 250}@b.example").error_code).to eq("invalid_recipient")

    allow(Messaging::Config).to receive(:channel).with("email").and_return(Messaging::Config.channel("sms").with(name: "email", sender: nil))
    expect(described_class.email(recipient: "operator@example.com").error_code).to eq("no_sender")

    allow(Messaging::Config).to receive(:channel).with("email").and_return(Messaging::Config.channel("sms").with(name: "email", sender: sender))
    allow(ActionMailer::Base).to receive(:delivery_method).and_return(:smtp)
    allow(MailDelivery::ResendSmtp).to receive(:from_env).and_return(nil)
    expect(described_class.email(recipient: "operator@example.com").error_code).to eq("smtp_not_configured")
    expect(ActionMailer::Base.deliveries).to be_empty
  end

  it "reports an SMTP failure as a sanitized code, logging no recipient, content or provider reply" do
    response = Net::SMTP::Response.parse("550 5.1.1 <operator@example.com> recipient rejected")
    allow(Messaging::Mailer).to receive(:plain_message).and_raise(Net::SMTPFatalError.new(response))
    io = StringIO.new
    original = ActionMailer::Base.logger
    ActionMailer::Base.logger = ActiveSupport::Logger.new(io).tap { |l| l.level = ::Logger::DEBUG }

    outcome = described_class.email(recipient: "operator@example.com")
    expect(outcome.status).to eq(:failed)
    expect(outcome.error_code).to eq("rejected:Net::SMTPFatalError")
    expect(io.string).not_to include("operator@example.com", "delivery test", outcome.reference)
  ensure
    ActionMailer::Base.logger = original
  end

  it "keeps the recipient and content out of the mailer log on success, even at DEBUG" do
    io = StringIO.new
    original = ActionMailer::Base.logger
    ActionMailer::Base.logger = ActiveSupport::Logger.new(io).tap { |l| l.level = ::Logger::DEBUG }
    described_class.email(recipient: "operator@example.com")
    expect(io.string).not_to include("operator@example.com", "delivery test")
  ensure
    ActionMailer::Base.logger = original
  end
end
