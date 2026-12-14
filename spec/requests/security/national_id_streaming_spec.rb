require "rails_helper"

# National ID images are streamed through an authorized action
# (Admin::UsersController#national_id, UserPolicy#show?) and never linked as
# Active Storage URLs, which need no session and do not expire.
RSpec.describe "National ID images", type: :request do
  let(:business) { create(:business) }
  let(:branch)   { create(:branch, business: business) }
  let(:shift)    { create(:shift, :fixed_time, business: business) }
  let(:owner)    { create(:user, :owner, business: business) }
  let(:image)    { Rails.root.join("spec/fixtures/files/test_image.png") }

  let(:employee) do
    create(:user, business: business).tap do |user|
      create(:shift_assignment, user: user, branch: branch, shift: shift)
      user.national_id_front.attach(io: File.open(image), filename: "front.png", content_type: "image/png")
      user.national_id_back.attach(io: File.open(Rails.root.join("spec/fixtures/files/test_document.pdf")),
                                   filename: "back.pdf", content_type: "application/pdf")
    end
  end

  def national_id(user, side, size = nil)
    get national_id_admin_user_path(user, side: side, size: size)
  end

  describe "an authorized viewer" do
    before { sign_in owner }

    it "streams the full image, never cached" do
      national_id(employee, "front", "full")

      expect(response).to have_http_status(:ok)
      expect(response.body.b).to eq(File.binread(image))
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["Cache-Control"]).to include("private")
      expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
    end

    it "streams a resized variant for thumbnails" do
      national_id(employee, "front", "thumb")

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("image/webp")
    end

    it "streams a PDF back side" do
      national_id(employee, "back", "full")

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/pdf")
    end

    it "answers 404 when the side is not attached" do
      employee.national_id_front.purge
      national_id(employee, "front", "full")

      expect(response).to have_http_status(:not_found)
    end

    it "renders the employee page with streaming links and no Active Storage URL for the national ID" do
      get admin_user_path(employee)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(national_id_admin_user_path(employee, side: "front", size: "preview"))
      expect(response.body).to include(national_id_admin_user_path(employee, side: "back", size: "full"))
      [ employee.national_id_front, employee.national_id_back ].each do |attachment|
        expect(response.body).not_to include(attachment.blob.signed_id)
      end
    end
  end

  it "is refused to a user who may not see the employee" do
    sign_in create(:user, business: business)
    national_id(employee, "front", "full")

    expect(response).not_to have_http_status(:ok)
    expect(response.body.b).not_to include(File.binread(image))
  end

  it "is a 404 for another business's employee" do
    sign_in create(:user, :owner, business: create(:business))
    national_id(employee, "front", "full")

    expect(response).to have_http_status(:not_found)
  end

  it "requires a signed-in session" do
    national_id(employee, "front", "full")

    expect(response).to redirect_to(new_user_session_path)
  end
end
