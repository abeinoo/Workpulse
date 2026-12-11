require "rails_helper"

# D16 under real concurrency: a deactivation and a contact verification in flight
# both lock the user row; whatever the order, a deactivated account never ends
# with a freshly verified contact from a challenge issued before deactivation.
RSpec.describe "OTP deactivation race (two connections)" do
  include_context "otp two connections"
  include ActiveJob::TestHelper

  it "never verifies a contact for an account deactivated concurrently" do
    business = create(:business, phone_country: "EG")
    business.assign_otp_flow_override(:contact_verification, true)
    business.save!
    owner = create(:user, business: business)
    business.update!(owner: owner)
    user = create(:user, business: business, phone_number: "01012345678", email: nil)

    handle = nil
    perform_enqueued_jobs do
      handle = OrganizationAccess::Identity::ContactVerification
               .start(user: user, kind: :phone_number, channel: "sms").record
    end
    code = otp_code_sent_to("+201012345678")

    confirm    = -> { OrganizationAccess::Identity::ContactVerification.confirm(user: user, public_id: handle.public_id, otp_code: code).ok? }
    deactivate = -> { OrganizationAccess::Accounts.toggle_active!(actor: owner, user: User.find(user.id)) == false }

    confirmed, deactivated = race(confirm, deactivate)
    expect(deactivated).to be(true)
    user.reload
    expect(user.active).to be(false)
    if confirmed
      # confirm committed first; the deactivation then cancelled nothing open.
      expect(user.phone_number_status).to eq("verified")
    else
      expect(user.phone_number_status).to eq("unverified")
      expect(Verification::Challenge.find_by(public_id: handle.public_id).status).to eq("cancelled")
    end
  end
end
