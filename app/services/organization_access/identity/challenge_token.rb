module OrganizationAccess
  module Identity
    # API clients carry a challenge as a signed, purpose-scoped, expiring token
    # wrapping its public id (never the id alone, never a code). The web keeps
    # the public id in the encrypted session instead.
    module ChallengeToken
      LIFETIME = Verification::Policy::CHALLENGE_LIFETIME

      module_function

      def generate(public_id, purpose:)
        verifier.generate(public_id, purpose: "otp_challenge:#{purpose}", expires_in: LIFETIME)
      end

      def resolve(token, purpose:)
        verifier.verified(token.to_s, purpose: "otp_challenge:#{purpose}")
      rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError
        nil
      end

      def verifier = Rails.application.message_verifier("otp_challenge_token")
    end
  end
end
