module Api
  module V1
    module Auth
      # The body of every API token sign-in (password, Google, email code) and
      # of a refresh — one shape, issued only by OrganizationAccess::ApiTokens
      # (PR #223 §6). Pinned equal across sign-in methods by the request specs.
      module TokenResponse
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

        def issue_api_tokens(user)
          pair = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: device_params, ip: request.remote_ip)
          render_api_success(token_body(pair).merge(user: user_payload(user)), status: :created)
        end
      end
    end
  end
end
