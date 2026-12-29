module Api
  module V1
    # Self-service join requests through the public business directory
    # (business discovery, 2026-12-25). Anonymous:
    #
    #   validate — the applicant's employee data (and ID photos, if sent):
    #              field errors before the code step; nothing is stored;
    #   create   — the business (a directory id) + the phone or email to verify
    #              → a one-time code; answers a signed challenge token that
    #              binds the business and the contact;
    #   resend / status — as for every registration code;
    #   verify   — the code + the employee data + both ID photos (multipart)
    #              → the request is created for review. Always 202
    #              "submitted" when accepted (D7).
    #
    # The business is never read from the client after create: verify takes it
    # from the signed challenge token. Nothing here creates or reveals an
    # account (OrganizationAccess::Identity::RegistrationSubmission).
    #
    # TEMPORARY (2026-12-25, while OTP delivery is not operational; see
    # RegistrationSubmission::DIRECTORY_CONTACT_VERIFICATION): create, resend,
    # status and verify answer 404, and instead
    #   submit — the business (a signed directory id) + the employee data +
    #            both ID photos (multipart) → the request is created for
    #            review with NO verified contact. Always 202 "submitted" when
    #            accepted (D7). Same CAPTCHA threshold and budgets as create.
    class BusinessJoinRequestsController < BaseController
      standard_api_contract!
      include Api::V1::Auth::OtpResponses

      skip_before_action :authenticate_user!
      skip_api_authorization_check :validate, :submit, :create, :resend, :status, :verify,
                                   reason: "public self-service join request: anonymous submission for administrator review; no record access"

      otp_status_uncacheable!

      SUBMISSION = OrganizationAccess::Identity::RegistrationSubmission

      before_action :require_contact_verification_route, only: %i[create resend status verify]
      before_action :require_unverified_route, only: :submit

      # The same budgets as registration through a link; submit (which stands
      # in for create while contact verification is off) has the same ones.
      rate_limit to: 5, within: 15.minutes, only: %i[create submit], name: "api-join-identifier",
                 by: :identifier_rate_limit_key, with: -> { render_rate_limited(retry_after: 15.minutes) },
                 store: Api::RateLimitStore
      rate_limit to: OrganizationAccess::Identity::Flags.ip_requests_per_hour, within: 1.hour, only: %i[create submit],
                 name: "api-join-ip", with: -> { render_rate_limited(retry_after: 1.hour) },
                 store: Api::RateLimitStore
      rate_limit to: 30, within: 15.minutes, only: %i[verify resend], name: "api-join-steps-ip",
                 with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore
      rate_limit to: 60, within: 15.minutes, only: :status, name: "api-join-status-ip",
                 with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore
      rate_limit to: 30, within: 15.minutes, only: :validate, name: "api-join-validate-ip",
                 with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore

      def validate
        business = OrganizationAccess::BusinessDirectory.find(params.require(:business_id))
        return render_api_error(:not_found) if business.nil?

        result = submission.validate_profile(business: business, profile_params: profile_params)
        return render_api_success({ valid: true }) if result.ok?
        return render_validation_errors(result.record) if result.error == :profile_invalid

        render_join_failure(result)
      end

      def submit
        business = OrganizationAccess::BusinessDirectory.find(params.require(:business_id))
        return render_api_error(:not_found) if business.nil?

        unless OrganizationAccess::Identity::Captcha.allow?(ip: request.remote_ip, identifier: identifier,
                                                            captcha_token: params[:captcha_token])
          return render_otp_error(:captcha_required, retry_after: 3600)
        end

        result = submission.submit_directory(business: business, profile_params: profile_params, ip_address: request.remote_ip)
        return render_api_success({ status: "submitted" }, status: :accepted) if result.ok?
        return render_validation_errors(result.record) if result.error == :profile_invalid

        render_join_failure(result)
      end

      def create
        business = OrganizationAccess::BusinessDirectory.find(params.require(:business_id))
        return render_api_error(:not_found) if business.nil?

        unless OrganizationAccess::Identity::Captcha.allow?(ip: request.remote_ip, identifier: identifier,
                                                            captcha_token: params[:captcha_token])
          return render_otp_error(:captcha_required, retry_after: 3600)
        end

        result = submission.start_directory(business: business, identifier: identifier,
                                            channel: params[:channel].presence, locale: I18n.locale)
        return render_join_failure(result) unless result.ok?

        token = SUBMISSION.directory_token(handle: result.record, business: business, identifier: identifier)
        render_api_success(otp_handle_payload(result.record, challenge_token: token), status: :accepted)
      end

      def resend
        payload = SUBMISSION.directory_payload(params.require(:challenge_token))
        return render_otp_error(:not_found) if payload.nil?

        result = submission.resend(public_id: payload["public_id"], channel: params[:channel].presence)
        return render_otp_failure(result) unless result.ok?

        render_api_success(otp_handle_payload(result.record, challenge_token: params[:challenge_token]), status: :accepted)
      end

      # Read-only; the challenge token is the capability.
      def status
        payload = SUBMISSION.directory_payload(params.require(:challenge_token))
        return render_otp_error(:not_found) if payload.nil?

        render_otp_status(submission.status(public_id: payload["public_id"]), challenge_token: params[:challenge_token])
      end

      def verify
        payload = SUBMISSION.directory_payload(params.require(:challenge_token))
        return render_otp_error(:not_found) if payload.nil?

        result = submission.verify_directory(payload: payload, otp_code: params.require(:otp_code),
                                             profile_params: profile_params, ip_address: request.remote_ip)
        return render_api_success({ status: "submitted" }, status: :accepted) if result.ok?
        return render_validation_errors(result.record) if result.error == :profile_invalid

        render_join_failure(result)
      end

      private

      def submission = SUBMISSION.new

      # The business does not accept join requests (its own setting,
      # OrganizationAccess::JoinRequestIntake): a business-rule refusal with its
      # own detail code, never an OTP reason. Everything else as before.
      def render_join_failure(result)
        return render_otp_failure(result) unless result.error == :not_accepting

        render_api_error(:business_rule_violation, message: I18n.t("api.business_join_requests.not_accepting"),
                                                   details: [ { code: "join_request.not_accepting" } ])
      end

      def require_contact_verification_route
        render_api_error(:not_found) unless SUBMISSION.directory_contact_verification?
      end

      def require_unverified_route
        render_api_error(:not_found) if SUBMISSION.directory_contact_verification?
      end

      # The applicant's employee data: an explicit whitelist (no job title,
      # no account, employment or business field can be sent).
      def profile_params
        params.fetch(:profile, {}).permit(*RegistrationRequestProfile::PERMITTED)
      end

      # The contact a step's budgets count: the one to verify, or (submit) the
      # applicant's own phone number.
      def identifier
        (params[:phone_number].presence || params[:email].presence || params.dig(:profile, :phone_number).presence).to_s
      end

      def identifier_rate_limit_key
        typed = identifier.strip.downcase
        typed = PhoneNumber.comparison_key(typed) || typed unless typed.include?("@")
        "#{request.remote_ip}:#{Digest::SHA256.hexdigest(typed)}"
      end
    end
  end
end
