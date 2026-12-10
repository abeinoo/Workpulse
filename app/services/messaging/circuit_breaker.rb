module Messaging
  # Per-channel circuit breaker (TQ-9). A channel opens when
  #   * today's (UTC) delivery attempts reach its daily_budget — it closes
  #     automatically at the next UTC day; or
  #   * failure_threshold consecutive provider failures happen — it closes
  #     automatically after failure_cooldown_seconds.
  # Opening reports through Rails.error (no message content, ever). While open,
  # Messaging delivers nothing on that channel and callers see the channel as
  # unavailable — the same answer for everyone. Operators inspect and re-enable
  # with bin/rails messaging:status / messaging:reset[channel]; a manual reset
  # also waives today's budget for that channel.
  module CircuitBreaker
    class Opened < StandardError; end

    Status = Data.define(:channel, :state, :reason, :opened_at, :reopen_at, :consecutive_failures,
                         :attempts_today, :daily_budget)

    module_function

    def allow?(channel)
      config = Config.channel(channel)
      ChannelState.transaction do
        state = locked_state(channel)
        close!(state, reason: nil) if state.open? && state.reopen_at && state.reopen_at <= Time.current
        return false if state.open?

        if config.daily_budget.positive? && state.budget_waived_on != utc_today &&
           attempts_today(channel) >= config.daily_budget
          open!(state, reason: "daily_budget", reopen_at: utc_today.tomorrow.in_time_zone("UTC").beginning_of_day)
          return false
        end
        true
      end
    end

    def record(channel, result)
      config = Config.channel(channel)
      ChannelState.transaction do
        state = locked_state(channel)
        if result.sent?
          state.update!(consecutive_failures: 0) if state.consecutive_failures.positive?
        else
          failures = state.consecutive_failures + 1
          state.update!(consecutive_failures: failures)
          if failures >= config.failure_threshold && !state.open?
            open!(state, reason: "provider_failures", reopen_at: Time.current + config.failure_cooldown_seconds)
          end
        end
      end
    end

    def reset!(channel)
      ChannelState.transaction do
        state = locked_state(channel.to_s)
        state.update!(state: "closed", reason: "manual", opened_at: nil, reopen_at: nil,
                      consecutive_failures: 0, budget_waived_on: utc_today)
      end
    end

    def status(channel)
      state = ChannelState.for!(channel.to_s)
      Status.new(channel: channel.to_s, state: state.state, reason: state.reason, opened_at: state.opened_at,
                 reopen_at: state.reopen_at, consecutive_failures: state.consecutive_failures,
                 attempts_today: attempts_today(channel.to_s), daily_budget: Config.channel(channel.to_s).daily_budget)
    end

    def attempts_today(channel)
      Delivery.attempted.where(channel: channel, created_at: utc_today.in_time_zone("UTC").beginning_of_day..).count
    end

    def locked_state(channel)
      ChannelState.for!(channel)
      ChannelState.lock.find_by!(channel: channel)
    end

    def open!(state, reason:, reopen_at:)
      state.update!(state: "open", reason: reason, opened_at: Time.current, reopen_at: reopen_at)
      Rails.error.report(Opened.new("messaging channel #{state.channel} opened (#{reason})"),
                         handled: true, severity: :warning,
                         context: { channel: state.channel, reason: reason, reopen_at: reopen_at&.iso8601 })
    end

    def close!(state, reason:)
      state.update!(state: "closed", reason: reason, opened_at: nil, reopen_at: nil, consecutive_failures: 0)
    end

    def utc_today = Time.current.utc.to_date

    private_class_method :locked_state, :open!, :close!, :utc_today
  end
end
