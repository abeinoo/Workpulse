require "rails_helper"

# BUG-051 — Devise's self-service account routes (`GET /users/edit`,
# `PATCH` / `PUT /users`, `DELETE /users`, `GET /users/cancel`) bypassed
# Organization & Access: a signed-in user could change their own login email
# and password, or delete their own account, with no admin rule and no audit
# entry. Account fields are written only through OrganizationAccess::Accounts
# (D1); deletion only through OrganizationAccess::DeleteUser. Only sign-up
# (`GET /users/sign_up`, `POST /users`) remains on the registrations controller.
RSpec.describe "Devise self-service account routes (BUG-051)", type: :request do
  let(:business) { create(:business) }
  let(:password) { "password123" }
  let(:user) do
    api_user_with(business, :view_attendance).tap do |u|
      u.update!(email: "employee@example.com", password: password, password_confirmation: password)
    end
  end

  before { sign_in user }

  def expect_not_found
    expect(response).to have_http_status(:not_found)
  end

  it "does not serve the account edit page" do
    get "/users/edit"
    expect_not_found
  end

  it "does not change the signed-in user's email or password through PATCH /users" do
    original_digest = user.reload.encrypted_password

    patch "/users", params: { user: { email: "attacker@example.com", password: "newpass123",
                                      password_confirmation: "newpass123", current_password: password } }

    expect_not_found
    expect(user.reload).to have_attributes(email: "employee@example.com", encrypted_password: original_digest)
  end

  it "does not change the signed-in user's email through PUT /users" do
    put "/users", params: { user: { email: "attacker@example.com", current_password: password } }

    expect_not_found
    expect(user.reload.email).to eq("employee@example.com")
  end

  it "does not let a signed-in user delete their own account through DELETE /users" do
    expect { delete "/users" }.not_to change(User, :count)
    expect_not_found
    expect(user.reload).to be_persisted
  end

  it "does not route the sign-up cancel action" do
    get "/users/cancel"
    expect_not_found
  end

  it "keeps sign-up and sign-in routable" do
    expect(new_user_registration_path).to eq("/users/sign_up")
    expect(user_registration_path).to eq("/users")
    expect(Rails.application.routes.recognize_path("/users", method: :post))
      .to include(controller: "users/registrations", action: "create")
    expect(Rails.application.routes.recognize_path("/users/sign_up", method: :get))
      .to include(controller: "users/registrations", action: "new")
    expect(Rails.application.routes.recognize_path("/users/sign_in", method: :post))
      .to include(controller: "users/sessions", action: "create")
  end
end
