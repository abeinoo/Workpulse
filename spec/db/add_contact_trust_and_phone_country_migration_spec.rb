require "rails_helper"
require Rails.root.join("db/migrate/20261210120000_add_contact_trust_and_phone_country")

# Runs the migration's real `up` / `down` (not only the backfill SQL), inside
# the example's transaction — PostgreSQL DDL is transactional, so the test
# database schema is restored afterwards. Review of PR #237: one authoritative
# operation per column / constraint, nothing existing is overwritten, a partial
# run can be retried, and lock-sensitive DDL is bounded by the 5 s lock_timeout.
RSpec.describe "AddContactTrustAndPhoneCountry migration (up / down / retry)" do
  let(:conn) { ActiveRecord::Base.connection }
  let(:migration) { AddContactTrustAndPhoneCountry.new.tap { |m| m.verbose = false } }
  let(:business) { create(:business) }

  CONSTRAINTS = %w[users_phone_number_status_check users_email_status_check businesses_phone_country_format].freeze
  STATUS_COLUMNS = %w[phone_number_status email_status phone_number_verified_at email_verified_at].freeze

  after { [ User, Business ].each(&:reset_column_information) }

  def reset_columns! = [ User, Business ].each(&:reset_column_information)

  def constraint_rows
    conn.select_rows(<<~SQL)
      SELECT conname, convalidated FROM pg_constraint
       WHERE conname IN (#{CONSTRAINTS.map { |c| conn.quote(c) }.join(', ')}) ORDER BY conname
    SQL
  end

  def statuses(user) = conn.select_one("SELECT phone_number_status, email_status FROM users WHERE id = #{user.id}").values

  # Users as they exist before the migration: contacts present, statuses not set.
  def seed_users
    {
      both:  create(:user, business: business, phone_number: "01011111111", email: "both@example.com"),
      phone: create(:user, business: business, phone_number: "01022222222", email: nil),
      email: create(:user, business: business, phone_number: nil, email: "only@example.com"),
      blank: create(:user, business: business, phone_number: "01033333333", email: nil).tap { |u| u.update_columns(phone_number: "") }
    }
  end

  def run(direction)
    migration.migrate(direction)
    reset_columns!
  end

  it "runs from the pre-migration schema: each column and constraint exactly once, validated, legacy backfill" do
    users = seed_users
    run(:down)
    expect(STATUS_COLUMNS.map { |c| conn.column_exists?(:users, c) }).to all(be(false))
    expect(conn.column_exists?(:businesses, :phone_country)).to be(false)
    expect(constraint_rows).to be_empty

    run(:up)
    expect(STATUS_COLUMNS.map { |c| conn.column_exists?(:users, c) }).to all(be(true))
    expect(conn.columns(:users).count { |c| c.name == "phone_number_status" }).to eq(1)
    expect(conn.column_exists?(:businesses, :phone_country)).to be(true)
    expect(constraint_rows).to eq(CONSTRAINTS.sort.map { |name| [ name, true ] })
    expect(statuses(users[:both])).to eq(%w[legacy legacy])
    expect(statuses(users[:phone])).to eq([ "legacy", nil ])
    expect(statuses(users[:email])).to eq([ nil, "legacy" ])
    expect(statuses(users[:blank])).to eq([ nil, nil ])
  end

  it "never overwrites existing legacy, unverified or verified statuses (re-run on a migrated schema)" do
    users = seed_users
    users[:both].update_columns(phone_number_status: "verified", email_status: "unverified")
    users[:phone].update_columns(phone_number_status: "legacy")
    users[:email].update_columns(email_status: "verified")

    run(:up) # re-run over an already-applied schema
    expect(statuses(users[:both])).to eq(%w[verified unverified])
    expect(statuses(users[:phone])).to eq([ "legacy", nil ])
    expect(statuses(users[:email])).to eq([ nil, "verified" ])
    expect(constraint_rows).to eq(CONSTRAINTS.sort.map { |name| [ name, true ] })
  end

  it "completes a partially applied run and keeps the statuses already written" do
    users = seed_users
    run(:down)
    # Partial state: columns added, one CHECK added NOT VALID, one status written.
    STATUS_COLUMNS.each { |c| conn.add_column :users, c, c.end_with?("_at") ? :datetime : :string }
    conn.add_check_constraint :users, AddContactTrustAndPhoneCountry::USER_CHECKS["users_phone_number_status_check"],
                              name: "users_phone_number_status_check", validate: false
    conn.execute("UPDATE users SET phone_number_status = 'verified' WHERE id = #{users[:both].id}")

    run(:up)
    expect(statuses(users[:both])).to eq(%w[verified legacy])
    expect(statuses(users[:phone])).to eq([ "legacy", nil ])
    expect(constraint_rows).to eq(CONSTRAINTS.sort.map { |name| [ name, true ] })
  end

  describe "an existing constraint of the expected name" do
    def definition(name)
      conn.select_value("SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = #{conn.quote(name)}")
    end

    # Pre-migration schema with the status columns already added (a partial run).
    def partial_columns!
      run(:down)
      STATUS_COLUMNS.each { |c| conn.add_column :users, c, c.end_with?("_at") ? :datetime : :string }
    end

    it "is accepted when NOT VALID with the expected rule, written differently, and is validated by the run" do
      users = seed_users
      partial_columns!
      # Same rule, another spelling — PostgreSQL normalizes both sides identically.
      conn.execute(<<~SQL)
        ALTER TABLE users ADD CONSTRAINT users_phone_number_status_check
          CHECK (phone_number_status IS NULL OR phone_number_status = ANY (ARRAY['legacy', 'unverified', 'verified'])) NOT VALID
      SQL
      expect(conn.select_value("SELECT convalidated FROM pg_constraint WHERE conname = 'users_phone_number_status_check'")).to be(false)

      run(:up)
      expect(constraint_rows).to eq(CONSTRAINTS.sort.map { |name| [ name, true ] })
      expect(statuses(users[:both])).to eq(%w[legacy legacy])
    end

    it "fails clearly on users when the same name enforces a different rule, and changes nothing" do
      partial_columns!
      conn.execute("ALTER TABLE users ADD CONSTRAINT users_email_status_check CHECK (email_status IS NULL OR email_status = 'legacy') NOT VALID")
      before = definition("users_email_status_check")

      expect { run(:up) }.to raise_error(AddContactTrustAndPhoneCountry::ConstraintMismatch) { |error|
        expect(error.message).to include("users_email_status_check", "on users", "expected:", "actual:",
                                          "'verified'", before.delete_suffix(" NOT VALID"))
      }
      expect(definition("users_email_status_check")).to eq(before)
      expect(conn.select_value("SELECT count(*) FROM pg_constraint WHERE conname = 'users_email_status_check'")).to eq(1)
      expect(conn.select_value("SHOW lock_timeout")).not_to eq(AddContactTrustAndPhoneCountry::LOCK_TIMEOUT)
    end

    it "fails clearly on businesses when the same name enforces a different rule" do
      run(:down)
      conn.add_column :businesses, :phone_country, :string, limit: 2
      conn.execute("ALTER TABLE businesses ADD CONSTRAINT businesses_phone_country_format CHECK (phone_country IS NULL OR length(phone_country) = 2)")

      expect { run(:up) }.to raise_error(AddContactTrustAndPhoneCountry::ConstraintMismatch, /businesses_phone_country_format on businesses/)
      expect(definition("businesses_phone_country_format")).to include("length(")
    end
  end

  it "bounds every users / businesses column and constraint change with the 5 s lock_timeout, then restores it" do
    seen = []
    original = conn.select_value("SHOW lock_timeout")
    %i[add_column add_check_constraint remove_column remove_check_constraint].each do |operation|
      allow(conn).to receive(operation).and_wrap_original do |method, *args, **options|
        seen << [ operation, conn.select_value("SHOW lock_timeout") ]
        method.call(*args, **options)
      end
    end

    run(:down)
    run(:up)
    expect(seen.map(&:first)).to include(:add_column, :add_check_constraint, :remove_column, :remove_check_constraint)
    expect(seen.map(&:last)).to all(eq(AddContactTrustAndPhoneCountry::LOCK_TIMEOUT))
    expect(conn.select_value("SHOW lock_timeout")).to eq(original)
  end
end
