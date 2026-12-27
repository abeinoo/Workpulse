# /users/sign_up — RETIRED as an account claim (owner decision 2026-12-27).
#
# It used to activate a pre-created, passwordless account by its registered
# mobile number alone (and a chosen password): anyone who knew a pending
# employee's number could claim that account. An existing account is now
# activated only through an administrator's invitation, after its holder
# proves a stored contact (docs/architecture/account_invitations.md).
#
# Both routes answer the same explanation page. POST /users (old forms,
# scripts) reads no parameter, looks nothing up and changes nothing. Joining a
# business stays where it is: /join (registration link / QR) and the 3asb
# business directory.
class Users::RegistrationsController < ApplicationController
  layout "application"

  before_action -> { redirect_to root_path if user_signed_in? }
  after_action  -> { response.headers["Cache-Control"] = "no-store" }

  def new; end

  def create
    render :new, status: :gone
  end
end
