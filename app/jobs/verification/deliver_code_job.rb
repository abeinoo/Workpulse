module Verification
  # Generates and delivers the current code of one challenge (§12 of the design;
  # channel policy: docs/architecture/otp_channel_fallback.md).
  #
  # The only argument is the challenge id — a code never enters the queue. Under
  # the challenge row lock the job checks the challenge still needs a code,
  # generates it, stores its HMAC and commits; then, under the per-destination
  # lock, it applies the silent per-destination caps (D17) and hands the code to
  # Messaging from a local variable.
  #
  # WhatsApp → SMS fallback (owner-approved 2026-12-16):
  #   * WhatsApp rejects the message at once (definitive failure, or the channel
  #     became unavailable) → the SAME code goes out by SMS in this job, after
  #     the caps are checked again; the attempts are strictly sequential;
  #   * WhatsApp accepted the message → nothing more here; "pending" or "slow"
  #     never triggers SMS. A later definitive failure arrives as a provider
  #     callback (Verification::DeliveryStatus), which invalidates the code and
  #     re-enqueues this job on SMS with a new code;
  #   * transient failures (outcome unknown) retry on the same channel with a
  #     new code (RETRY_WAITS); when WhatsApp's retries are exhausted the next
  #     attempt goes by SMS;
  #   * at most one fallback per send (fallback_at; unique fallback_of_id), and
  #     it never consumes a user resend;
  #   * SMS is used only while it is AVAILABLE (live and its breaker closed),
  #     as in the provider-callback path: a merely enabled channel (the Fake
  #     adapter in development) never receives a fallback (BUG-086, D1).
  # Both channels failing leaves the challenge pending with no valid code and
  # delivery_state "failed": the user may resend (cooldowns and limits apply).
  class DeliverCodeJob < ApplicationJob
    queue_as :otp

    TEMPLATE   = "verification_code".freeze
    CATEGORY   = "verification".freeze
    RETRY_WAITS = [ 10.seconds, 30.seconds ].freeze

    Plan = Data.define(:channel, :idempotency_key, :fallback_of_id, :fallback_reason)
    # final: the last Messaging::DeliveryResult; channel: its channel;
    # fallback_reason: set when this job fell back to SMS.
    Outcome = Data.define(:final, :channel, :fallback_reason, :capped)

    def perform(challenge_id, attempt = 1)
      challenge, code, plan = prepare(challenge_id)
      return unless code

      outcome = with_destination_lock(challenge.destination_digest) { send_code(challenge, code, plan) }
      code = nil # rubocop:disable Lint/UselessAssignment -- drop the reference as early as possible
      finish(challenge_id, challenge.code_digest, outcome, attempt)
    end

    private

    def prepare(challenge_id)
      Challenge.transaction do
        challenge = Challenge.lock.find_by(id: challenge_id)
        next [ nil, nil, nil ] unless deliverable?(challenge)

        code    = Codes.generate
        now     = Time.current
        channel = challenge.delivery_channel || challenge.channel
        number  = challenge.deliveries_count + 1
        plan    = Plan.new(channel: channel, idempotency_key: idempotency_key(challenge, number),
                           fallback_of_id: pending_fallback_of(challenge), fallback_reason: challenge.fallback_reason)
        challenge.update!(code_digest: Codes.digest(challenge, code), code_issued_at: now,
                          code_expires_at: now + Policy.validity(channel, challenge.purpose), deliveries_count: number,
                          delivery_channel: channel)
        [ challenge, code, plan ]
      end
    end

    # Pending, real, needing a code, still alive and expecting a delivery (a
    # challenge whose delivery already failed waits for a user resend).
    def deliverable?(challenge)
      challenge.present? && challenge.pending? && !challenge.decoy && challenge.code_digest.nil? &&
        challenge.destination.present? && !challenge.lifetime_over? &&
        [ nil, "queued" ].include?(challenge.delivery_state)
    end

    # A fallback scheduled by finish or by a provider callback replaces the
    # failed WhatsApp delivery that is still the challenge's last one.
    def pending_fallback_of(challenge)
      return nil unless challenge.fallback_used? && challenge.last_delivery_id

      Messaging::Delivery.where(id: challenge.last_delivery_id, channel: FALLBACK_CHANNELS.keys).pick(:id)
    end

    # One key per provider send; derived from the random public id, never
    # revealing it.
    def idempotency_key(challenge, number)
      "otp-#{Digest::SHA256.hexdigest("#{challenge.public_id}:#{number}")[0, 40]}"
    end

    def send_code(challenge, code, plan)
      return Outcome.new(final: nil, channel: plan.channel, fallback_reason: nil, capped: true) if destination_capped?(challenge)

      result = deliver(challenge, code, plan.channel, plan.idempotency_key, plan.fallback_of_id, plan.fallback_reason)
      fallback = FALLBACK_CHANNELS[plan.channel]
      unless fallback && !challenge.fallback_used? && immediate_rejection?(result) && fallback_possible?(fallback, challenge)
        return Outcome.new(final: result, channel: plan.channel, fallback_reason: nil, capped: false)
      end

      reason = fallback_reason(plan.channel, result)
      return Outcome.new(final: result, channel: plan.channel, fallback_reason: nil, capped: true) if destination_capped?(challenge)

      # Same code (still in memory, still the only valid one), new channel. Its
      # expiry is NOT changed (owner decision 2026-12-21): the SMS states the
      # code's own window (10 minutes for a WhatsApp code), so the expires_at
      # already returned to the app stays exact.
      second = deliver(challenge, code, fallback, "#{plan.idempotency_key}-#{fallback}", result.delivery_id, reason)
      Outcome.new(final: second, channel: fallback, fallback_reason: reason, capped: false)
    end

    def deliver(challenge, code, channel, idempotency_key, fallback_of_id, fallback_reason)
      Messaging.deliver(
        channel: channel, destination: challenge.destination, template: TEMPLATE, category: CATEGORY,
        locale: challenge.locale, business_id: challenge.business_id,
        variables: { code: code, minutes: code_minutes(challenge) },
        idempotency_key: idempotency_key, fallback_of_id: fallback_of_id, fallback_reason: fallback_reason
      )
    end

    # The validity the message states: the window of THIS code, exactly as
    # prepare stored it (generated for its channel: WhatsApp 10, SMS 5, ...).
    # A same-code SMS fallback therefore states the WhatsApp window it really has.
    def code_minutes(challenge)
      ((challenge.code_expires_at - challenge.code_issued_at) / 60).round
    end

    # WhatsApp said a final "no" (or was not usable at all): no message can
    # arrive on it, so SMS is safe to send now.
    def immediate_rejection?(result)
      result.definitive_failure? || result.skipped?
    end

    def fallback_reason(channel, result)
      kind = result.skipped? ? "unavailable" : result.failure_kind
      "#{channel}_#{kind}"
    end

    # Records the outcome under the challenge lock, unless a resend or a
    # cancellation already replaced this code.
    def finish(challenge_id, digest, outcome, attempt)
      next_job = nil
      Challenge.transaction do
        challenge = Challenge.lock.find_by(id: challenge_id)
        next unless challenge&.pending? && challenge.code_digest == digest

        now   = Time.current
        attrs = { delivery_channel: outcome.channel }
        attrs[:last_delivery_id] = outcome.final.delivery_id if outcome.final&.delivery_id
        attrs.merge!(fallback_at: now, fallback_reason: outcome.fallback_reason) if outcome.fallback_reason

        if outcome.capped
          # The generated code was never sent, so it must not stay valid.
          challenge.update!(attrs.merge(code_digest: nil, code_issued_at: nil, delivery_state: "failed"))
        elsif outcome.final.sent?
          challenge.update!(attrs.merge(delivery_state: "submitted"))
        else
          next_job = after_failure(challenge, attrs, outcome, attempt, now)
        end
      end
      self.class.set(wait: next_job[:wait]).perform_later(challenge_id, next_job[:attempt]) if next_job
    end

    # No undelivered code stays valid. Then: retry the same channel while a
    # transient failure has retries left; else fall back once from WhatsApp to
    # SMS; else the delivery has failed.
    def after_failure(challenge, attrs, outcome, attempt, now)
      attrs = attrs.merge(code_digest: nil, code_issued_at: nil)
      retry_wait = RETRY_WAITS[attempt - 1]
      fallback   = FALLBACK_CHANNELS[outcome.channel]

      if challenge.lifetime_over?
        challenge.update!(attrs.merge(delivery_state: "failed"))
        nil
      elsif outcome.final.failure_kind&.to_sym == :transient && retry_wait
        challenge.update!(attrs.merge(delivery_state: "queued"))
        { wait: retry_wait, attempt: attempt + 1 }
      elsif fallback && !challenge.fallback_used? && !attrs.key?(:fallback_at) && fallback_possible?(fallback, challenge)
        challenge.update!(attrs.merge(delivery_state: "queued", delivery_channel: fallback, fallback_at: now,
                                      fallback_reason: fallback_reason(outcome.channel, outcome.final)))
        { wait: nil, attempt: 1 }
      else
        challenge.update!(attrs.merge(delivery_state: "failed"))
        nil
      end
    end

    # The fallback channel may take this destination now: available (live, not
    # tripped — Verification::DeliveryStatus checks the same) and allowed for
    # the destination's country.
    def fallback_possible?(fallback, challenge)
      Messaging.available?(fallback) && Messaging.deliverable?(fallback, challenge.destination)
    end

    # One sender at a time per destination (session advisory lock): the cap
    # check and the delivery row Messaging records happen under the same lock,
    # so concurrent jobs — across purposes, resends and workers — can never
    # exceed the D17 caps (audit: cap race). Held only for this destination,
    # never across other destinations or channels.
    LOCK_NAMESPACE = 0x4F54 # "OT"

    def with_destination_lock(digest)
      connection = Challenge.connection
      key = "hashtext(#{connection.quote(digest)})"
      connection.execute("SELECT pg_advisory_lock(#{LOCK_NAMESPACE}, #{key})")
      yield
    ensure
      connection&.execute("SELECT pg_advisory_unlock(#{LOCK_NAMESPACE}, #{key})") if key
    end

    # Silent: counted on the destination across all challenges and channels
    # (every WhatsApp and SMS attempt counts), so the answer the user saw (and
    # a decoy's) is unaffected.
    def destination_capped?(challenge)
      digest = challenge.destination_digest
      Messaging::Delivery.attempts_to(destination_digest: digest, category: CATEGORY, since: 1.hour.ago) >= Policy::DESTINATION_PER_HOUR ||
        Messaging::Delivery.attempts_to(destination_digest: digest, category: CATEGORY, since: 1.day.ago) >= Policy::DESTINATION_PER_DAY
    end
  end
end
