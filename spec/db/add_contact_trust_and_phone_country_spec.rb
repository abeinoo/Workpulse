require "rails_helper"
require Rails.root.join("db/migrate/20261210120000_add_contact_trust_and_phone_country")

# The contact-trust backfill (migration safety review 2026-12-11): batched,
# re-runnable, and with the original semantics — a present contact becomes
# `legacy`, a NULL or empty one stays NULL, and a status that is already set
# is never overwritten.
RSpec.describe "AddContactTrustAndPhoneCountry backfill" do
  let(:business) { create(:business) }

  # Pre-migration shape: contacts present, statuses not yet set.
  def legacy_user(phone:, email:)
    create(:user, business: business, phone_number: "01000000000", email: "seed-#{SecureRandom.hex(3)}@example.com").tap do |u|
      u.update_columns(phone_number: phone, email: email, phone_number_status: nil, email_status: nil)
    end
  end

  def backfill!(contact, limit: AddContactTrustAndPhoneCountry::BATCH_SIZE)
    ActiveRecord::Base.connection.exec_update(AddContactTrustAndPhoneCountry.backfill_batch_sql(contact, limit: limit))
  end

  # Runs batches until a batch updates nothing (bounded, like the migration loop).
  def backfill_all!(limit: AddContactTrustAndPhoneCountry::BATCH_SIZE)
    %w[phone_number email].sum do |contact|
      total = 0
      100.times do
        updated = backfill!(contact, limit: limit)
        break if updated.zero?

        total += updated
      end
      total
    end
  end

  it "marks present contacts legacy and leaves NULL / empty contacts without a status" do
    both     = legacy_user(phone: "01011111111", email: "both@example.com")
    phone    = legacy_user(phone: "01022222222", email: nil)
    email    = legacy_user(phone: nil,           email: "only@example.com")
    blank    = legacy_user(phone: "",            email: nil)

    backfill_all!
    expect(both.reload.slice(:phone_number_status, :email_status).values).to eq(%w[legacy legacy])
    expect(phone.reload.slice(:phone_number_status, :email_status).values).to eq([ "legacy", nil ])
    expect(email.reload.slice(:phone_number_status, :email_status).values).to eq([ nil, "legacy" ])
    expect(blank.reload.slice(:phone_number_status, :email_status).values).to eq([ nil, nil ])
  end

  it "never overwrites a status that is already set" do
    verified   = legacy_user(phone: "01033333333", email: "v@example.com")
    verified.update_columns(phone_number_status: "verified", email_status: "unverified")
    backfill_all!
    expect(verified.reload.slice(:phone_number_status, :email_status).values).to eq(%w[verified unverified])
  end

  it "processes every row in small batches and stops when done" do
    users = Array.new(5) { |i| legacy_user(phone: "0104444444#{i}", email: nil) }
    first = backfill!("phone_number", limit: 2)
    expect(first).to eq(2)
    backfill_all!(limit: 2)
    expect(users.map { |u| u.reload.phone_number_status }).to all(eq("legacy"))
    expect(backfill!("phone_number", limit: 2)).to eq(0)
  end

  it "is idempotent (a re-run after a partial or complete run changes nothing more)" do
    legacy_user(phone: "01055555555", email: "i@example.com")
    backfill_all!
    expect(backfill!("phone_number")).to eq(0)
    expect(backfill!("email")).to eq(0)
  end

  it "only accepts the two contact columns" do
    expect { AddContactTrustAndPhoneCountry.backfill_batch_sql("first_name") }.to raise_error(ArgumentError)
  end

  it "runs outside a DDL transaction so the users lock is never held across the backfill" do
    expect(AddContactTrustAndPhoneCountry.disable_ddl_transaction).to be(true)
  end

  describe ".comparable (constraint definition equivalence)" do
    def comparable(definition) = AddContactTrustAndPhoneCountry.comparable(definition)

    # PostgreSQL's renderings of the same rule, as observed on PostgreSQL 14.
    fresh    = "CHECK (((phone_number_status IS NULL) OR ((phone_number_status)::text = ANY ((ARRAY['legacy'::character varying, " \
               "'unverified'::character varying, 'verified'::character varying])::text[]))))"
    reloaded = "CHECK (((phone_number_status IS NULL) OR ((phone_number_status)::text = ANY (ARRAY[('legacy'::character varying)::text, " \
               "('unverified'::character varying)::text, ('verified'::character varying)::text]))))"
    any_text = "CHECK (((phone_number_status IS NULL) OR ((phone_number_status)::text = ANY (ARRAY['legacy'::text, " \
               "'unverified'::text, 'verified'::text]))))"

    it "treats PostgreSQL's renderings of the same rule as equal" do
      expect([ reloaded, any_text ].map { comparable(it) }).to all(eq(comparable(fresh)))
    end

    it "keeps a different value list, column, operator or function distinct" do
      [
        fresh.sub(", 'verified'::character varying", ""),
        fresh.sub("'legacy'", "'Legacy'"),
        fresh.gsub("phone_number_status", "email_status"),
        "CHECK (((phone_number_status IS NULL) OR ((phone_number_status)::text = 'legacy'::text)))",
        "CHECK (((phone_number_status IS NULL) OR ((phone_number_status)::text <> ALL ((ARRAY['legacy'::character varying, " \
        "'unverified'::character varying, 'verified'::character varying])::text[]))))"
      ].each { expect(comparable(it)).not_to eq(comparable(fresh)) }

      regex = "CHECK (((phone_country IS NULL) OR ((phone_country)::text ~ '^[A-Z]{2}$'::text)))"
      expect(comparable("CHECK (((phone_country IS NULL) OR (length((phone_country)::text) = 2)))")).not_to eq(comparable(regex))
      expect(comparable(regex.sub("{2}", "{3}"))).not_to eq(comparable(regex))
    end

    it "keeps string literals intact and never strips parentheses where grouping matters (AND / NOT)" do
      expect(comparable("CHECK ((x)::text = 'AND (y)'::text)")).to eq("CHECKx='AND (y)'")
      expect(comparable("CHECK ((a OR b) AND c)")).not_to eq(comparable("CHECK (a OR (b AND c))"))
      expect(comparable("CHECK ((NOT a) OR b)")).not_to eq(comparable("CHECK (NOT (a OR b))"))
    end
  end
end
