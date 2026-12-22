# frozen_string_literal: true

# Phone sign-in timing diagnostics, exploratory (not the pre-registered §15.3 test):
# latency of each start request split by what the PREVIOUS request in the run was.
# A real start enqueues Verification::DeliverCodeJob, which does the delivery work
# right after the response (in-process :async in the E2E profile); a decoy's job
# returns at once. If that work slows the next request, classes that more often
# follow a real start get a heavier tail. Plain Ruby, no Rails.
#
#   ruby script/phone_otp_timing/tail_by_previous.rb tmp/phone_otp_timing/<label>.csv
#   FLOW=revised ruby script/phone_otp_timing/tail_by_previous.rb ...   (runs of the §2.12 flow)
#
# Before §2.12 only numbers an eligible account held got a real code. Since §2.12 every deliverable
# number does, and only the two undeliverable classes get decoys.
require "csv"

DECOYS_SINCE_2_12 = %w[undeliverable undeliverable_unknown].freeze
REAL_BEFORE_2_12 = %w[eligible eligible_legacy].freeze
real = ->(name) { ENV["FLOW"] == "revised" ? !DECOYS_SINCE_2_12.include?(name) : REAL_BEFORE_2_12.include?(name) }

def quantile(values, q)
  sorted = values.sort
  sorted.empty? ? Float::NAN : sorted[((sorted.size - 1) * q).round]
end

rows = CSV.read(ARGV.fetch(0), headers: true).map do |row|
  [ Integer(row["round"]), Integer(row["position"]), row["class"], Integer(row["server_ns"]) / 1_000_000.0 ]
end
rows.sort_by! { |round, position, _, _| [ round, position ] }

split = Hash.new { |hash, key| hash[key] = { real: [], decoy: [] } }
rows.each_cons(2) { |previous, current| split[current[2]][real.call(previous[2]) ? :real : :decoy] << current[3] }

puts "| Class | after a real start: n, median, p90 (ms) | after a decoy start: n, median, p90 (ms) |"
puts "|---|---|---|"
split.sort.each do |name, by|
  cells = %i[real decoy].map { |key| format("%d, %.2f, %.2f", by[key].size, quantile(by[key], 0.5), quantile(by[key], 0.9)) }
  puts "| #{name} | #{cells.join(' | ')} |"
end

%i[decoy real].each do |after|
  reference = split.fetch("eligible")[after]
  puts
  puts "p90 difference against eligible, both restricted to requests that follow a #{after} start (ms):"
  split.sort.each do |name, by|
    next if name == "eligible"

    puts format("  %-24s %+.2f", name, quantile(by[after], 0.9) - quantile(reference, 0.9))
  end
end
