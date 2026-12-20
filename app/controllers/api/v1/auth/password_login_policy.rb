module Api
  module V1
    module Auth
      # Ordinary password login through the API is DEPRECATED (owner decision
      # 2026-12-19; docs/architecture/authentication_modernization.md §3).
      # Applies to POST /api/v1/auth/login and POST /api/v1/auth/tokens only —
      # never to password confirmation of sensitive actions, activation,
      # administrative reset or the HTML sign-in pages.
      #
      #   password_login on  (default) — works unchanged, and every answer
      #                                  carries Deprecation (RFC 9745) and,
      #                                  when configured, Sunset (RFC 8594);
      #   password_login off           — 403 forbidden, detail code
      #                                  auth.password_login_disabled, before
      #                                  any credential is read.
      #
      # Include it AFTER the controller's rate limits (so a refused attempt is
      # still counted) and call `enforce_password_login_policy` as a
      # before_action on the login action.
      module PasswordLoginPolicy
        private

        def enforce_password_login_policy
          unless OrganizationAccess::Identity::SignInMethods.password_login_enabled?
            Rails.logger.info({ event: "api.password_login_refused", controller: controller_path,
                                request_id: request.request_id }.to_json)
            return render_api_error(:forbidden, message: I18n.t("sign_in_methods.errors.password_login_disabled"),
                                                details: [ { code: "auth.password_login_disabled" } ])
          end

          response.headers["Deprecation"] = "@#{OrganizationAccess::Identity::SignInMethods::PASSWORD_LOGIN_DEPRECATED_AT.to_i}"
          sunset = OrganizationAccess::Identity::SignInMethods.password_login_sunset
          response.headers["Sunset"] = sunset.httpdate if sunset
        end
      end
    end
  end
end
