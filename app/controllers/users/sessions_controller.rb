class Users::SessionsController < Devise::SessionsController
  # Brute-force protection for the web sign-in form (OA-S9, OTP TQ-12), using the
  # same limits, key and store as the API login (Api::V1::SessionsController):
  # per IP and typed login identifier (hashed, so no email or phone lands in a
  # cache key; equivalent phone formats share one bucket) and a looser per-IP
  # cap sized for a whole salon behind one Wi-Fi address.
  #
  # The key depends only on what was typed, never on whether an account exists,
  # so the throttled answer is the same for every identifier (no enumeration).
  # Successful and failed attempts both count, as on the API. Below the limits
  # sign-in behaves exactly as before.
  #
  # The limits are PREPENDED: Devise's own prepended `require_no_authentication`
  # calls `warden.authenticate?` with params authentication allowed, which signs
  # the user in from the posted password before an ordinary `rate_limit`
  # before_action would run. Prepending makes the throttle the first callback.
  prepend_before_action :throttle_sign_in_by_login, only: :create
  prepend_before_action :throttle_sign_in_by_ip,    only: :create

  private

  # Counters through the public cache API (Api::RateLimitStore → Rails.cache),
  # not Rails' private ActionController::RateLimiting#rate_limiting.
  def throttle_sign_in_by_login
    throttle_sign_in("web-login-identifier", to: 10, within: 5.minutes, key: login_rate_limit_key)
  end

  def throttle_sign_in_by_ip
    throttle_sign_in("web-login-ip", to: 60, within: 1.minute, key: request.remote_ip)
  end

  def throttle_sign_in(name, to:, within:, key:)
    count = Api::RateLimitStore.increment("rate-limit:#{controller_path}:#{name}:#{key}", 1, expires_in: within)
    render_sign_in_rate_limited if count && count > to
  end

  def render_sign_in_rate_limited
    self.resource = resource_class.new
    resource.errors.add(:base, t("auth.sign_in.rate_limited"))
    render :new, status: :too_many_requests
  end

  def login_rate_limit_key
    user_params = params[:user]
    login = (user_params.respond_to?(:key?) ? user_params[:login] : nil).to_s.strip.downcase
    login = PhoneNumber.comparison_key(login) || login unless login.include?("@")
    "#{request.remote_ip}:#{Digest::SHA256.hexdigest(login)}"
  end
end
