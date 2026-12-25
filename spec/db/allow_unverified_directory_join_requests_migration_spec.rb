require "rails_helper"
require Rails.root.join("db/migrate/20261226100000_allow_unverified_directory_join_requests")

# Inside the example's transaction: verification becomes optional for directory
# requests only; reversible while no unverified request exists.
RSpec.describe "AllowUnverifiedDirectoryJoinRequests migration (up / down / refusal)" do
  let(:conn)      { ActiveRecord::Base.connection }
  let(:migration) { AllowUnverifiedDirectoryJoinRequests.new.tap { |m| m.verbose = false } }
  let(:business)  { create(:business) }

  def nullable?(column) = RegistrationRequest.connection.columns(:registration_requests).find { |c| c.name == column }.null
  def constraint?(name) = conn.select_value("SELECT 1 FROM pg_constraint WHERE conname = '#{name}'").present?

  def insert!(source:, verified:)
    now = Time.current
    link_id = source == "link" ? registration_link_for(business).id : nil
    conn.transaction(requires_new: true) do
      RegistrationRequest.insert_all!([ { business_id: business.id, source: source, registration_link_id: link_id,
                                          status: "pending_review", first_name: "A", last_name: "B",
                                          phone_number: "+2010#{rand(10**8)}", contact_digest: SecureRandom.hex,
                                          verified_channel: verified ? "sms" : nil, contact_verified_at: verified ? now : nil,
                                          expires_at: now + 1.day, created_at: now, updated_at: now } ])
    end
    true
  rescue ActiveRecord::StatementInvalid => e
    raise unless e.cause.is_a?(PG::CheckViolation)

    false
  end

  it "is what db/schema.rb holds: only a directory request may be unverified" do
    expect(nullable?("verified_channel")).to be(true)
    expect(constraint?(AllowUnverifiedDirectoryJoinRequests::LINK_VERIFIED)).to be(true)
    expect(insert!(source: "directory", verified: false)).to be(true)
    expect(insert!(source: "directory", verified: true)).to be(true)
    expect(insert!(source: "link", verified: false)).to be(false)
    expect(insert!(source: "link", verified: true)).to be(true)
  end

  it "goes down and up again, and refuses down while an unverified request exists" do
    migration.migrate(:down)
    expect(nullable?("verified_channel")).to be(false)
    expect(RegistrationRequestProfile.connection.column_exists?(:registration_request_profiles, :email)).to be(false)
    migration.migrate(:up)
    expect(nullable?("contact_verified_at")).to be(true)
    expect(constraint?(AllowUnverifiedDirectoryJoinRequests::COMPLETE)).to be(true)

    insert!(source: "directory", verified: false)
    expect { migration.migrate(:down) }.to raise_error(ActiveRecord::IrreversibleMigration, /1 unverified/)
    expect(nullable?("verified_channel")).to be(true)
  end
end
