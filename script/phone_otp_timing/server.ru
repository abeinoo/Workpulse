# frozen_string_literal: true

# Phone sign-in timing diagnostics, step 2 of 3: the application under Puma, as
# in production, plus one response header with the server-side latency (request
# start to response end inside Rack). For this diagnostic only; never deployed.
#
#   RAILS_ENV=test WORK_PULSE_E2E=1 E2E_DB_NAME=work_pulse_3asb_e2e DB_PORT=<port> RAILS_MAX_THREADS=<n> \
#     bundle exec puma -C /dev/null -t <n>:<n> -b tcp://127.0.0.1:<http port> script/phone_otp_timing/server.ru
require_relative "../../config/environment"

# Production log level (config/environments/production.rb).
Rails.logger.level = :info
ActiveRecord::Base.logger = nil

# PHONE_OTP_TIMING_JOBS=worker: the code is delivered by a separate Solid Queue
# worker (bin/jobs, same throw-away database), as in production without
# SOLID_QUEUE_IN_PUMA; the request only enqueues. Default: the test
# environment's in-process :async adapter, i.e. delivery inside the web process.
ActiveJob::Base.queue_adapter = :solid_queue if ENV["PHONE_OTP_TIMING_JOBS"] == "worker"

# Wraps the whole Rails stack; the body is materialised before the clock stops.
class PhoneOtpTimingClock
  HEADER = "x-timing-server-ns"

  def initialize(app) = (@app = app)

  def call(env)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)
    status, headers, body = @app.call(env)
    parts = []
    body.each { |part| parts << part }
    body.close if body.respond_to?(:close)
    headers[HEADER] = (Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond) - started).to_s
    [ status, headers, parts ]
  end
end

run PhoneOtpTimingClock.new(Rails.application)
