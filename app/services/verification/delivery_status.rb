module Verification
  # Applies provider delivery-status updates (Messaging::StatusCallbacks
  # listener, registered in config/initializers/messaging_status_listeners.rb)
  # to the challenge whose CURRENT code the delivery carries.
  #
  #   delivered / read → delivery_state "delivered";
  #   failed (a definitive outcome reported by the provider):
  #     WhatsApp, no fallback yet for this send, SMS possible → the code is
  #       invalidated at once and the delivery job re-enqueued on SMS, where a
  #       new code is generated (never both codes valid; same challenge; no
  #       resend consumed);
  #     otherwise → the code is invalidated, delivery_state "failed" (the user
  #       may resend).
  #   accepted, or no update at all (WhatsApp slow) → nothing.
  #
  # Idempotent: the challenge row lock plus "must still be the last delivery
  # and still submitted" make a repeated, late or out-of-order update a no-op,
  # so the same callback can never cause a second SMS.
  module DeliveryStatus
    module_function

    def apply(update)
      return unless update.category == DeliverCodeJob::CATEGORY

      fallback_id = nil
      Challenge.transaction do
        challenge = Challenge.lock.find_by(last_delivery_id: update.delivery_id)
        next unless challenge&.pending? && challenge.delivery_state == "submitted"

        if update.delivered?
          challenge.update!(delivery_state: "delivered")
        elsif update.failed?
          fallback_id = fail_delivery!(challenge, update)
        end
      end
      DeliverCodeJob.perform_later(fallback_id) if fallback_id
    end

    def fail_delivery!(challenge, update)
      channel  = challenge.delivery_channel || challenge.channel
      fallback = FALLBACK_CHANNELS[channel]
      invalidate = { code_digest: nil, code_issued_at: nil }

      if fallback && !challenge.fallback_used? && !challenge.lifetime_over? &&
         Messaging.available?(fallback) && Messaging.deliverable?(fallback, challenge.destination)
        challenge.update!(invalidate.merge(delivery_channel: fallback, delivery_state: "queued", fallback_at: Time.current,
                                           fallback_reason: "#{channel}_#{update.failure_kind.presence || 'failed'}"))
        challenge.id
      else
        challenge.update!(invalidate.merge(delivery_state: "failed"))
        nil
      end
    end

    private_class_method :fail_delivery!
  end
end
