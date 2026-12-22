module OrganizationAccess
  module ApiTokens
    # Rules that apply only to sessions created by phone sign-in, on both
    # transports (docs/architecture/phone_otp_sign_in.md §8.6.1, §8.6.3).
    # Sessions of every other method never reach this module.
    module PhoneSession
      SIGN_IN_METHOD = "phone_otp".freeze

      module_function

      def phone?(session) = session.sign_in_method == SIGN_IN_METHOD

      # Whether the session may still be used. A session that ended for a reason
      # nothing recorded yet is revoked with that reason; the refusal never
      # depends on the revocation succeeding.
      #
      # Plain reads only: a refresh holds its session row, and waiting here for
      # the switch would deadlock with a disable (SR-4).
      def usable?(session, user)
        reason = ending_reason(session, user)
        return true if reason.nil?

        Revoker.revoke_ended!(session: session, reason: reason)
        false
      end

      # The generations alone refuse everything the business or the feature
      # ended; the later checks are defence in depth.
      def ending_reason(session, user)
        business = user.business
        switch   = PhoneSignInSwitch.current
        return "feature_disabled" if switch.nil? || session.feature_generation != switch.generation
        return "business_deactivated" unless business.active?
        return "feature_disabled" unless Identity::Flags.phone_sign_in_on?(business, switch)
        return "contact_changed" if session.user_generation != user.phone_session_generation
        return "contact_changed" if session.business_generation != business.phone_session_generation

        # The number and its trust are unchanged (user generation), so only the
        # password can differ.
        "password_changed" unless fingerprint_matches?(session, user)
      end

      def fingerprint_matches?(session, user)
        ActiveSupport::SecurityUtils.secure_compare(session.credential_fingerprint, ApiTokens.phone_fingerprint(user))
      end
    end
  end
end
