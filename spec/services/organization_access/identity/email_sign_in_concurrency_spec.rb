require "rails_helper"

# Email one-time-code sign-in under real concurrency (two or more database
# connections; docs/architecture/authentication_modernization.md §4, §9).
RSpec.describe "Email sign-in concurrency (two connections)" do
  include_context "otp two connections"
  include ActiveJob::TestHelper

  let(:email) { "staff.person@example.com" }

  def eligible_user
    create(:user, business: create(:business), email: email).tap { |u| u.update_column(:email_status, "legacy") }
  end

  def issued_handle
    handle = nil
    perform_enqueued_jobs { handle = OrganizationAccess::Identity::EmailSignIn.new.start(email: email, locale: "en").record }
    handle
  end

  it "signs in with one code exactly once, whatever the interleaving" do
    user = eligible_user
    handle = issued_handle
    code = otp_code_sent_to(email)
    attempt = -> { OrganizationAccess::Identity::EmailSignIn.new.verify(public_id: handle.public_id, otp_code: code) }

    results = race(attempt, attempt, attempt)
    expect(results.count(&:ok?)).to eq(1)
    expect(results.find(&:ok?).record).to eq(user)
    expect(results.reject(&:ok?).map(&:error)).to all(eq(:invalid))
    expect(Verification::Challenge.find_by(public_id: handle.public_id).status).to eq("consumed")
  end

  it "leaves exactly one live challenge when the same address asks for codes at once" do
    eligible_user
    start = -> { OrganizationAccess::Identity::EmailSignIn.new.start(email: "  #{email.upcase}", locale: "en") }

    results = race(start, start, start)
    expect(results).to all(be_ok)
    expect(Verification::Challenge.where(purpose: "sign_in", status: "pending").count).to eq(1)
  end
end
