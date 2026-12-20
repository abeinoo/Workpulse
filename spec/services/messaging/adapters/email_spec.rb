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

  it "returns a sanitized failure when the mailer raises" do
    allow(Messaging::Mailer).to receive(:plain_message).and_raise(Errno::ECONNREFUSED, "smtp to a@example.com: Code 481516")
    result = described_class.deliver(channel: "email", destination: "a@example.com", message: message)
    expect(result).to be_failed
    expect(result.error_code).to eq("unreachable:Errno::ECONNREFUSED")
  end
end
