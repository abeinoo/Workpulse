require "rails_helper"
require Rails.root.join("db/migrate/20261222100000_allow_unbound_phone_sign_in_challenges")

# M-P2 (docs/architecture/phone_otp_migration_proposal.md §14) inside the
# example's transaction: one CHECK replaced, strictly looser, reversible while
# no unbound challenge exists.
RSpec.describe "AllowUnboundPhoneSignInChallenges migration (up / down / refusal)" do
  let(:conn)      { ActiveRecord::Base.connection }
  let(:migration) { AllowUnboundPhoneSignInChallenges.new.tap { |m| m.verbose = false } }

  def check = conn.select_value("SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = '#{AllowUnboundPhoneSignInChallenges::NAME}'")
  def validated? = conn.select_value("SELECT convalidated FROM pg_constraint WHERE conname = '#{AllowUnboundPhoneSignInChallenges::NAME}'")

  def challenge!(**attributes)
    now = Time.current
    Verification::Challenge.insert_all!([ { public_id: SecureRandom.uuid, purpose: "sign_in", channel: "whatsapp",
                                            destination_digest: SecureRandom.hex, supersede_key_digest: SecureRandom.hex,
                                            destination_hint: "••••••78", locale: "en", last_sent_at: now, status: "pending",
                                            decoy: false, created_at: now, updated_at: now, **attributes } ])
  end

  def refused?(**attributes)
    conn.transaction(requires_new: true) { challenge!(**attributes) }
    false
  rescue ActiveRecord::StatementInvalid => e
    raise unless e.cause.is_a?(PG::CheckViolation)

    true
  end

  it "is what db/schema.rb holds, and refuses every partial binding" do
    expect(check).to include("subject_id IS NULL")
    expect(validated?).to be(true)
    user = create(:user)
    expect(refused?).to be(false) # unbound real phone sign-in
    expect(refused?(subject_type: "User", subject_id: user.id, business_id: user.business_id,
                    feature_generation: 1, business_generation: 1, user_generation: 1)).to be(false)
    expect(refused?(feature_generation: 1)).to be(true)
    expect(refused?(subject_type: "User", subject_id: user.id)).to be(true)
    expect(refused?(business_id: user.business_id)).to be(true)
    expect(refused?(decoy: true, feature_generation: 1, business_generation: 1, user_generation: 1)).to be(true)
    expect(refused?(channel: "email", feature_generation: 1, business_generation: 1, user_generation: 1)).to be(true)
  end

  it "goes down to M-P1's CHECK and up again, and refuses down while an unbound challenge exists" do
    migration.migrate(:down)
    expect(check).not_to include("subject_id IS NULL")
    expect(refused?).to be(true) # M-P1: three generations for every real phone sign-in challenge
    migration.migrate(:up)
    migration.migrate(:up)
    expect(check).to include("subject_id IS NULL")
    expect(validated?).to be(true)

    challenge!
    expect { migration.migrate(:down) }.to raise_error(ActiveRecord::IrreversibleMigration, /1 unbound/)
    expect(check).to include("subject_id IS NULL")
  end
end
