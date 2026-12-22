# frozen_string_literal: true

# Phone sign-in timing diagnostics, step 3b: the pre-registered analysis of
# docs/architecture/phone_otp_sign_in.md §15.3. Plain Ruby, no Rails.
#
#   ruby script/phone_otp_timing/analyze.rb tmp/phone_otp_timing/<label>.csv [server|client] > <label>.md
#
# For every class against the eligible class (the British classes against each
# other, see COUNTRY_PAIRS), on the per-round paired differences (class minus
# reference, milliseconds):
#   * 90 % bootstrap confidence intervals (10 000 resamples) of the median and of
#     the 20 % trimmed mean: TOST at alpha = 0.05;
#   * the difference of the 90th percentiles;
#   * PASS when both intervals lie inside [-δ, +δ] and the p90 difference inside
#     [-2δ, +2δ]; INCONCLUSIVE when an interval is wider than δ (more rounds needed,
#     never a pass); FAIL otherwise. δ = 1 ms, fixed before the run;
#   * reported only, not a criterion: the 95th percentiles and their difference;
#   * a threshold classifier trained on the even rounds and tested on the odd ones
#     must not tell the class from an eligible start more than 55 % of the time.
require "csv"

DELTA_MS = 1.0
RESAMPLES = 10_000
TRIM = 0.2
MAX_ACCURACY = 0.55

def quantile(sorted, q)
  return Float::NAN if sorted.empty?

  position = (sorted.size - 1) * q
  low = sorted[position.floor]
  high = sorted[position.ceil]
  low + ((high - low) * (position - position.floor))
end

def median(values) = quantile(values.sort, 0.5)

def trimmed_mean(values, trim = TRIM)
  sorted = values.sort
  cut = (sorted.size * trim).floor
  kept = sorted[cut...(sorted.size - cut)]
  kept.sum / kept.size
end

# 90 % percentile intervals of the median and of the trimmed mean, from the same resamples.
def bootstrap_intervals(values, random)
  size = values.size
  medians = []
  trimmed = []
  RESAMPLES.times do
    sample = Array.new(size) { values[random.rand(size)] }
    medians << median(sample)
    trimmed << trimmed_mean(sample)
  end
  [ medians, trimmed ].map { |estimates| estimates.sort!.then { [ quantile(estimates, 0.05), quantile(estimates, 0.95) ] } }
end

# Best single threshold (either direction) on the training half, scored on the other.
def classifier_accuracy(eligible_train, other_train, eligible_test, other_test)
  candidates = (eligible_train + other_train).sort.each_cons(2).map { |a, b| (a + b) / 2.0 }
  best = candidates.max_by do |threshold|
    above = other_train.count { |v| v > threshold } + eligible_train.count { |v| v <= threshold }
    [ above, (eligible_train.size + other_train.size) - above ].max
  end
  other_above = other_train.count { |v| v > best } + eligible_train.count { |v| v <= best }
  other_is_high = other_above >= (eligible_train.size + other_train.size) - other_above
  correct = other_test.count { |v| (v > best) == other_is_high } + eligible_test.count { |v| (v > best) != other_is_high }
  correct.to_f / (other_test.size + eligible_test.size)
end

def fmt(value) = format("%+.3f", value)

file, measure = ARGV
abort "usage: analyze.rb <run.csv> [server|client]" unless file
column = (measure || "server") == "client" ? "client_ns" : "server_ns"
rows = CSV.read(file, headers: true)
by_round = Hash.new { |hash, key| hash[key] = {} }
rows.each { |row| by_round[Integer(row["round"])][row["class"]] = Integer(row[column]) / 1_000_000.0 }
classes = rows.map { |row| row["class"] }.uniq
random = Random.new(20_261_222)
eligible = by_round.values.map { |round| round.fetch("eligible") }

# §15.3 compares every class with the eligible one. The British (undeliverable)
# classes differ from it in country as well as in outcome, and parsing and routing
# cost depend on the country, which the caller already knows; they are compared
# with each other instead (same country, account or not).
COUNTRY_PAIRS = { "undeliverable" => "undeliverable_unknown" }.freeze
references = classes.to_h { |name| [ name, "eligible" ] }
COUNTRY_PAIRS.each do |name, reference|
  next unless classes.include?(name) && classes.include?(reference)

  references[name] = reference
  references.delete(reference)
end

HEADER = "| Class | reference | n | median ms | p90 ms | p95 ms | median diff 90 % CI | trimmed-mean diff 90 % CI | p90 diff | p95 diff | classifier | verdict |"

def compare(name, reference, by_round, random)
  values = by_round.values.map { |round| round.fetch(name) }
  base = by_round.values.map { |round| round.fetch(reference) }
  diffs = by_round.values.map { |round| round.fetch(name) - round.fetch(reference) }
  sorted = values.sort
  median_ci, trimmed_ci = bootstrap_intervals(diffs, random)
  p90_diff = quantile(sorted, 0.9) - quantile(base.sort, 0.9)
  p95_diff = quantile(sorted, 0.95) - quantile(base.sort, 0.95) # reported only
  train, test = by_round.keys.sort.partition(&:even?)
  accuracy = classifier_accuracy(train.map { |r| by_round[r][reference] }, train.map { |r| by_round[r][name] },
                                 test.map { |r| by_round[r][reference] }, test.map { |r| by_round[r][name] })
  intervals = [ median_ci, trimmed_ci ]
  verdict =
    if intervals.any? { |low, high| high - low > DELTA_MS } then "INCONCLUSIVE"
    elsif intervals.all? { |low, high| low >= -DELTA_MS && high <= DELTA_MS } && p90_diff.abs <= 2 * DELTA_MS && accuracy <= MAX_ACCURACY
      "PASS"
    else "FAIL"
    end
  puts "| #{name} | #{reference} | #{values.size} | #{format('%.3f', median(values))} | #{format('%.3f', quantile(sorted, 0.9))} | #{format('%.3f', quantile(sorted, 0.95))} | " \
       "[#{fmt(median_ci[0])}, #{fmt(median_ci[1])}] | [#{fmt(trimmed_ci[0])}, #{fmt(trimmed_ci[1])}] | #{fmt(p90_diff)} | #{fmt(p95_diff)} | " \
       "#{format('%.1f', accuracy * 100)} % | #{verdict} |"
  verdict
end

puts HEADER
puts "|---|---|---|---|---|---|---|---|---|---|---|---|"
puts "| eligible | — | #{eligible.size} | #{format('%.3f', median(eligible))} | #{format('%.3f', quantile(eligible.sort, 0.9))} | #{format('%.3f', quantile(eligible.sort, 0.95))} | — | — | — | — | — | — |"
verdicts = references.filter_map do |name, reference|
  next if name == "eligible"

  compare(name, reference, by_round, random)
end

puts
puts "Measure: #{column == 'server_ns' ? 'server-side (Rack entry to response end)' : 'client-observed (loopback)'}; " \
     "δ = #{DELTA_MS} ms; #{eligible.size} rounds; #{RESAMPLES} bootstrap resamples."
overall = if verdicts.include?("FAIL") then "FAIL" elsif verdicts.include?("INCONCLUSIVE") then "INCONCLUSIVE" else "PASS" end
puts "Overall: **#{overall}**"
