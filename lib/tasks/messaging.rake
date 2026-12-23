namespace :messaging do
  desc "Show each messaging channel's configuration and circuit-breaker state"
  task status: :environment do
    Messaging::CHANNELS.each do |channel|
      config = Messaging::Config.channel(channel)
      status = Messaging::CircuitBreaker.status(channel)
      puts format("%-9s adapter=%-6s enabled=%-5s live=%-5s breaker=%-6s reason=%-17s today=%d/%d reopen_at=%s",
                  channel, config.adapter_name, config.enabled?, config.live?, status.state, status.reason.to_s,
                  status.attempts_today, status.daily_budget, status.reopen_at&.iso8601 || "-")
    end
  end

  desc "Manually re-enable a channel (closes its breaker and waives today's budget): messaging:reset[sms]"
  task :reset, [ :channel ] => :environment do |_task, args|
    Messaging::CircuitBreaker.reset!(args.fetch(:channel))
    puts "#{args[:channel]}: breaker closed (manual)"
  end

  # Operator-only email delivery check (docs/operations/resend_email_configuration.md §5).
  # Sends one fixed message without a code; prints no recipient, content or secret.
  # "accepted" means the SMTP server took the message — NOT that it reached the inbox.
  desc "Send one fixed test email (no code): messaging:smoke_test_email[recipient] CONFIRM=yes"
  task :smoke_test_email, [ :recipient ] => :environment do |_task, args|
    abort "Refused: set CONFIRM=yes to send one test email." unless ENV["CONFIRM"] == "yes"

    outcome = Messaging::SmokeTest.email(recipient: args[:recipient])
    case outcome.status
    when :accepted
      puts "accepted by the SMTP server (reference #{outcome.reference}). " \
           "Not proof of delivery: confirm in the Resend dashboard and in the inbox."
    when :failed
      abort "failed: #{outcome.error_code} (reference #{outcome.reference})"
    else
      abort "refused: #{outcome.error_code}"
    end
  end

  # Operator-only WhatsApp delivery check (docs/operations/whatsapp_otp_activation.md §6).
  # Sends ONE approved authentication template, with a random code valid for
  # nothing, to the operator's own phone. Production only; owner approval first.
  # Prints no number, code or secret. "accepted" means Meta took the message —
  # NOT that it reached the phone: confirm on the phone and in the webhook log.
  desc "Send one WhatsApp test message (code valid for nothing): messaging:smoke_test_whatsapp[+E164,locale] CONFIRM=yes"
  task :smoke_test_whatsapp, %i[destination locale] => :environment do |_task, args|
    abort "Refused: set CONFIRM=yes to send one WhatsApp test message." unless ENV["CONFIRM"] == "yes"

    outcome = Messaging::SmokeTest.whatsapp(destination: args[:destination], locale: args[:locale].presence || I18n.default_locale)
    case outcome.status
    when :accepted
      puts "accepted by Meta (message id #{outcome.reference}). Not proof of delivery: confirm on the phone, " \
           "then look for meta_whatsapp_webhook outcome=ok … unknown=1 in the log (the test message has no delivery row)."
    when :failed
      abort "failed: #{outcome.error_code}"
    else
      abort "refused: #{outcome.error_code}"
    end
  end

  namespace :whatsapp do
    # Read-only. REMOTE=yes adds Meta Graph API GET requests (production only).
    desc "WhatsApp OTP readiness report (no secrets; read-only): messaging:whatsapp:readiness [REMOTE=yes]"
    task readiness: :environment do
      checks = Deployment::WhatsappReadiness.report(remote: ENV["REMOTE"] == "yes")
      checks.each { |check| puts check }
      puts(Deployment::WhatsappReadiness.ready?(checks) ? "READY (no FAIL)" : "NOT READY (#{checks.count { |c| c.status == :fail }} FAIL)")
      puts "Also run: bin/rails otp:phone_sign_in:status"
    end
  end
end
