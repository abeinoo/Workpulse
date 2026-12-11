module Api
  module V1
    module Auth
      # The caller's own API sessions ("my devices", PR #223 §9): list, revoke
      # one, revoke all. Acts only on current_user's rows; another user's
      # session id is a 404.
      class SessionsController < BaseController
        standard_api_contract!

        # Inactive until explicitly enabled (audit M5): the endpoints do not exist.
        before_action -> { render_api_error(:not_found) unless OrganizationAccess::ApiTokens.enabled? }

        skip_api_authorization_check :index, :destroy, :destroy_all,
                                     reason: "self-service: lists or revokes current_user's own API sessions only"

        def index
          sessions = ApiSession.live.where(user_id: current_user.id).order(created_at: :desc)
          render_api_success(sessions.map { |s| session_json(s) })
        end

        def destroy
          session = ApiSession.where(user_id: current_user.id).find_by!(public_id: params[:id])
          OrganizationAccess::ApiTokens::Revoker.revoke!(session: session, reason: :logout, actor: current_user)
          render_api_success({ revoked: true })
        end

        def destroy_all
          count = OrganizationAccess::ApiTokens::Revoker.revoke_all!(user_id: current_user.id, reason: :logout_all,
                                                                    actor: current_user)
          render_api_success({ revoked: count })
        end

        private

        def session_json(session)
          { id: session.public_id, device_name: session.device_name, device_platform: session.device_platform,
            app_version: session.app_version, created_at: session.created_at.iso8601,
            last_used_at: session.last_used_at&.iso8601, current: session.id == current_api_session&.id }
        end
      end
    end
  end
end
