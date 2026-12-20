require "rails_helper"
require Rails.root.join("lib/mail_delivery/sender").to_s

# Email never exposes the recipient, a one-time code, the message content, the
# SMTP server's reply or a credential in the logs — on success or failure,
# through Action Mailer's real delivery and log path
# (docs/operations/resend_email_configuration.md §8).
RSpec.describe "Email delivery log safety" do
  include ActiveJob::TestHelper

  # A delivery method that fails the way an SMTP server does: its reply quotes
  # the recipient and (for an authentication failure) whatever it was sent.
  class FailingSmtpDelivery
    def initialize(_settings); end

    def deliver!(mail)
      response = Net::SMTP::Response.parse("550 5.1.1 <#{mail.to.first}> rejected; auth re_fake_secret_key_123456")
      raise Net::SMTPFatalError.new(response)
    end
  end

  let(:log) { StringIO.new }
  let(:recipient) { "mona.adel@example.com" }
  let(:message) do
    Messaging::Templates.render(template: "verification_code", channel: "email", locale: "en",
                                variables: { code: "482913", minutes: 5 })
  end

  around do |example|
    loggers = [ Rails, ActiveRecord::Base, ActiveJob::Base, ActionMailer::Base ].to_h { |owner| [ owner, owner.logger ] }
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(log)).tap { |l| l.level = ::Logger::DEBUG }
    loggers.each_key { |owner| owner.logger = logger }
    example.run
  ensure
    loggers.each { |owner, original| owner.logger = original }
    ActionMailer::Base.deliveries.clear
  end

  def secrets_and_content
    [ recipient, "482913", message.subject, "re_fake_secret_key_123456", "rejected; auth" ]
  end

  it "keeps a failed SMTP send's recipient, code, content and reply out of every log, at DEBUG" do
    ActionMailer::Base.add_delivery_method :failing_smtp_spec, FailingSmtpDelivery
    original_method = Messaging::Mailer.delivery_method
    original_raise = Messaging::Mailer.raise_delivery_errors
    Messaging::Mailer.delivery_method = :failing_smtp_spec
    Messaging::Mailer.raise_delivery_errors = true # as production configures it

    result = Messaging::Adapters::Email.deliver(channel: "email", destination: recipient, message: message)

    expect(result).to have_attributes(status: :failed, error_code: "rejected:Net::SMTPFatalError")
    expect(log.string).not_to include(*secrets_and_content)
    expect(result.error_code).not_to include(*secrets_and_content)
  ensure
    Messaging::Mailer.delivery_method = original_method
    Messaging::Mailer.raise_delivery_errors = original_raise
  end

  it "keeps a successful send's recipient, code and content out of every log, at DEBUG" do
    result = Messaging::Adapters::Email.deliver(channel: "email", destination: recipient, message: message)
    expect(result).to be_sent
    delivered = ActionMailer::Base.deliveries.last # multipart: text + designed HTML (2026-12-19)
    expect([ delivered.text_part, delivered.html_part ].map { |part| part.body.decoded }).to all(include("482913")) # only the message carries it
    expect(log.string).not_to include(recipient, "482913", message.subject)
  end

  context "an email one-time code, end to end through the email adapter" do
    before do
      email = Messaging::Config.channel("email")
      allow(Messaging::Config).to receive(:channel).and_call_original
      allow(Messaging::Config).to receive(:channel).with("email")
                                                    .and_return(email.with(adapter_name: "email", sender: MailDelivery.sender))
    end

    def send_code(locale)
      perform_enqueued_jobs { OrganizationAccess::Identity::EmailSignIn.new.start(email: recipient, locale: locale) }
      ActionMailer::Base.deliveries.last
    end

    it "delivers the 3asb-branded code and logs neither the code, the recipient nor the content" do
      mail = send_code("en")
      text = mail.text_part.body.decoded # multipart since the designed HTML part (2026-12-19)
      code = text[/\b(\d{6})\b/, 1]
      expect(code).to be_present
      expect(mail.subject).to eq("Your 3asb verification code")
      expect(mail.subject).not_to include(code) # never a secret in the subject line
      expect(text).to eq("Your 3asb verification code is #{code}.\n\nIt is valid for 5 minutes. If you did not " \
                         "request this code, you can safely ignore this email. Never share this code with anyone, " \
                         "including 3asb staff.")
      expect(mail.html_part.body.decoded).to include(">#{code}</span>", 'lang="en" dir="ltr"')
      expect(mail.html_part.body.decoded).not_to include("Work Pulse")
      expect(text).not_to include("Work Pulse")
      expect(mail[:from].value).to eq("3asb <no-reply@3asb.com>")
      expect(log.string).not_to include(code, recipient, mail.subject, "including 3asb staff")
    end

    it "sends the Arabic copy, branded عصب, for an Arabic request" do
      mail = send_code("ar")
      text = mail.text_part.body.decoded
      code = text[/\b(\d{6})\b/, 1]
      expect(mail.subject).to eq("رمز التحقق الخاص بك في عصب")
      expect(text).to start_with("رمز التحقق الخاص بك في عصب هو #{code}.")
      expect(text).to include("صالح لمدة 5 دقائق", "فريق عصب")
      expect(text).not_to include("نبض العمل")
      expect(mail.html_part.body.decoded).to include('lang="ar" dir="rtl"', ">#{code}</span>")
      expect(log.string).not_to include(code, recipient)
    end
  end
end
