# frozen_string_literal: true

# Phone sign-in timing diagnostics, step 3a: the measurement client
# (docs/architecture/phone_otp_sign_in.md §15.3). Plain Ruby, no Rails.
#
#   ruby script/phone_otp_timing/run.rb tmp/phone_otp_timing/numbers.json http://127.0.0.1:<port> <origin> \
#     > tmp/phone_otp_timing/<label>.csv
#
# Randomized complete blocks: every round sends one start request for every class,
# in a fresh random order, with that round's own numbers. The first WARMUP rounds
# are sent and discarded. Every request comes from its own documentation-range
# address (2001:db8::/32, RFC 3849) through X-Forwarded-For, so per-IP limits and
# the captcha rule meet every class in the same fresh state: no limit is changed.
# Only 127.0.0.1 is ever contacted.
require "json"
require "net/http"
require "uri"

numbers_file, base, origin = ARGV
abort "usage: run.rb numbers.json http://127.0.0.1:<port> <trusted origin>" unless numbers_file && base && origin
uri = URI(base)
abort "refused: the diagnostic talks to 127.0.0.1 only" unless uri.host == "127.0.0.1"

data = JSON.parse(File.read(numbers_file))
warmup = Integer(ENV.fetch("WARMUP", "200"))
seed = Integer(ENV.fetch("SEED", "20261222"))
random = Random.new(seed)
classes = data.fetch("classes")
rounds = data.fetch("rounds")
abort "not enough rounds for the warm-up" if rounds.size <= warmup

http = Net::HTTP.new(uri.host, uri.port)
http.keep_alive_timeout = 30
http.start
address = 0
reference_body = nil

puts "round,class,position,status,server_ns,client_ns"
rounds.each_with_index do |by_class, round|
  classes.shuffle(random: random).each_with_index do |name, position|
    address += 1
    request = Net::HTTP::Post.new("/api/v1/auth/phone_otp")
    request["Content-Type"] = "application/json"
    request["Accept"] = "application/json"
    request["Origin"] = origin
    request["Sec-Fetch-Site"] = "same-origin"
    request["Sec-Fetch-Mode"] = "cors"
    request["X-Forwarded-For"] = format("2001:db8:%<high>x:%<low>x::1", high: address >> 16, low: address & 0xffff)
    request.body = JSON.generate(phone: by_class.fetch(name))

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)
    response = http.request(request)
    client_ns = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond) - started

    # Every class must get the same answer. The token, the hint of the number and
    # the times naturally differ per request; their presence is still compared.
    body = JSON.parse(response.body)
    body.delete("request_id")
    data = body["data"]
    if data.is_a?(Hash)
      %w[challenge_token destination_hint expires_at resend_available_at].each { |key| data[key] = !data[key].nil? }
    end
    reference_body ||= body
    abort "round #{round} #{name}: #{response.code} #{body.inspect[0, 300]}" unless response.code == "202" && body == reference_body

    next if round < warmup

    puts [ round - warmup, name, position, response.code, response["x-timing-server-ns"], client_ns ].join(",")
  end
  warn "round #{round + 1}/#{rounds.size}" if ((round + 1) % 250).zero?
end
http.finish
