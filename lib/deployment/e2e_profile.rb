module Deployment
  # End-to-end test profile (docs/architecture/phone_otp_sign_in.md §14): lets a
  # browser test read the synthetic one-time codes of the Fake adapter from a
  # local file. On only in the test environment AND with WORK_PULSE_E2E=1; an
  # ordinary test run is unaffected.
  #
  # The profile refuses to boot on any database but its own, so it can never
  # write to the RSpec, development or a shared one by mistake.
  module E2eProfile
    class WrongDatabase < StandardError; end

    DATABASE = "work_pulse_3asb_e2e".freeze

    module_function

    def active?(env: Rails.env, flag: ENV["WORK_PULSE_E2E"]) = env.to_s == "test" && flag == "1"

    def check!(database: ActiveRecord::Base.connection_db_config.database)
      return if database == DATABASE

      raise WrongDatabase, "WORK_PULSE_E2E=1 needs E2E_DB_NAME=#{DATABASE} (got #{database.inspect})"
    end
  end
end
