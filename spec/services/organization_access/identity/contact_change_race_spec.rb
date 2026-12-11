require "rails_helper"

# Two users changing to the SAME new phone number and confirming at the same
# time. One pending challenge exists per (purpose, destination), so the later
# start supersedes the earlier one; with the confirm-time re-check and the
# unique index as backstops, exactly one change can ever succeed.
RSpec.describe "OTP contact change uniqueness race (two connections)" do
  include_context "otp two connections"
  include ActiveJob::TestHelper

  it "lets exactly one of two concurrent changes to the same value succeed" do
    business = create(:business, phone_country: "EG")
    business.assign_otp_flow_override(:contact_change, true)
    business.save!
    alice = create(:user, business: business, phone_number: "01011111111", email: nil, password: "secret-pass-1", password_confirmation: "secret-pass-1")
    bob   = create(:user, business: business, phone_number: "01022222222", email: nil, password: "secret-pass-1", password_confirmation: "secret-pass-1")
    service = OrganizationAccess::Identity::ContactChange.new

    handles = [ alice, bob ].map do |user|
      handle = perform_enqueued_jobs do
        service.start(user: user, kind: :phone_number, new_value: "01099999999", current_password: "secret-pass-1", channel: "sms").record
      end
      [ user, handle, otp_code_sent_to("+201099999999") ]
    end

    results = race(*handles.map { |user, handle, code| -> { service.confirm(user: user, public_id: handle.public_id, otp_code: code).ok? } })
    expect(results.count(true)).to eq(1)
    expect(User.where(phone_number: "+201099999999").count).to eq(1)
  end
end
