module Api
  module V1
    class SessionsController < BaseController
      include LoginPayload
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

      def create
        user = find_user(session_params[:login].to_s.strip)

        if user&.active? && user.valid_password?(session_params[:password])
          sign_in(user)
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
