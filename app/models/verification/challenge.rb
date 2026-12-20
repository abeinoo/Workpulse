module Verification
  # One one-time-code challenge. Use the Verification module's API; this model
  # holds state and invariants only. See db/migrate/20261210110000.
  class Challenge < ApplicationRecord
    self.table_name = "verification_challenges"

    PURPOSES = %w[account_activation password_recovery contact_verification contact_change registration sign_in].freeze
    STATUSES = %w[pending verified consumed expired locked cancelled].freeze
    OPEN     = %w[pending verified].freeze

    # TQ-6: canonical destination, encrypted at rest, cleared when terminal.
    encrypts :destination

    # Polymorphic subject (a User, …) — no domain constant is referenced here.
    belongs_to :subject, polymorphic: true, optional: true

    # The delivery attempt that carries (or last tried to carry) the current code.
    belongs_to :last_delivery, class_name: "Messaging::Delivery", optional: true

    validates :public_id, :destination_digest, :destination_hint, :locale, :last_sent_at, presence: true
    validates :purpose, inclusion: { in: PURPOSES }
    validates :channel, inclusion: { in: Messaging::CHANNELS }
    validates :status, inclusion: { in: STATUSES }
    validates :delivery_channel, inclusion: { in: Messaging::CHANNELS }, allow_nil: true
    validates :delivery_state, inclusion: { in: Verification::DELIVERY_STATES }, allow_nil: true

    scope :open_states, -> { where(status: OPEN) }

    def pending?  = status == "pending"
    def verified? = status == "verified"

    # Past the hard lifetime nothing can be resent or verified any more.
    def lifetime_over?(now = Time.current) = created_at <= now - Policy::CHALLENGE_LIFETIME

    def code_expired?(now = Time.current) = code_expires_at.nil? || code_expires_at <= now

    def resend_available_at = last_sent_at + Policy.cooldown_after(resends_count)

    def resends_remaining = Policy::MAX_RESENDS - resends_count

    # Challenges created before delivery tracking have no state: a stored code
    # digest means a code went out.
    def current_delivery_state
      delivery_state || (code_digest.present? ? "submitted" : "queued")
    end

    def fallback_used? = fallback_at.present?

    # Terminal transition that also drops the encrypted destination.
    def finish!(status, **attributes)
      update!(status: status, destination: nil, **attributes)
    end
  end
end
