module Api
  module V1
    module Me
      # The signed-in user's own Google link (docs/architecture/google_sign_in.md §10.4–10.6):
      # list, link (session + current password + Google ID token with a link
      # nonce, G-2) and unlink (current password, G-5). Acts on current_user only.
      class ExternalIdentitiesController < BaseController
        standard_api_contract!
        include Api::V1::Auth::GoogleResponses

        skip_api_authorization_check :index, :create, :destroy,
                                     reason: "self-service: lists, links or unlinks current_user's own Google sign-in (password re-entry)"

        rate_limit to: 10, within: 15.minutes, only: %i[create destroy], name: "api-external-identity-write",
                   by: -> { current_user.id }, with: -> { render_rate_limited(retry_after: 15.minutes) },
                   store: Api::RateLimitStore

        def index
          identities = ExternalIdentity.live.where(user_id: current_user.id).order(:linked_at)
          render_api_success(identities.map { |identity| identity_json(identity) })
        end

        def create
          result = OrganizationAccess::Identity::Google::Link.new.call(actor_id: current_user.id,
                                                                     id_token: params.require(:id_token),
                                                                     nonce: params.require(:nonce),
                                                                     password: params.require(:password))
          result.ok? ? render_api_success(identity_json(result.record), status: :created) : render_google_failure(result.error)
        end

        def destroy
          result = OrganizationAccess::Identity::Google::Unlink.new.call(actor_id: current_user.id,
                                                                       password: params.require(:password))
          result.ok? ? render_api_success({ provider: result.record.provider, unlinked: true }) : render_google_failure(result.error)
        end

        private

        def identity_json(identity)
          { provider: identity.provider, email: identity.email, linked_at: identity.linked_at.iso8601,
            last_sign_in_at: identity.last_sign_in_at&.iso8601 }
        end
      end
    end
  end
end
