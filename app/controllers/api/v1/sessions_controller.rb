module Api
  module V1
    class SessionsController < BaseController
      include LoginPayload
      include Auth::PasswordLoginPolicy
      skip_before_action :authenticate_user!, only: [:create]
      skip_api_authorization_check :create, :destroy,
                                   reason: "authentication flow: signs the caller's own session in or out; no record access"

      # Brute-force protection (docs/api/conventions.md → "Rate limiting").
      # Per login identifier (hashed, so no email/phone lands in cache keys) and
      # a looser per-IP cap sized for a whole salon behind one Wi-Fi address.
      rate_limit to: 10, within: 5.minutes, only: :create, name: "login-identifier",
                 by:    :login_rate_limit_key,
                 with:  -> { render_rate_limited(retry_after: 5.minutes) },
                 store: Api::RateLimitStore
      rate_limit to: 60, within: 1.minute, only: :create, name: "login-ip",
                 with:  -> { render_rate_limited(retry_after: 1.minute) },
                 store: Api::RateLimitStore

      # Declared after the rate limits, so a refused browser login still counts
      # against them. Ordinary password login is deprecated
      # (docs/architecture/authentication_modernization.md §3).
      before_action :enforce_password_login_policy, only: :create
      before_action :verify_browser_login, only: :create

      def create
        user = find_user(session_params[:login].to_s.strip)

        if user&.active? && user.valid_password?(session_params[:password])
          # Rotate the session's CSRF token on sign-in, as the web sign-in does,
          # so a token issued before the login is not accepted after it.
          # event: :authentication is the event a web sign-in raises (Devise's
          # CSRF cleaner listens for it; the default :set_user skips it). The
          # cleaner also stands down when the request's last Warden strategy was
          # Rememberable (a stale remember-me cookie), so the token is reset
          # explicitly as well. The session itself is renewed either way.
          sign_in(user, event: :authentication)
          request.reset_csrf_token
          render_success(user_payload(user))
        else
          render_error("Invalid credentials", status: :unauthorized)
        end
      end

      def destroy
        sign_out(current_user)
        render_success({ message: "Logged out successfully" })
      end

      private

      # A login sent by a browser (Origin / Sec-Fetch-* present — see
      # BaseController#browser_request?) needs the CSRF token of that browser's
      # own session (X-CSRF-Token header or authenticity_token parameter), or it
      # is refused with 403 before any credential is read. The cookie-write
      # check in BaseController covers a browser that is already signed in; this
      # covers one that is not. Native clients send no browser headers and keep
      # the current behaviour; the web sign-in (Devise) is a different endpoint.
      def verify_browser_login
        return unless browser_request?
        return if cookie_write_verified?

        log_unverified_cookie_write("api.login_csrf_refused")
        render_csrf_refused
      end

      def find_user(login)
        if login.include?("@")
          User.find_by("LOWER(email) = ?", login.downcase)
        else
          User.find_by_phone_login(login)
        end
      end

      def login_rate_limit_key
        session_param = params[:session]
        login = (session_param.respond_to?(:key?) ? session_param[:login] : nil).to_s.strip.downcase
        # Equivalent phone formats reach the same account, so they share one
        # bucket — rotating "01…" / "+20…" / "20…" must not reset the limit.
        login = PhoneNumber.comparison_key(login) || login unless login.include?("@")
        "#{request.remote_ip}:#{Digest::SHA256.hexdigest(login)}"
      end

      def session_params
        params.require(:session).permit(:login, :password)
      end
    end
  end
end
