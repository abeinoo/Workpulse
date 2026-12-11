module Api
  module V1
    module Auth
      # API token sign-in, rotation and device logout (PR #223 §6, §9; T-1…T-3).
      # Standard envelope; token responses are never cached. Credentials are
      # checked exactly like the cookie login (same lookup, active?, password,
      # one failure message, same limits).
      class TokensController < BaseController
        standard_api_contract!

        # Inactive until explicitly enabled (audit M5): the endpoints do not exist.
        before_action -> { render_api_error(:not_found) unless OrganizationAccess::ApiTokens.enabled? }
        include LoginPayload

        skip_before_action :authenticate_user!, only: %i[create refresh]
        skip_api_authorization_check :create, :refresh, :destroy,
                                     reason: "authentication flow: issues, rotates or ends the caller's own API session; no record access"

        after_action -> { response.headers["Cache-Control"] = "no-store"; response.headers["Pragma"] = "no-cache" }

        rate_limit to: 10, within: 5.minutes, only: :create, name: "token-login-identifier",
                   by: :login_rate_limit_key, with: -> { render_rate_limited(retry_after: 5.minutes) },
                   store: Api::RateLimitStore
        rate_limit to: 60, within: 1.minute, only: :create, name: "token-login-ip",
                   with: -> { render_rate_limited(retry_after: 1.minute) }, store: Api::RateLimitStore
        rate_limit to: 30, within: 5.minutes, only: :refresh, name: "token-refresh",
                   by: -> { "#{request.remote_ip}:#{OrganizationAccess::ApiTokens.digest(params[:refresh_token].to_s)}" },
                   with: -> { render_rate_limited(retry_after: 5.minutes) }, store: Api::RateLimitStore

        def create
          user = find_user(params.require(:login).to_s.strip)
          unless user&.active? && user.valid_password?(params.require(:password).to_s)
            return render_api_error(:unauthenticated, message: "Invalid credentials")
          end

          pair = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: device_params, ip: request.remote_ip)
          render_api_success(token_body(pair).merge(user: user_payload(user)), status: :created)
        end

        def refresh
          pair = OrganizationAccess::ApiTokens::Refresher.new.call(refresh_token: params.require(:refresh_token),
                                                                   ip: request.remote_ip)
          return render_api_error(:unauthenticated) if pair.nil?

          render_api_success(token_body(pair))
        end

        # Log out this device: only with an access token (the cookie realm has /auth/logout).
        def destroy
          session = current_api_session
          return render_api_error(:unauthenticated) if session.nil?

          OrganizationAccess::ApiTokens::Revoker.revoke!(session: session, reason: :logout, actor: current_user)
          render_api_success({ revoked: true })
        end

        private

        def token_body(pair)
          { access_token: pair.access_token, access_token_expires_at: pair.access_token_expires_at.iso8601,
            refresh_token: pair.refresh_token, refresh_token_expires_at: pair.refresh_token_expires_at.iso8601,
            session: { id: pair.session.public_id } }
        end

        def device_params
          device = params[:device]
          return {} unless device.respond_to?(:permit)

          device.permit(:name, :platform, :app_version, :install_id).to_h.symbolize_keys
        end

        def find_user(login)
          login.include?("@") ? User.find_by("LOWER(email) = ?", login.downcase) : User.find_by_phone_login(login)
        end

        def login_rate_limit_key
          login = params[:login].to_s.strip.downcase
          login = PhoneNumber.comparison_key(login) || login unless login.include?("@")
          "#{request.remote_ip}:#{Digest::SHA256.hexdigest(login)}"
        end
      end
    end
  end
end
