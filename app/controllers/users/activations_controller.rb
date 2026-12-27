# RETIRED 2026-12-27 (owner decision): the one-time-code account activation
# pages (a code to any stored contact, then a new password). Accounts are now
# activated through an administrator's invitation link
# (docs/architecture/account_invitations.md). Every action, old bookmarks
# included, lands on the sign-in page with that explanation; no parameter is
# read and nothing is looked up.
class Users::ActivationsController < ApplicationController
  ACTIONS = %i[new create verify confirm resend password complete].freeze

  before_action -> { redirect_to new_user_session_path, notice: t("account_invitations.retired_activation") }

  ACTIONS.each { |action| define_method(action) { } }
end
