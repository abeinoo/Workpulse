# frozen_string_literal: true

# Phone sign-in timing diagnostics, exploratory (not the pre-registered §15.3 test):
# latency of each start request split by what the PREVIOUS request in the run was.
# A real start enqueues Verification::DeliverCodeJob, which does the delivery work
# right after the response (in-process :async in the E2E profile); a decoy's job
# returns at once. If that work slows the next request, classes that more often
# follow a real start get a heavier tail. Plain Ruby, no Rails.
#
#   ruby script/phone_otp_timing/tail_by_previous.rb tmp/phone_otp_timing/<label>.csv
require "csv"

REAL = %w[eligible eligible_legacy].freeze

def quantile(values, q)
  sorted = values.sort
  sorted.empty? ? Float::NAN : sorted[((sorted.size - 1) * q).round]
end

rows = CSV.read(ARGV.fetch(0), headers: true).map do |row|
  [ Integer(row["round"]), Integer(row["position"]), row["class"], Integer(row["server_ns"]) / 1_000_000.0 ]
end
rows.sort_by! { |round, position, _, _| [ round, position ] }

split = Hash.new { |hash, key| hash[key] = { real: [], decoy: [] } }
rows.each_cons(2) { |previous, current| split[current[2]][REAL.include?(previous[2]) ? :real : :decoy] << current[3] }

puts "| Class | after a real start: n, median, p90 (ms) | after a decoy start: n, median, p90 (ms) |"
puts "|---|---|---|"
split.sort.each do |name, by|
  cells = %i[real decoy].map { |key| format("%d, %.2f, %.2f", by[key].size, quantile(by[key], 0.5), quantile(by[key], 0.9)) }
  puts "| #{name} | #{cells.join(' | ')} |"
end

reference = split.fetch("eligible")[:decoy]
puts
puts "p90 difference against eligible, both restricted to requests that follow a decoy start (ms):"
split.sort.each do |name, by|
  next if name == "eligible"

  puts format("  %-24s %+.2f", name, quantile(by[:decoy], 0.9) - quantile(reference, 0.9))
end
