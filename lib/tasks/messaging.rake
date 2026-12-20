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
end
