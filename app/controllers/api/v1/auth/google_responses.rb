module Api
  module V1
    module Auth
      # Shared plumbing of the Google Sign-In endpoints (docs/architecture/google_sign_in.md §10):
      # the explicit activation gate (G-6), no-store, and the standard-envelope
      # rendering of service outcomes. Error details carry a stable
      # `google.<reason>` code. Every token or nonce problem is one opaque 401
      # (G-3). After a VALID token, the account outcomes are explicit
      # (authentication modernization 2026-12-19): `auth.<outcome>` (AccountOutcomes)
      # and google.identity_conflict.
      module GoogleResponses
        extend ActiveSupport::Concern
        include AccountOutcomes

        UNAVAILABLE_RETRY_AFTER = 30

        included do
          # Inactive until explicitly enabled: the endpoints do not exist.
          before_action -> { render_api_error(:not_found) unless OrganizationAccess::Identity::Google.enabled? }
          after_action -> { response.headers["Cache-Control"] = "no-store"; response.headers["Pragma"] = "no-cache" }
        end

        private

        FAILURES = {
          invalid:             :unauthenticated,
          unavailable:         :service_unavailable,
          password_invalid:    :business_rule_violation,
          token_invalid:       :business_rule_violation,
          email_unverified:    :business_rule_violation,
          already_linked:      :conflict,
          identity_conflict:   :conflict,
          not_linked:          :not_found,
          last_sign_in_method: :business_rule_violation,
          audit_failed:        :business_rule_violation
        }.freeze

        def render_google_failure(error, account: nil)
          return render_account_outcome(error, account: account) if account_outcome?(error)

          error = FAILURES.key?(error) ? error : :invalid
          return render_api_error(:unauthenticated, message: google_message(:invalid_credentials)) if error == :invalid

          response.set_header("Retry-After", UNAVAILABLE_RETRY_AFTER.to_s) if error == :unavailable
          reason = error == :audit_failed ? :link_failed : error
          render_api_error(FAILURES.fetch(error), message: google_message(reason), details: [ { code: "google.#{reason}" } ])
        end

        def google_message(reason) = I18n.t("google_sign_in.errors.#{reason}")

        # Rate-limit key for anonymous Google endpoints (no identifier exists
        # before the token is verified).
        def google_ip_key = request.remote_ip.to_s
      end
    end
  end
end
