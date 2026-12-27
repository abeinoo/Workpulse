module Api
  # The phone sign-in realm of /api/v1 (docs/architecture/phone_otp_sign_in.md
  # §8.4, §8.5; D-1, D-2, D-3).
  #
  # A request is in the realm when it goes to a phone sign-in endpoint, or when
  # its action is not public and it either names the realm in REALM_HEADER or
  # carries the phone cookie without a Bearer token. Its user comes from that
  # cookie only, for this request only:
  #
  #   * Warden and Devise are never called, and the Rails session cookie is never
  #     written, so nothing here can sign anybody in to the HTML application, or
  #     bring back an HTML session that ended meanwhile;
  #   * an invalid or missing cookie is answered 401 `auth.api_session_ended`
  #     (and cleared). It never falls back to the HTML session of the same
  #     browser, which may belong to another person. The cookie ends with the
  #     browser while the HTML "remember me" cookie does not, which is why the
  #     web client names the realm instead of relying on the cookie's presence;
  #   * writes need the exact trusted Origin AND the phone session's own CSRF
  #     token, from every client; there is no exemption for native ones.
  #
  # Every other request runs the existing code unchanged. HTML pages never read
  # the phone cookie.
  #
  # Include after Api::ErrorHandling (its authenticate_user! must be found second).
  module PhoneCookieRealm
    extend ActiveSupport::Concern

    # API code tried to use the HTML session under the phone realm.
    class HtmlSessionAccess < StandardError; end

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
      "auth/activations"      => %w[create resend status verify complete], # retired: always 404
      "auth/invitations"      => %w[open start_email_code resend_email_code verify_email_code verify_google activate],
      "auth/csrf_tokens"      => %w[show],
      "registration_links"    => %w[resolve],
      "registration_requests" => %w[create resend status verify],
      "business_directory"    => %w[index logo],
      "business_join_requests" => %w[validate submit create resend status verify]
    }.freeze

    # The phone sign-in endpoints, always in the realm, and what each one needs:
    #   :anonymous — ignores the cookie; the native apps use it, so a missing
    #                Origin is accepted and a wrong one refused;
    #   :sign_in   — creates the cookie: the Origin is required (login CSRF);
    #   :session   — needs the phone session;
    #   :logout    — always answers; needs the CSRF token when there is a session.
    PHONE_CONTROLLER = "auth/phone_otps".freeze
    PHONE_ENDPOINTS = {
      "create" => :anonymous, "resend" => :anonymous, "create_tokens" => :anonymous,
      "create_session" => :sign_in, "csrf" => :session, "destroy_session" => :logout
    }.freeze

    def self.cookie_name(env: Rails.env) = env.production? ? PRODUCTION_COOKIE : LOCAL_COOKIE

    # No Domain and no Expires: this host only, for this browser session.
    def self.cookie_attributes(env: Rails.env)
      { path: "/", secure: env.production?, httponly: true, same_site: :strict }
    end

    included do
      prepend_before_action :enforce_phone_realm, if: :phone_realm?
    end

    def current_user = phone_realm? ? phone_principal&.user : super
    def user_signed_in? = phone_realm? ? !phone_principal.nil? : super

    def authenticate_user!(*args)
      return super unless phone_realm?

      enforce_phone_realm unless performed?
    end

    # These reach Warden or the Rails session. Under the phone realm that would
    # act on another person's HTML sign-in, so they are a programming error.
    %i[sign_in sign_out sign_out_all_scopes bypass_sign_in reset_session].each do |name|
      define_method(name) do |*args, **options, &block|
        raise HtmlSessionAccess, "#{name} is not available to a phone sign-in request" if phone_realm?

        super(*args, **options, &block)
      end
    end

    private

    # Decided once, from the headers and the action name only, before any
    # callback can load the session. `skip` makes the session middleware write
    # no session cookie; it is never unset, so nothing can undo it.
    def process_action(*)
      @phone_endpoint = PHONE_ENDPOINTS[action_name] if realm_controller == PHONE_CONTROLLER
      @phone_realm = !@phone_endpoint.nil? ||
                     (!public_api_action? && (phone_realm_requested? || (phone_cookie_presented? && !bearer_access_token)))
      if @phone_realm
        request.session_options[:skip] = true
        request.env["workpulse.credential_source"] = phone_cookie_used? ? "phone_cookie" : "none"
        forbid_caching if @phone_endpoint
      end
      super
    end

    def phone_realm? = @phone_realm == true

    # Whether this request's identity is the phone cookie.
    def phone_cookie_used? = @phone_endpoint.nil? || %i[session logout].include?(@phone_endpoint)

    def phone_cookie_presented? = request.cookies.key?(PhoneCookieRealm.cookie_name)

    def phone_realm_requested? = !request.get_header("HTTP_X_WORKPULSE_AUTH_REALM").nil?

    def realm_controller = controller_path.delete_prefix("api/v1/")

    def public_api_action?
      return false unless PUBLIC_ACTIONS[realm_controller]&.include?(action_name)
      return true unless realm_controller == "auth/google_nonces"

      params[:purpose].to_s == "sign_in"
    rescue ActionDispatch::Http::Parameters::ParseError
      false # an unreadable body is not proof of a public request
    end

    # What identified the caller: "bearer", "phone_cookie", "devise_cookie" or
    # "none". The CSRF rule and /me follow it, never the presence of a session row.
    def credential_source
      return request.env["workpulse.credential_source"] if phone_realm?
      return "bearer" if request.env["workpulse.api_session"]

      user_signed_in? ? "devise_cookie" : "none"
    end

    # A Bearer token is never used in the realm: BaseController#authenticate_api_token
    # checks phone_realm? (a definition here would be shadowed by that one).

    # ── The gate ─────────────────────────────────────────────────────────────
    #
    # In this order: Origin and Fetch Metadata from the headers alone; then the
    # credential; then the CSRF token; only then the session counts as used.

    def enforce_phone_realm
      return if @phone_realm_passed

      case phone_verdict
      when :origin_refused then refuse_phone_request("api.phone_cookie_origin_refused")
      when :not_offered    then render_api_error(:not_found)
      when :ended          then refuse_phone_credential
      else
        return refuse_phone_request("api.phone_cookie_csrf_refused") unless phone_csrf_satisfied?

        @phone_realm_passed = true
        return if phone_principal.nil?

        OrganizationAccess::ApiTokens::CookieAuthenticator.touch(phone_principal.session, request.remote_ip)
        request.env["workpulse.api_session"] = phone_principal.session
      end
    end

    # Resolved once, by whichever comes first: the callback above or a use of
    # current_user in a callback that runs even earlier. Either way nothing is
    # read from the database before the Origin check.
    def phone_verdict
      @phone_verdict ||=
        if phone_endpoint_unavailable? then :not_offered
        elsif phone_origin_refused?    then :origin_refused
        elsif !phone_cookie_used?      then :accepted
        else resolve_phone_credential
        end
    end

    def phone_principal
      phone_verdict
      @phone_principal
    end

    def resolve_phone_credential
      @phone_principal = OrganizationAccess::ApiTokens::CookieAuthenticator.call(credential: phone_credential) if phone_credential
      return :accepted if @phone_principal || @phone_endpoint == :logout
      return :not_offered if @phone_endpoint == :session && !OrganizationAccess::Identity::Flags.phone_sign_in_offered?

      :ended
    end

    # No approved origin configured: nobody can be trusted to use the cookie.
    def phone_endpoint_unavailable?
      @phone_endpoint && @phone_endpoint != :logout && phone_trusted_origin.nil?
    end

    # nil when the name is missing or appears twice (another host or path may
    # have planted one; neither value is used, SR-28).
    def phone_credential
      return @phone_credential if defined?(@phone_credential)

      name = PhoneCookieRealm.cookie_name
      sent = request.get_header("HTTP_COOKIE").to_s.split(";").count { |pair| pair.split("=", 2).first.to_s.strip == name }
      @phone_credential = (request.cookies[name].presence if sent == 1)
    end

    def phone_trusted_origin = OrganizationAccess::Identity::PhoneSignInOrigin.trusted

    # D-3: byte-for-byte comparison, never with anything the request says about
    # its own host. Fetch Metadata can only refuse; CORS plays no part.
    def phone_origin_refused?
      origin = request.get_header("HTTP_ORIGIN")
      site   = request.get_header("HTTP_SEC_FETCH_SITE")
      return true if !origin.nil? && origin != phone_trusted_origin
      return %w[cross-site same-site].include?(site) if phone_read?

      return true if origin.nil? && @phone_endpoint != :anonymous

      (!site.nil? && site != "same-origin") || request.get_header("HTTP_SEC_FETCH_MODE") == "navigate"
    end

    # The method as sent, not as rewritten by a `_method` override.
    def phone_read? = %w[GET HEAD].include?(request.method)

    def phone_csrf_satisfied?
      return true if phone_read? || phone_principal.nil?

      expected = OrganizationAccess::ApiTokens.phone_csrf_token(phone_credential)
      ActiveSupport::SecurityUtils.secure_compare(request.get_header("HTTP_X_CSRF_TOKEN").to_s, expected)
    end

    # BaseController#verify_browser_cookie_write checks Devise cookie writes only
    # (credential_source), so it never applies here; the gate above does.

    # ApplicationController would sign the HTML user out.
    def ensure_active_user
      return super unless phone_realm?

      refuse_phone_credential unless performed? || current_user.active?
    end

    # ── Refusals: always the standard envelope, because the client needs the
    # code, also on controllers with the legacy contract ───────────────────────

    def refuse_phone_credential
      set_locale # this may run before the callback that sets it
      forbid_caching
      clear_phone_cookie
      message = I18n.t("api.errors.api_session_ended")
      render_api_error(:unauthenticated, message: message,
                                         details: [ { code: "auth.api_session_ended", message: message } ])
    end

    # The cookie stays: the request was not shown to come from its owner.
    def refuse_phone_request(event)
      set_locale
      Rails.logger.warn({ event: event, controller: controller_path, action: action_name,
                          user_id: @phone_principal&.user&.id, request_id: request.request_id }.to_json)
      render_api_error(:forbidden, message: I18n.t("api.errors.csrf_refused"))
    end

    def forbid_caching
      response.headers["Cache-Control"] = "no-store"
      response.headers["Pragma"] = "no-cache"
    end

    def store_phone_cookie(credential)
      cookies[PhoneCookieRealm.cookie_name] = { value: credential, **PhoneCookieRealm.cookie_attributes }
    end

    def clear_phone_cookie
      cookies.delete(PhoneCookieRealm.cookie_name, **PhoneCookieRealm.cookie_attributes)
    end

    # Never looks anything up: a request refused before the credential was read
    # is logged without a user, and never as the HTML one.
    def api_log_actor
      return super unless phone_realm?

      { user_id: @phone_principal&.user&.id, business_id: @phone_principal&.user&.business_id,
        api_session_id: @phone_principal&.session&.public_id, auth_realm: ("api_cookie" if phone_cookie_used?) }
    end
  end
end
