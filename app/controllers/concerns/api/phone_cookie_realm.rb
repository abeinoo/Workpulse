module Api
  # The phone sign-in cookie on /api/v1 requests — compatibility release
  # (docs/architecture/phone_otp_sign_in.md §8.4; phone_otp_implementation_plan.md §4.1).
  #
  # Phone sign-in does not exist in this release. A browser can still hold its
  # cookie while releases are mixed or after a rollback. Ignoring that cookie
  # would answer with the account of the HTML session in the same browser —
  # another person — so an API request that relies on it is refused instead:
  # 401 `auth.api_session_ended`, and the cookie is cleared.
  #
  # The same holds for a request that names the phone realm in REALM_HEADER,
  # with or without the cookie: a browser drops the cookie when it restarts,
  # while the HTML "remember me" cookie survives, so the cookie's absence must
  # never let such a request fall back to the HTML user.
  #
  # Such a request never reads, sets or clears Warden and never writes the
  # Rails session cookie. Bearer requests and the public actions below ignore
  # the phone cookie and behave exactly as before. HTML pages never read the
  # cookie or the header.
  #
  # Include after Api::ErrorHandling (its authenticate_user! must be found second).
  module PhoneCookieRealm
    extend ActiveSupport::Concern

    # The __Host- prefix needs HTTPS, so plain-HTTP development and test use a
    # name without it. Each environment recognises its own name only.
    PRODUCTION_COOKIE = "__Host-wp_phone_session".freeze
    LOCAL_COOKIE      = "wp_phone_session".freeze

    # Sent by the web client on every API request it makes for a phone sign-in.
    # Not a credential: it can only make a request answer as the phone session
    # or be refused, never as anybody else. The value is `api_cookie` (the realm
    # of GET /me); any value counts, so a request that names a realm never falls
    # back to another one.
    REALM_HEADER = "X-WorkPulse-Auth-Realm".freeze

    # Actions that never act for a signed-in user (plus the cookie logout,
    # which ends only the HTML session). Any other action is treated as
    # authenticated; spec/architecture/api_phone_realm_spec.rb compares this
    # list with the actions that skip authenticate_user!.
    PUBLIC_ACTIONS = {
      "sessions"              => %w[create destroy],
      "auth/tokens"           => %w[create refresh],
      "auth/email_otps"       => %w[create resend create_session create_tokens],
      "auth/google_sessions"  => %w[create],
      "auth/google_tokens"    => %w[create],
      "auth/google_nonces"    => %w[create], # purpose=sign_in only, see #public_api_action?
      "auth/activations"      => %w[create resend status verify complete],
      "auth/csrf_tokens"      => %w[show],
      "registration_links"    => %w[resolve],
      "registration_requests" => %w[create resend status verify]
    }.freeze

    def self.cookie_name(env: Rails.env) = env.production? ? PRODUCTION_COOKIE : LOCAL_COOKIE

    included do
      prepend_before_action :refuse_phone_cookie, if: :phone_realm?
    end

    def current_user = phone_realm? ? nil : super
    def user_signed_in? = phone_realm? ? false : super

    def authenticate_user!(*args)
      return super unless phone_realm?

      refuse_phone_cookie unless performed?
    end

    private

    # Decided once, from the headers and the action name only, before any
    # callback can load the session. `skip` makes the session middleware write
    # no session cookie; it is never unset, so nothing can undo it.
    def process_action(*)
      @phone_realm = !public_api_action? && (phone_realm_requested? || (phone_cookie_presented? && !bearer_access_token))
      request.session_options[:skip] = true if @phone_realm
      super
    end

    def phone_realm? = @phone_realm == true

    def phone_cookie_presented? = request.cookies.key?(PhoneCookieRealm.cookie_name)

    def phone_realm_requested? = !request.get_header("HTTP_X_WORKPULSE_AUTH_REALM").nil?

    def public_api_action?
      return false unless PUBLIC_ACTIONS[controller_path.delete_prefix("api/v1/")]&.include?(action_name)
      return true unless controller_path == "api/v1/auth/google_nonces"

      params[:purpose].to_s == "sign_in"
    rescue ActionDispatch::Http::Parameters::ParseError
      false # an unreadable body is not proof of a public request
    end

    # Always the standard error envelope, also on legacy-contract controllers:
    # the client needs the code to know that this sign-in ended.
    def refuse_phone_cookie
      set_locale # this runs before the callback that would set it
      cookies.delete(PhoneCookieRealm.cookie_name, path: "/", secure: Rails.env.production?,
                                                   httponly: true, same_site: :strict)
      response.headers["Cache-Control"] = "no-store"
      message = I18n.t("api.errors.api_session_ended")
      render_api_error(:unauthenticated, message: message,
                                         details: [ { code: "auth.api_session_ended", message: message } ])
    end

    def api_log_actor
      return super unless phone_realm?

      { user_id: nil, business_id: nil, api_session_id: nil, auth_realm: "api_cookie" }
    end
  end
end
