require "rails_helper"

# No plaintext one-time code anywhere but the delivered message (§12 of the
# design): not in the database, job arguments, logs, the delivery log, the
# handle, or error reports.
RSpec.describe "Verification code leakage" do
  include ActiveJob::TestHelper

  let(:phone) { "+201012345678" }
  let(:log)   { StringIO.new }

  around do |example|
    original = Rails.logger
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(log))
    logger.level = ::Logger::DEBUG
    Rails.logger = logger
    ActiveRecord::Base.logger = logger
    ActiveJob::Base.logger = logger
    example.run
  ensure
    Rails.logger = original
    ActiveRecord::Base.logger = original
    ActiveJob::Base.logger = original
  end

  it "keeps the code out of the database, jobs, logs, reports and the handle" do
    reports = []
    allow(Rails.error).to receive(:report) { |e, **o| reports << "#{e.message} #{o.inspect}" }

    handle = Verification.issue(purpose: "password_recovery", channel: "sms", destination: phone, locale: "en",
                                subject: create(:user)).record
    jobs = enqueued_jobs.map { |j| j[:args].inspect }
    perform_enqueued_jobs
    code = otp_code_sent_to(phone)
    expect(code).to match(/\A\d{6}\z/)
    Verification.verify(public_id: handle.public_id, purpose: "password_recovery",
                        otp_code: code == "999999" ? "000000" : "999999")
    Verification.verify(public_id: handle.public_id, purpose: "password_recovery", otp_code: code)

    database = ActiveRecord::Base.connection.select_rows(<<~SQL).flatten.join("\n")
      SELECT row_to_json(c)::text FROM verification_challenges c
      UNION ALL SELECT row_to_json(d)::text FROM messaging_deliveries d
    SQL

    expect(database).not_to include(code)
    expect(database).not_to include("1012345678")
    expect(jobs.join).not_to include(code)
    expect(log.string).not_to include(code)
    expect(handle.to_h.values.map(&:to_s).join).not_to include(code)
    expect(reports.join).not_to include(code)
  end
end
