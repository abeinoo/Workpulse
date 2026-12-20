require "rails_helper"

# The 3asb one-time-code email: a designed HTML part plus the plain-text
# fallback (app/views/messaging/mailer/verification_code.html.erb).
RSpec.describe Messaging::Mailer do
  let(:code) { "482913" }
  let(:sender) { Messaging::Config.channel("email").sender || MailDelivery.sender }

  before { require Rails.root.join("lib/mail_delivery/sender").to_s }

  def otp_mail(locale)
    message = Messaging::Templates.render(template: "verification_code", channel: "email", locale: locale,
                                          variables: { code: code, minutes: 5 })
    described_class.plain_message(to: "mona@example.com", subject: message.subject, body: message.body, from: sender,
                                  template: message.template, variables: message.variables, locale: message.locale).message
  end

  def html(mail) = mail.html_part.body.decoded
  def text(mail) = mail.text_part.body.decoded
  def preheader(mail) = html(mail)[%r{<div style="display:none;[^"]*">(.*?)</div>}m, 1].to_s

  shared_examples "a safe one-time-code email" do |locale|
    let(:mail) { otp_mail(locale) }

    it "is multipart (plain text first, then HTML) from exactly 3asb <no-reply@3asb.com>" do
      expect(mail.mime_type).to eq("multipart/alternative")
      expect(mail.parts.map(&:mime_type)).to eq(%w[text/plain text/html])
      expect(mail[:from].value).to eq("3asb <no-reply@3asb.com>")
      expect(mail[:from].display_names).to eq([ "3asb" ])
      expect(mail.from).to eq([ "no-reply@3asb.com" ])
    end

    it "shows the six-digit code exactly once in the HTML, as text, and keeps it out of the subject and preview" do
      expect(html(mail).scan(code).size).to eq(1)
      expect(html(mail)).to include(">#{code}</span>")
      expect(mail.subject).not_to include(code)
      expect(preheader(mail)).not_to include(code)
      expect(preheader(mail)).to be_present
    end

    it "carries no images, links, scripts, tracking or remote resources" do
      body = html(mail)
      expect(body).not_to match(/<img|<a\s|href=|src=|<script|<link|@import|url\(/i)
      expect(body).not_to match(%r{https?://}) # also no code in any URL
    end

    it "keeps the plain-text fallback with the code, the 5-minute validity and the warning" do
      expect(text(mail)).to eq(Messaging::Templates.render(template: "verification_code", channel: "email", locale: locale,
                                                          variables: { code: code, minutes: 5 }).body)
      expect(text(mail)).to include(code)
    end
  end

  describe "English" do
    include_examples "a safe one-time-code email", "en"
    let(:mail) { otp_mail("en") }

    it "renders the heading, the expiry and the security notice, left to right" do
      body = html(mail)
      expect(body).to include('<html lang="en" dir="ltr"')
      expect(body).to include("Your 3asb verification code", "This code is valid for 5 minutes.",
                              "You can safely ignore this email",
                              "Never share this code with anyone, including 3asb staff.")
      expect(mail.subject).to eq("Your 3asb verification code")
      expect(text(mail)).to include("valid for 5 minutes", "including 3asb staff")
    end
  end

  describe "Arabic" do
    include_examples "a safe one-time-code email", "ar"
    let(:mail) { otp_mail("ar") }

    it "renders right to left, with the code kept left to right and in order" do
      body = html(mail)
      expect(body).to include('<html lang="ar" dir="rtl"')
      expect(body).to match(%r{<td align="center" dir="ltr"[^>]*>\s*<span class="wp-code" dir="ltr"[^>]*>#{code}</span>})
      expect(body).to include("رمز التحقق الخاص بك في عصب", "هذا الرمز صالح لمدة 5 دقائق.",
                              "يمكنك تجاهل هذه الرسالة بأمان", "بما في ذلك فريق عصب")
      expect(body).not_to include("Work Pulse", "نبض العمل")
      expect(mail.subject).to eq("رمز التحقق الخاص بك في عصب")
    end
  end

  it "falls back to the default locale for an unknown one" do
    message = Messaging::Templates.render(template: "verification_code", channel: "email", locale: "fr",
                                          variables: { code: code, minutes: 5 })
    mail = described_class.plain_message(to: "a@example.com", subject: message.subject, body: message.body,
                                         template: message.template, variables: message.variables, locale: "fr").message
    expect(mail.html_part.body.decoded).to include('lang="en" dir="ltr"')
  end

  it "keeps every other message a single plain-text part" do
    %w[activation_invite smoke_test].each do |template|
      mail = described_class.plain_message(to: "a@example.com", subject: "Subject", body: "Body text",
                                           template: template, variables: { business: "X", url: "https://x" }, locale: "en").message
      expect(mail.mime_type).to eq("text/plain")
      expect(mail.parts).to be_empty
      expect(mail.body.decoded).to eq("Body text")
    end
  end
end
