module Verification
  # Generates and delivers the current code of one challenge (§12 of the design).
  #
  # The only argument is the challenge id — a code never enters the queue. Under
  # the challenge row lock the job checks the challenge still needs a code,
  # applies the silent per-destination caps (D17), generates the code, stores its
  # HMAC and commits; only then is the code handed to Messaging, from a local
  # variable. A transient failure clears the digest (no undelivered code stays
  # valid) and retries with a NEW code while the challenge is still valid.
  class DeliverCodeJob < ApplicationJob
    queue_as :otp

    TEMPLATE   = "verification_code".freeze
    CATEGORY   = "verification".freeze
    RETRY_WAITS = [ 10.seconds, 30.seconds ].freeze

    def perform(challenge_id, attempt = 1)
      challenge, code = prepare(challenge_id)
      return unless code

      result = Messaging.deliver(
        channel: challenge.channel, destination: challenge.destination, template: TEMPLATE, category: CATEGORY,
        locale: challenge.locale, business_id: challenge.business_id,
        variables: { code: code, minutes: (Policy.validity(challenge.channel) / 60).to_i }
      )
      digest = challenge.code_digest
      code = nil # rubocop:disable Lint/UselessAssignment -- drop the reference as early as possible
      handle_failure(challenge_id, digest, attempt) unless result.sent?
    end

    private

    def prepare(challenge_id)
      Challenge.transaction do
        challenge = Challenge.lock.find_by(id: challenge_id)
        next [ nil, nil ] unless deliverable?(challenge)
        next [ nil, nil ] if destination_capped?(challenge)

        code = Codes.generate
        now  = Time.current
        challenge.update!(code_digest: Codes.digest(challenge, code), code_issued_at: now,
                          code_expires_at: now + Policy.validity(challenge.channel))
        [ challenge, code ]
      end
    end

    def deliverable?(challenge)
      challenge.present? && challenge.pending? && !challenge.decoy && challenge.code_digest.nil? &&
        challenge.destination.present? && !challenge.lifetime_over?
    end

    # Silent: counted on the destination across all challenges, so the answer
    # the user saw (and a decoy's) is unaffected.
    def destination_capped?(challenge)
      digest = challenge.destination_digest
      Messaging::Delivery.attempts_to(destination_digest: digest, category: CATEGORY, since: 1.hour.ago) >= Policy::DESTINATION_PER_HOUR ||
        Messaging::Delivery.attempts_to(destination_digest: digest, category: CATEGORY, since: 1.day.ago) >= Policy::DESTINATION_PER_DAY
    end

    # Clears this attempt's digest (unless a resend already replaced it) and
    # retries while the challenge can still be used.
    def handle_failure(challenge_id, digest, attempt)
      retry_wait = nil
      Challenge.transaction do
        challenge = Challenge.lock.find_by(id: challenge_id)
        next unless challenge&.pending? && challenge.code_digest == digest

        challenge.update!(code_digest: nil, code_issued_at: nil)
        retry_wait = RETRY_WAITS[attempt - 1] unless challenge.lifetime_over?
      end
      self.class.set(wait: retry_wait).perform_later(challenge_id, attempt + 1) if retry_wait
    end
  end
end
