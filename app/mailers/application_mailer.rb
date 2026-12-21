require Rails.root.join("lib/mail_delivery/sender").to_s

class ApplicationMailer < ActionMailer::Base
  # The one sender identity (lib/mail_delivery/sender.rb), never a placeholder.
  default from: -> { MailDelivery.sender }
  layout "mailer"
end
