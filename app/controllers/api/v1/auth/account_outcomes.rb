module Api
  module V1
    module Auth
      # Standard-envelope rendering of the account outcomes that follow a
      # PROVEN email address (email one-time code, or a verified Google ID
      # token) when no session is issued
      # (docs/architecture/authentication_modernization.md §7). All are
      # 422 business_rule_violation with one detail whose `code` is
      # `auth.<outcome>` and whose `next_steps` names what the client can do
      # next. No session, no token and no account details are returned.
      module AccountOutcomes
        extend ActiveSupport::Concern

        ACCOUNT_OUTCOMES = %i[no_account account_inactive account_pending_activation account_unavailable].freeze

        # Joining an existing workspace is its own flow (a business registration
        # link or QR code → OTP → administrator review). Creating a workspace
        # has no self-service flow yet (Platform Admin provisioning is undecided),
        # so it is announced as unavailable rather than invented.
        NEXT_STEPS = {
          no_account: [
            { action: "join_workspace", available: true, requires: "registration_link" },
            { action: "create_workspace", available: false }
          ],
          account_pending_activation: [ { action: "activate_account" } ], # available: per business (below)
          account_inactive: [ { action: "contact_administrator", available: true } ],
          account_unavailable: [ { action: "contact_administrator", available: true } ]
        }.freeze

        private

        def account_outcome?(error) = ACCOUNT_OUTCOMES.include?(error)

        # account: the account the outcome concerns (nil for no_account). It is
        # used only to tell whether one-time-code activation is available for
        # its business right now (ActivationFlow.eligible?: the business's
        # account_activation flow switched on and a live channel); nothing of it
        # is rendered.
        def render_account_outcome(error, account: nil)
          render_api_error(:business_rule_violation,
                           message: I18n.t("sign_in_methods.errors.#{error}"),
                           details: [ { code: "auth.#{error}", next_steps: next_steps_for(error, account) } ])
        end

        def next_steps_for(error, account)
          NEXT_STEPS.fetch(error).map do |step|
            next step unless step[:action] == "activate_account"

            step.merge(available: OrganizationAccess::Identity::ActivationFlow.eligible?(account))
          end
        end
      end
    end
  end
end
