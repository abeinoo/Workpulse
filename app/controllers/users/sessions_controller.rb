class Users::SessionsController < Devise::SessionsController
  # Two-step web sign-in (SEC-SIGNIN-1,
  # docs/security/web_sign_in_identifier_branching_decision.md):
  #
  #   GET  /users/sign_in             step 1 — phone number with country code (#new);
  #                                   ?with=email switches it to an email field
  #   POST /users/sign_in/identifier  resolve it (#identify), then either
  #   GET  /users/sign_in/password    A: the password screen (#password), or
  #   GET  /users/sign_in/welcome     B: "New to Work Pulse" (#new_to_work_pulse)
  #   POST /users/sign_in             Devise's own #create, unchanged
  #
  # What was typed is kept in the encrypted session between the steps, never in
  # a URL. OrganizationAccess::Identity::SignInIdentifier turns the input into
  # an identifier and SignInResolution picks the next screen; this controller
  # orchestrates.
  IDENTIFIER_KEY = :sign_in_identifier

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

  # The identifier step has its own buckets with the same limits and the same
  # throttled answer for every identifier. The sweep guard lives in
  # SignInResolution.
  prepend_before_action :throttle_lookup_by_identifier, only: :identify
  prepend_before_action :throttle_lookup_by_ip,         only: :identify

  prepend_before_action :require_no_authentication, only: %i[identify password new_to_work_pulse]
  before_action :require_typed_identifier, only: %i[password new_to_work_pulse]
  after_action  :no_store, only: %i[new identify password new_to_work_pulse]

  # GET — step 1. Devise's failure app also "recalls" this action for a failed
  # POST /users/sign_in (wrong password, inactive account); that answer is the
  # password screen again, with Devise's own message.
  def new
    return render_password_step if request.post?

    assign_identifier_form(params.key?(:with) ? { "mode" => params[:with] } : typed_session)
    super
  end

  def identify
    identifier = sign_in_identifier.build(**identifier_params)
    result = OrganizationAccess::Identity::SignInResolution.call(identifier: identifier, ip: request.remote_ip)
    unless result.ok?
      return render_identifier_step(t("auth.sign_in.invalid_#{sign_in_identifier.mode(identifier_params[:mode])}"),
                                    :unprocessable_content, identifier_params.stringify_keys)
    end

    session[IDENTIFIER_KEY] = identifier_params.stringify_keys.merge("display" => identifier.display, "login" => result.record.login)
    redirect_to(result.record.screen == :password ? password_user_session_path : new_to_work_pulse_user_session_path)
  end

  def password
    render_password_step
  end

  def new_to_work_pulse
    @display = typed_session["display"]
    @activation_available = OrganizationAccess::Identity::Flags.activation_offered?
  end

  def create
    super { session.delete(IDENTIFIER_KEY) }
  end

  private

  def sign_in_identifier = OrganizationAccess::Identity::SignInIdentifier

  def identifier_params
    @identifier_params ||= params.permit(:mode, :country, :phone, :email).to_h.symbolize_keys
                                 .then { |p| p.merge(mode: sign_in_identifier.mode(p[:mode])) }
  end

  def typed_session = session[IDENTIFIER_KEY].is_a?(Hash) ? session[IDENTIFIER_KEY] : {}

  # Step 1's fields: the mode and what was typed (to redisplay it).
  def assign_identifier_form(typed)
    @mode    = sign_in_identifier.mode(typed["mode"])
    @country = sign_in_identifier.country(typed["country"])
    @phone   = typed["phone"].to_s
    @email   = typed["email"].to_s
    @countries = sign_in_identifier.countries
    @selected_country = @countries.find { |c| c[:code] == @country }
  end

  # The password screen. `login` is what Devise authenticates (the form that
  # found the account); the person sees what they typed.
  def render_password_step
    self.resource = resource_class.new(sign_in_params)
    clean_up_passwords(resource)
    typed = typed_session
    @login = resource.login.presence || typed["login"].to_s
    @display = typed["login"] == @login ? typed["display"] : @login
    render :password
  end

  # Step 1 again with a message. A throttled answer passes nothing typed, so it
  # is byte-for-byte the same whatever was typed (only the mode is kept).
  def render_identifier_step(message, status, typed = { "mode" => identifier_params[:mode] })
    self.resource = resource_class.new
    assign_identifier_form(typed)
    resource.errors.add(:base, message)
    render :new, status: status
  end

  def require_typed_identifier
    redirect_to new_user_session_path if typed_session["login"].blank?
  end

  def no_store
    response.headers["Cache-Control"] = "no-store"
  end

  # Counters through the public cache API (Api::RateLimitStore → Rails.cache),
  # not Rails' private ActionController::RateLimiting#rate_limiting.
  def throttle_sign_in_by_login
    throttle("web-login-identifier", to: 10, within: 5.minutes, key: login_rate_limit_key(sign_in_login))
  end

  def throttle_sign_in_by_ip
    throttle("web-login-ip", to: 60, within: 1.minute, key: request.remote_ip)
  end

  def throttle_lookup_by_identifier
    key = "#{request.remote_ip}:#{Digest::SHA256.hexdigest(sign_in_identifier.rate_limit_key(**identifier_params))}"
    throttle("web-login-lookup-identifier", to: 10, within: 5.minutes, key: key)
  end

  def throttle_lookup_by_ip
    throttle("web-login-lookup-ip", to: 60, within: 1.minute, key: request.remote_ip)
  end

  def throttle(name, to:, within:, key:)
    count = Api::RateLimitStore.increment("rate-limit:#{controller_path}:#{name}:#{key}", 1, expires_in: within)
    render_identifier_step(t("auth.sign_in.rate_limited"), :too_many_requests) if count && count > to
  end

  def sign_in_login
    user_params = params[:user]
    (user_params.respond_to?(:key?) ? user_params[:login] : nil).to_s
  end

  def login_rate_limit_key(typed)
    login = typed.to_s.strip.downcase
    login = PhoneNumber.comparison_key(login) || login unless login.include?("@")
    "#{request.remote_ip}:#{Digest::SHA256.hexdigest(login)}"
  end
end
