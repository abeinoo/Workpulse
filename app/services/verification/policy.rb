module Verification
  # The approved one-time-code policy (OTP-D17, TQ-4). Changing any value needs
  # owner approval.
  module Policy
    CODE_LENGTH = 6

    # Validity of each code, from the moment it is generated (TQ-4: every resend
    # issues a fresh code with a full window).
    #
    # WhatsApp: 10 minutes (owner decision 2026-12-21). It MUST equal the
    # code_expiration_minutes of the approved Meta authentication template
    # (workpulse_verification_code): Meta prints that fixed expiry under the
    # code (en_US; the approved ar version has no expiry footer — read
    # 2026-12-22), and the send request cannot change it.
    VALIDITY = { "sms" => 5.minutes, "whatsapp" => 10.minutes, "email" => 10.minutes }.freeze

    # Purpose overrides, per channel. Email sign-in codes (owner policy
    # 2026-12-19, docs/architecture/authentication_modernization.md): 5 minutes.
    # Every other purpose/channel pair keeps the per-channel value above, so a
    # WhatsApp code always matches its template's printed expiry.
    PURPOSE_VALIDITY = { "sign_in" => { "email" => 5.minutes }.freeze }.freeze

    # Cooldown before resend #1, #2, #3 (from the previous send).
    RESEND_COOLDOWNS = [ 60.seconds, 120.seconds, 300.seconds ].freeze
    MAX_RESENDS      = 3 # additional sends, channel switches included (D8)
    MAX_ATTEMPTS     = 5 # per challenge, across resends

    # Silent per-destination caps (all purposes and channels together).
    DESTINATION_PER_HOUR = 5
    DESTINATION_PER_DAY  = 10

    # How long a verified proof may still be consumed, and the grant lifetime
    # used by the callers (generates_token_for).
    PROOF_LIFETIME = 10.minutes
    GRANT_LIFETIME = 10.minutes

    # Hard end of a challenge: initial send + all cooldowns + the longest
    # validity, with margin. Past it nothing can be resent or verified.
    CHALLENGE_LIFETIME = 30.minutes

    module_function

    def validity(channel, purpose = nil)
      PURPOSE_VALIDITY.dig(purpose.to_s, channel.to_s) || VALIDITY.fetch(channel.to_s)
    end

    def cooldown_after(resends_count) = RESEND_COOLDOWNS.fetch(resends_count, RESEND_COOLDOWNS.last)
  end
end
