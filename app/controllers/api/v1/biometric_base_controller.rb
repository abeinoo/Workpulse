module Api
  module V1
    # Base controller for biometric device endpoints.
    # Authenticates via device token — not Devise session.
    class BiometricBaseController < ActionController::API
      include ApiResponder
      include Api::RequestContext

      # Failed device authentications per client IP: past FAILED_AUTH_LIMIT within
      # FAILED_AUTH_WINDOW, a failed attempt is answered 429 instead of 401. A
      # valid token is never refused because of other failures from the same IP —
      # several devices of one branch share an address, and one misconfigured
      # device must not stop the others from recording punches. (Tokens are
      # 256-bit random, so guessing is not the threat this limit addresses.)
      FAILED_AUTH_LIMIT  = 30
      FAILED_AUTH_WINDOW = 5.minutes
      # Requests per authenticated device. Sized well above what a device sends
      # (one request per punch, including a burst replay after being offline).
      DEVICE_REQUESTS_PER_MINUTE = 600

      before_action :authenticate_device!
      rate_limit to: DEVICE_REQUESTS_PER_MINUTE, within: 1.minute, name: "device",
                 by:    -> { @current_device.id },
                 with:  -> { render_too_many_requests(1.minute) },
                 store: Api::RateLimitStore

      private

      # Structured request logs identify the device, not a user.
      def api_log_actor
        { device_id: @current_device&.id, business_id: @current_device&.business_id }
      end

      def authenticate_device!
        @current_device = BiometricDevice.authenticate(extract_token)

        unless @current_device
          return render_too_many_requests(FAILED_AUTH_WINDOW) if record_failed_authentication > FAILED_AUTH_LIMIT

          render_unauthorized("Invalid or missing device token")
          return
        end

        @current_device.touch(:last_seen_at)
      end

      # The number of failed attempts from this IP in the current window
      # (0 when the cache store keeps no counters, e.g. the test default).
      def record_failed_authentication
        Api::RateLimitStore.increment(failed_auth_key, 1, expires_in: FAILED_AUTH_WINDOW).to_i
      end

      def failed_auth_key = "device-auth-failures:#{request.remote_ip}"

      def render_too_many_requests(retry_after)
        response.set_header("Retry-After", retry_after.to_i.to_s)
        render_error("Too many requests", status: :too_many_requests)
      end

      def extract_token
        auth_header = request.headers["Authorization"]
        return auth_header.delete_prefix("Bearer ").strip if auth_header&.start_with?("Bearer ")
        request.headers["X-Device-Token"].presence
      end

      def current_device
        @current_device
      end

      def current_business
        @current_device.business
      end
    end
  end
end
