require "rails_helper"

# Nobody can tell from the API whether a number has an account
# (docs/architecture/phone_otp_sign_in.md §6, §15.3). Mandatory in CI: the
# answers, and the SQL statements that produce them, are the same for every
# kind of number.
RSpec.describe "Phone sign-in enumeration parity", type: :request do
  include ActiveJob::TestHelper

  let(:business) { create(:business, phone_country: "EG") }
  let(:other)    { create(:business, phone_country: "EG") }
  let(:off)      { create(:business, phone_country: "EG") }

  before do
    create_phone_switch!(enabled: true)
    owner = create(:user, :owner, business: off)
    OrganizationAccess::Identity::Flags.set!(business: off, flow: :phone_sign_in, value: false, actor: owner)
    # One row per channel, created on its first use ever, whoever asks.
    %w[whatsapp sms].each { |channel| Messaging::ChannelState.find_or_create_by!(channel: channel) }
    warm_up
  end

  # Same last two digits everywhere, so the masked hint can be compared too.
  def cases
    {
      eligible:              [ "+201011111178", -> { person("+201011111178") } ],
      eligible_legacy:       [ "+201011111278", -> { person("+201011111278", status: "legacy") } ],
      unknown:               [ "+201011111378", -> { } ],
      inactive:              [ "+201011111478", -> { person("+201011111478", active: false) } ],
      pending:               [ "+201011111578", -> { person("+201011111578").update_columns(encrypted_password: "") } ],
      unverified:            [ "+201011111678", -> { person("+201011111678", status: "unverified") } ],
      flow_off:              [ "+201011111778", -> { person("+201011111778", in_business: off) } ],
      inactive_business:     [ "+201011111878", -> { person("+201011111878", in_business: create(:business, phone_country: "EG").tap { |b| b.update_column(:active, false) }) } ],
      shared:                [ "+201011111978", -> { person("+201011111978") && person("01011111978", in_business: other) } ],
      shared_with_pending:   [ "+201011112078", -> { person("+201011112078") && person("01011112078", in_business: other).update_columns(encrypted_password: "") } ],
      shared_with_unverified: [ "+201011112178", -> { person("+201011112178") && person("01011112178", in_business: other, status: "unverified") } ],
      not_deliverable:       [ "+201011112278", lambda {
        person("+201011112278")
        allow(Messaging).to receive(:deliverable?).and_call_original
        allow(Messaging).to receive(:deliverable?).with(anything, "+201011112278").and_return(false)
      } ]
    }
  end

  def person(number, status: "verified", in_business: business, **attributes)
    phone_user!(number, status: status, business: in_business, **attributes)
  end

  # First use creates the per-channel breaker rows.
  def warm_up
    request_phone_code("+201099999978")
    enqueued_jobs.clear
  end

  # The normalized statements in order. `columns: false` (after the start) leaves
  # out which columns an UPDATE sets: a decoy never had a code to clear, so its
  # row changes two columns fewer in the same statement.
  def recorded(columns: true)
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      next if %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached]

      statements << payload[:sql].gsub(/'(?:[^']|'')*'|\$\d+|\b\d+\b|\bNULL\b|\bTRUE\b|\bFALSE\b/i, "?").gsub(/\((\?(, )?)+\)/, "(?)")
    end
    yield
    columns ? statements : statements.map { |sql| sql.sub(/\A(UPDATE \S+ SET) .* WHERE /m, '\1 … WHERE ') }
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  def answer
    body = response.parsed_body.except("request_id")
    body["data"] = body["data"].except("challenge_token") if body["data"].is_a?(Hash)
    [ response.status, body, response.headers.to_h.transform_keys(&:downcase).except("x-request-id", "x-runtime", "etag") ]
  end

  def start(number)
    post "/api/v1/auth/phone_otp", params: { phone: number }, as: :json
    response.parsed_body.dig("data", "challenge_token")
  end

  # The same step for every case; each result must equal the eligible one.
  def expect_same(results)
    reference = results.fetch(:eligible)
    results.each { |name, result| expect(result).to eq(reference), "#{name} differs from eligible: #{first_difference(result, reference)}" }
  end

  def first_difference(one, other)
    return "nothing" if one == other
    return "#{one.inspect[0, 600]}\n vs #{other.inspect[0, 600]}" unless one.is_a?(Array) && other.is_a?(Array)

    index = (0...[ one.size, other.size ].max).find { |i| one[i] != other[i] }
    "[#{index}]#{first_difference(one[index], other[index])}"
  end

  it "gives the same answer, statements and jobs at start" do
    freeze_time
    results = cases.to_h do |name, (number, prepare)|
      instance_exec(&prepare)
      statements = recorded { start(number) }
      jobs = enqueued_jobs.map { |job| job["job_class"] }
      enqueued_jobs.clear
      [ name, [ answer, statements, jobs ] ]
    end
    expect(results[:eligible][0][0]).to eq(202)
    expect(results[:eligible][2]).to eq([ "Verification::DeliverCodeJob" ])
    # Controls (§2.12): every deliverable number gets a real code; only the eligible
    # ones (unverified included) are bound to an account; the only decoy is the
    # number that cannot be delivered to.
    expect(Verification::Challenge.where(decoy: true).count).to eq(1)
    expect(Verification::Challenge.where.not(subject_id: nil).count).to eq(3)
    expect_same(results)
  end

  it "gives the same answers and statements on resend, wrong, expired and locked codes, whatever was delivered" do
    freeze_time
    began = Time.current
    results = cases.to_h do |name, (number, prepare)|
      travel_to(began)
      instance_exec(&prepare)
      steps = []
      token = nil
      perform_enqueued_jobs { token = start(number) }
      step = lambda do |path, **params|
        statements = recorded(columns: false) { post "/api/v1/auth/phone_otp#{path}", params: { challenge_token: token, **params }, headers: phone_browser_headers, as: :json }
        steps << [ answer, statements ]
        fresh = response.parsed_body.dig("data", "challenge_token")
        token = fresh if fresh
      end
      real = otp_code_sent_to(number)
      wrong = real == "123456" ? "654321" : "123456"

      step.call("/session", otp_code: wrong)
      step.call("/resend")                       # cooldown
      travel 61.seconds
      step.call("/resend")
      perform_enqueued_jobs
      step.call("/resend", channel: "email")
      travel 121.seconds
      step.call("/resend", channel: "sms")
      perform_enqueued_jobs
      travel 6.minutes                           # past every code's own validity
      step.call("/session", otp_code: otp_code_sent_to(number) || "123456")
      step.call("/session", otp_code: "1")
      step.call("/session", otp_code: wrong)
      step.call("/session", otp_code: wrong)
      step.call("/session", otp_code: wrong)
      step.call("/resend")
      [ name, steps ]
    end
    codes = results[:eligible].map { |(status, body, _), _| body.dig("error", "details", 0, "code") || status }
    expect(codes).to eq([ "otp.invalid", "otp.cooldown", 202, "otp.cooldown", 202, "otp.invalid", "otp.invalid", "otp.invalid",
                          "otp.locked", "otp.locked", "otp.not_found" ])
    expect_same(results)
  end

  # A bound challenge whose account can no longer sign in answers like any other
  # challenge (here an unbound one) and sends nothing; the unbound one is
  # delivered (§2.12).
  it "answers a challenge that can no longer sign in like any other, and sends nothing (T74)" do
    freeze_time
    phone_number = "+201011111178"
    user = person(phone_number)
    changes = { feature: -> { set_phone_switch!(false) && set_phone_switch!(true) },
                user: -> { phone_sql("UPDATE users SET phone_number_status = 'unverified' WHERE id = ?", user.id) } }
    resend = lambda do |token|
      Messaging::Adapters::Fake.clear!
      statements = recorded(columns: false) { post "/api/v1/auth/phone_otp/resend", params: { challenge_token: token }, as: :json }
      [ answer, statements ]
    end
    changes.each_value do |change|
      user.update_columns(phone_number_status: "verified")
      real = start(phone_number)
      decoy = start("+201011111378")
      change.call
      travel 61.seconds
      expect(resend.call(real)).to eq(resend.call(decoy))
      perform_enqueued_jobs
      expect(otp_code_sent_to(phone_number)).to be_nil
      expect(otp_code_sent_to("+201011111378")).to be_present
    end
  end

  it "detects a difference (control)" do
    results = { eligible: nil, unknown: nil }
    allow(OrganizationAccess::Identity::PhoneSignInAccounts).to receive(:eligible?).and_wrap_original do |original, *args|
      User.where(id: 0).pick(:id) # work that depends on an account existing
      original.call(*args)
    end
    cases.slice(:eligible, :unknown).each { |name, (number, prepare)| instance_exec(&prepare) && results[name] = recorded { start(number) } }
    expect { expect_same(results) }.to raise_error(RSpec::Expectations::ExpectationNotMetError)
  end
end
