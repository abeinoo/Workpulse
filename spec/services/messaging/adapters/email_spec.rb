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

  it "returns a sanitized failure when the mailer raises" do
    allow(Messaging::Mailer).to receive(:plain_message).and_raise(Errno::ECONNREFUSED, "smtp to a@example.com: Code 481516")
    result = described_class.deliver(channel: "email", destination: "a@example.com", message: message)
    expect(result).to be_failed
    expect(result.error_code).to eq("unreachable:Errno::ECONNREFUSED")
  end
end
