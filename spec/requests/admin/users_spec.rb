require "rails_helper"

RSpec.describe "Admin::Users", type: :request do
  let(:business)    { create(:business) }
  let(:super_admin) { create(:user, :super_admin, business: business) }
  let(:employee)    { create(:user, business: business) }

  describe "GET /admin/users" do
    context "signed in as super_admin" do
      before { sign_in super_admin }

      it "returns 200" do
        get admin_users_path
        expect(response).to have_http_status(:ok)
      end

      it "includes the signed-in super_admin in the list (owner visibility fix)" do
        get admin_users_path
        expect(response.body).to include(super_admin.first_name)
      end

      context "registration status column" do
        it "renders a green (success) Registered badge when the account has a password" do
          create(:user, business: business, first_name: "Onboarded")
          get admin_users_path(status: "active")
          expect(response.body).to include("badge badge-success")
          expect(response.body).to include(I18n.t("admin.users.registered"))
        end

        it "renders a yellow (warning) Pending Registration badge when no password is set" do
          create(:user, business: business, first_name: "Invited",
                        password: nil, password_confirmation: nil)
          get admin_users_path(status: "active")
          expect(response.body).to include("badge badge-warning")
          expect(response.body).to include(I18n.t("admin.users.pending_registration"))
        end
      end

      context "quick call column" do
        it "renders a tel: link when the employee has a phone number" do
          create(:user, business: business, phone_number: "0555123456", first_name: "Callable")
          get admin_users_path(status: "active")
          expect(response.body).to include('href="tel:0555123456"')
        end

        it "renders a disabled control with a tooltip when no phone number is present" do
          create(:user, business: business, phone_number: nil, email: "nophone@example.com", first_name: "Unreachable")
          get admin_users_path(status: "active")
          expect(response.body).to include('aria-disabled="true"')
          expect(response.body).to include(I18n.t("admin.users.no_phone"))
        end
      end
    end

    context "signed in as employee" do
      before { sign_in employee }

      it "redirects with an alert" do
        get admin_users_path
        expect(response).to redirect_to(root_path)
      end
    end

    context "not signed in" do
      it "redirects to sign in" do
        get admin_users_path
        expect(response).to redirect_to(new_user_session_path)
      end
    end
  end

  describe "GET /admin/users/:id" do
    let!(:target_user) { create(:user, business: business) }

    context "signed in as super_admin" do
      before { sign_in super_admin }

      it "returns 200" do
        get admin_user_path(target_user)
        expect(response).to have_http_status(:ok)
      end

      it "shows the initials avatar when no profile_photo is attached" do
        get admin_user_path(target_user)
        expect(response.body).to include("avatar-placeholder")
        expect(response.body).not_to include("avatar-img")
      end

      it "shows the profile photo img tag when profile_photo is attached" do
        target_user.profile_photo.attach(
          io:           File.open(Rails.root.join("spec/fixtures/files/test_image.png")),
          filename:     "photo.png",
          content_type: "image/png"
        )
        get admin_user_path(target_user)
        expect(response.body).to include("avatar-img")
        # Unified wrapper ensures photo and initials share identical dimensions/styling
        expect(response.body).to include('class="avatar avatar--lg"')
      end

      it "does not show the documents section when no IDs are attached" do
        get admin_user_path(target_user)
        expect(response.body).not_to include("attachment-grid")
      end

      it "shows the documents section when national_id_front is attached" do
        target_user.national_id_front.attach(
          io:           File.open(Rails.root.join("spec/fixtures/files/test_image.png")),
          filename:     "id_front.png",
          content_type: "image/png"
        )
        get admin_user_path(target_user)
        expect(response.body).to include("attachment-grid")
        expect(response.body).to include("attachment-viewer--image")
      end

      it "renders a PDF viewer card when national_id_front is a PDF" do
        target_user.national_id_front.attach(
          io:           File.open(Rails.root.join("spec/fixtures/files/test_document.pdf")),
          filename:     "id_front.pdf",
          content_type: "application/pdf"
        )
        get admin_user_path(target_user)
        expect(response.body).to include("attachment-viewer--pdf")
        expect(response.body).to include("id_front.pdf")
      end
    end

    context "signed in as a different employee (not authorized)" do
      before { sign_in employee }

      it "redirects away" do
        get admin_user_path(target_user)
        expect(response).to redirect_to(root_path)
      end
    end

    context "not signed in" do
      it "redirects to sign in" do
        get admin_user_path(target_user)
        expect(response).to redirect_to(new_user_session_path)
      end
    end
  end

  describe "POST /admin/users" do
    before { sign_in super_admin }

    let(:valid_params) do
      {
        user: {
          first_name:   "Fatima",
          last_name:    "Al-Rashid",
          email:        "fatima@example.com",
          business_id:  business.id
        }
      }
    end

    it "creates a new user and redirects" do
      expect { post admin_users_path, params: valid_params }
        .to change(User, :count).by(1)
      expect(response).to redirect_to(admin_users_path)
    end

    it "renders new with errors on invalid params" do
      post admin_users_path, params: { user: { first_name: "" } }
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  # Characterization (R3.2 G0): how admin employee creation behaves today,
  # before any attendance-requirement work. These pin current behaviour only.
  describe "POST /admin/users — current creation behaviour (characterization)" do
    let(:base_params) do
      { first_name: "Fatima", last_name: "Al-Rashid", email: "fatima.c@example.com" }
    end

    def created_user = User.find_by!(email: "fatima.c@example.com")

    context "signed in as the owner" do
      before { sign_in super_admin }

      it "creates the employee without a hire date (hire_date is optional)" do
        expect { post admin_users_path, params: { user: base_params } }.to change(User, :count).by(1)
        expect(response).to redirect_to(admin_users_path)
        expect(created_user.hire_date).to be_nil
      end

      it "stores the hire date and the shift flag exactly as submitted" do
        post admin_users_path,
             params: { user: base_params.merge(hire_date: "2026-03-15", requires_shift_assignment: "0") }
        expect(created_user).to have_attributes(hire_date: Date.new(2026, 3, 15), requires_shift_assignment: false)
      end

      it "defaults requires_shift_assignment to true when the form does not send it" do
        post admin_users_path, params: { user: base_params }
        expect(created_user.requires_shift_assignment).to be true
      end

      it "creates no shift assignment, salary profile or audit log entry" do
        expect { post admin_users_path, params: { user: base_params } }
          .to change(ShiftAssignment, :count).by(0)
          .and change(SalaryProfile, :count).by(0)
          .and change(AuditLog, :count).by(0)
      end

      it "drops an unpermitted requires_attendance parameter and still creates the employee" do
        expect { post admin_users_path, params: { user: base_params.merge(requires_attendance: "1") } }
          .to change(User, :count).by(1)
        expect(created_user).not_to respond_to(:requires_attendance)
      end

      it "creates nothing when the employee is invalid" do
        expect { post admin_users_path, params: { user: base_params.merge(first_name: "") } }
          .not_to change(User, :count)
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    context "signed in as a non-owner with manage_employees" do
      let(:hr_role) do
        create(:permission_role, business: business, permissions: %w[view_employees manage_employees],
                                 permission_scopes: { "view_employees" => "all_branches", "manage_employees" => "all_branches" })
      end
      let(:hr_user) { create(:user, business: business, permission_role: hr_role) }

      before { sign_in hr_user }

      it "creates the employee and may set the hire date" do
        expect { post admin_users_path, params: { user: base_params.merge(hire_date: "2026-04-01") } }
          .to change(User, :count).by(1)
        expect(created_user).to have_attributes(business_id: business.id, hire_date: Date.new(2026, 4, 1))
      end
    end

    context "signed in as an employee without manage_employees" do
      before { sign_in employee }

      it "is redirected and creates nothing" do
        expect { post admin_users_path, params: { user: base_params } }.not_to change(User, :count)
        expect(response).to redirect_to(root_path)
      end
    end
  end

  describe "PATCH /admin/users/:id" do
    before { sign_in super_admin }

    let!(:target_user) { create(:user, business: business, first_name: "Ali") }

    it "updates the user and redirects" do
      patch admin_user_path(target_user), params: { user: { first_name: "Ahmed" } }
      expect(target_user.reload.first_name).to eq("Ahmed")
      expect(response).to redirect_to(admin_users_path)
    end

    it "saves the date of birth" do
      patch admin_user_path(target_user), params: { user: { date_of_birth: "1990-09-29" } }
      expect(target_user.reload.date_of_birth).to eq(Date.new(1990, 9, 29))
    end

    it "saves whether the employee works shifts" do
      patch admin_user_path(target_user), params: { user: { requires_shift_assignment: "0" } }
      expect(target_user.reload.requires_shift_assignment).to be false
    end

    # Characterization (R3.2 G0): the hire date of an existing employee is
    # edited in place through the edit form today — no reason, no audit entry.
    it "overwrites the hire date in place without a reason or an audit log entry" do
      target_user.update!(hire_date: Date.new(2025, 1, 1))
      expect { patch admin_user_path(target_user), params: { user: { hire_date: "2025-02-01" } } }
        .not_to change(AuditLog, :count)
      expect(response).to redirect_to(admin_users_path)
      expect(target_user.reload.hire_date).to eq(Date.new(2025, 2, 1))
    end
  end

  describe "DELETE /admin/users/:id" do
    before { sign_in super_admin }

    let!(:target_user) { create(:user, business: business) }

    it "destroys the user and redirects" do
      expect { delete admin_user_path(target_user) }
        .to change(User, :count).by(-1)
      expect(response).to redirect_to(admin_users_path)
    end

    it "prevents self-deletion and redirects with an alert (self-deletion guard fix)" do
      expect { delete admin_user_path(super_admin) }
        .not_to change(User, :count)
      expect(response).to redirect_to(admin_users_path)
      follow_redirect!
      expect(response.body).to include(I18n.t("flash.cannot_delete_self"))
    end
  end

  # ── Attachment upload ──────────────────────────────────────────────────────

  describe "PATCH /admin/users/:id — profile_photo upload" do
    let!(:target_user) { create(:user, business: business) }
    let(:png_file) do
      Rack::Test::UploadedFile.new(
        Rails.root.join("spec/fixtures/files/test_image.png"),
        "image/png"
      )
    end

    context "signed in as owner" do
      before { sign_in super_admin }

      it "attaches the profile_photo and redirects" do
        patch admin_user_path(target_user),
          params: { user: { profile_photo: png_file, remove_profile_photo: "0" } }

        expect(response).to redirect_to(admin_users_path)
        expect(target_user.reload.profile_photo).to be_attached
      end

      it "rejects a GIF and returns unprocessable_entity" do
        gif = Rack::Test::UploadedFile.new(
          StringIO.new("GIF89a"), "image/gif", original_filename: "bad.gif"
        )
        patch admin_user_path(target_user),
          params: { user: { profile_photo: gif, remove_profile_photo: "0" } }

        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    context "signed in as a different employee (not authorized)" do
      let(:other_employee) { create(:user, business: business) }

      before { sign_in other_employee }

      it "is redirected away (not authorized)" do
        patch admin_user_path(target_user),
          params: { user: { profile_photo: png_file, remove_profile_photo: "0" } }

        expect(response).to redirect_to(root_path)
      end
    end

    context "not signed in" do
      it "redirects to sign in" do
        patch admin_user_path(target_user),
          params: { user: { profile_photo: png_file, remove_profile_photo: "0" } }

        expect(response).to redirect_to(new_user_session_path)
      end
    end
  end

  describe "PATCH /admin/users/:id — national_id_front upload" do
    let!(:target_user) { create(:user, business: business) }
    let(:pdf_file) do
      Rack::Test::UploadedFile.new(
        Rails.root.join("spec/fixtures/files/test_document.pdf"),
        "application/pdf"
      )
    end

    before { sign_in super_admin }

    it "attaches a PDF as national_id_front" do
      patch admin_user_path(target_user),
        params: { user: { national_id_front: pdf_file, remove_national_id_front: "0" } }

      expect(response).to redirect_to(admin_users_path)
      expect(target_user.reload.national_id_front).to be_attached
    end

    it "attaches a PNG as national_id_front" do
      png = Rack::Test::UploadedFile.new(
        Rails.root.join("spec/fixtures/files/test_image.png"),
        "image/png"
      )
      patch admin_user_path(target_user),
        params: { user: { national_id_front: png, remove_national_id_front: "0" } }

      expect(response).to redirect_to(admin_users_path)
      expect(target_user.reload.national_id_front).to be_attached
    end
  end

  describe "PATCH /admin/users/:id — remove profile_photo" do
    let!(:target_user) { create(:user, business: business) }

    before do
      sign_in super_admin
      target_user.profile_photo.attach(
        io:           File.open(Rails.root.join("spec/fixtures/files/test_image.png")),
        filename:     "photo.png",
        content_type: "image/png"
      )
    end

    it "purges the profile_photo when remove flag is set" do
      expect(target_user.profile_photo).to be_attached

      patch admin_user_path(target_user),
        params: { user: { remove_profile_photo: "1" } }

      expect(response).to redirect_to(admin_users_path)
      expect(target_user.reload.profile_photo).not_to be_attached
    end

    it "does not purge when remove flag is 0" do
      patch admin_user_path(target_user),
        params: { user: { remove_profile_photo: "0" } }

      expect(target_user.reload.profile_photo).to be_attached
    end
  end

  # ── PATCH /admin/users/:id/toggle_active ──────────────────────────────────
  describe "PATCH /admin/users/:id/toggle_active" do
    let!(:target_user) { create(:user, business: business, active: true) }

    context "signed in as super_admin" do
      before { sign_in super_admin }

      it "deactivates an active user and redirects with notice" do
        patch toggle_active_admin_user_path(target_user)
        expect(target_user.reload.active).to be false
        expect(response).to redirect_to(admin_users_path)
        follow_redirect!
        expect(response.body).to include(html_escaped(target_user.full_name))
      end

      it "reactivates an inactive user" do
        target_user.update!(active: false)
        patch toggle_active_admin_user_path(target_user)
        expect(target_user.reload.active).to be true
      end

      it "prevents deactivating the business owner with a specific message" do
        patch toggle_active_admin_user_path(super_admin)
        expect(super_admin.reload.active).to be true
        expect(response).to redirect_to(admin_users_path)
        follow_redirect!
        expect(response.body).to include(I18n.t("flash.cannot_deactivate_owner"))
      end
    end

    context "signed in as a regular employee" do
      before { sign_in employee }

      it "is redirected (not authorized)" do
        patch toggle_active_admin_user_path(target_user)
        expect(response).to redirect_to(root_path)
        expect(target_user.reload.active).to be true
      end
    end

    context "not signed in" do
      it "redirects to sign in" do
        patch toggle_active_admin_user_path(target_user)
        expect(response).to redirect_to(new_user_session_path)
      end
    end
  end

  # ── Inactive user session invalidation ───────────────────────────────────
  describe "existing session blocked when user is deactivated" do
    it "signs out and redirects to login when a signed-in user is deactivated" do
      sign_in employee
      employee.update_column(:active, false)

      get admin_users_path
      expect(response).to redirect_to(new_user_session_path)
    end
  end
end
