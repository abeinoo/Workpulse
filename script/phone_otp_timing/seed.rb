# frozen_string_literal: true

# Phone sign-in timing diagnostics, step 1 of 3: synthetic data
# (docs/architecture/phone_otp_sign_in.md §15.3, method; §15.3.1, how to run).
# A diagnostic, never part of CI.
#
#   RAILS_ENV=test WORK_PULSE_E2E=1 E2E_DB_NAME=work_pulse_3asb_e2e DB_PORT=<port> \
#   PHONE_OTP_TIMING_CLUSTER=<cluster_name of that server> ROUNDS=2000 WARMUP=200 \
#     bin/rails runner script/phone_otp_timing/seed.rb > tmp/phone_otp_timing/numbers.json
#
# It writes only to an EMPTY end-to-end database (schema loaded, no users) on the
# PostgreSQL server whose cluster_name is given, and refuses anything else: the
# shared E2E database has users, so it is never seeded. Everything it creates is
# synthetic: example.test addresses, numbers that receive nothing (the Fake
# adapter of the test environment sends no message).
require "json"

module PhoneOtpTiming
  module Seed
    DOMAIN = "timing.example.test"
    # The classes of §15.3, plus three more decoy reasons the start must hide.
    CLASSES = %w[eligible eligible_legacy unknown inactive pending unverified flow_off inactive_business
                 shared shared_with_pending shared_with_unverified undeliverable undeliverable_unknown].freeze
    BACKGROUND = Integer(ENV.fetch("BACKGROUND_USERS", "10000"))

    module_function

    def call
      guard!
      rounds = Integer(ENV.fetch("ROUNDS", "2000")) + Integer(ENV.fetch("WARMUP", "200"))
      businesses = create_businesses
      numbers = Array.new(rounds) { |round| CLASSES.to_h { |name| [ name, number(name, round) ] } }
      insert_users(class_users(numbers, businesses) + background_users(businesses))
      enable_switch
      waive_delivery_budgets
      check_sample!(numbers.first)
      $stdout.puts JSON.generate(classes: CLASSES, rounds: numbers)
      warn "seeded #{User.count} synthetic users in #{Business.count} businesses; #{rounds} rounds of #{CLASSES.size} classes"
    end

    def guard!
      connection = ActiveRecord::Base.connection
      expected = ENV["PHONE_OTP_TIMING_CLUSTER"].to_s
      cluster = connection.select_value("SELECT current_setting('cluster_name')").to_s
      abort "refused: RAILS_ENV=test with WORK_PULSE_E2E=1 only" unless Rails.env.test? && Deployment::E2eProfile.active?
      abort "refused: set PHONE_OTP_TIMING_CLUSTER to the cluster_name of a disposable server" if expected.empty?
      abort "refused: connected to cluster #{cluster.inspect}, not #{expected.inspect}" unless cluster == expected
      abort "refused: the database already has users; seed only an empty one" if User.exists?
    end

    # Egyptian mobile numbers +2010 <class><round>; unknown ones +2012…; undeliverable
    # ones are valid British mobile numbers, a country no channel serves
    # (config/messaging.yml), so they get a decoy and nothing is sent anywhere.
    # undeliverable_unknown is the same kind of British number with no account:
    # the fair reference for undeliverable, since parsing and routing cost
    # depend on the country, which the caller already knows.
    def number(name, round)
      return format("+447911%06d", round) if name == "undeliverable"
      return format("+447912%06d", round) if name == "undeliverable_unknown"

      prefix = name == "unknown" ? "12" : "10"
      format("+20%s%02d%06d", prefix, CLASSES.index(name), round)
    end

    def create_businesses
      now = Time.current
      rows = {
        main: { active: true, settings: nil }, other: { active: true, settings: nil },
        off: { active: true, settings: { "otp_flows" => { "phone_sign_in" => false } } },
        inactive: { active: false, settings: nil }, saudi: { active: true, settings: nil, phone_country: "SA" }
      }
      rows.to_h do |key, attributes|
        record = { name: "Timing #{key}", phone_country: "EG", created_at: now, updated_at: now }.merge(attributes)
        [ key, Business.insert!(record, returning: :id).first["id"] ]
      end
    end

    def class_users(numbers, businesses)
      numbers.each_with_index.flat_map do |by_class, round|
        by_class.flat_map { |name, number| users_for(name, number, round, businesses) }
      end
    end

    def users_for(name, number, round, ids)
      national = "0#{number.delete_prefix('+20')}"
      one = ->(**attributes) { user("#{name}-#{round}", number, business_id: ids[:main], **attributes) }
      second = ->(**attributes) { user("#{name}-#{round}-b", national, business_id: ids[:other], **attributes) }
      case name
      when "eligible", "undeliverable" then [ one.call ]
      when "eligible_legacy" then [ one.call(phone_number_status: "legacy") ]
      when "unknown", "undeliverable_unknown" then []
      when "inactive" then [ one.call(active: false) ]
      when "pending" then [ one.call(encrypted_password: "") ]
      when "unverified" then [ one.call(phone_number_status: "unverified") ]
      when "flow_off" then [ one.call(business_id: ids[:off]) ]
      when "inactive_business" then [ one.call(business_id: ids[:inactive]) ]
      when "shared" then [ one.call, second.call ]
      when "shared_with_pending" then [ one.call, second.call(encrypted_password: "") ]
      when "shared_with_unverified" then [ one.call, second.call(phone_number_status: "unverified") ]
      end
    end

    # Every stored format of §17 is present: E.164, 00-international, national, unclassifiable.
    def background_users(ids)
      Array.new(BACKGROUND) do |index|
        digits = format("11%08d", index)
        stored = [ "+20#{digits}", "0020#{digits}", "0#{digits}", digits ][index % 4]
        if (index % 10).zero?
          user("background-#{index}", format("05%08d", index), business_id: ids[:saudi])
        else
          user("background-#{index}", stored, business_id: ids[index.even? ? :main : :other],
                                               phone_number_status: %w[legacy verified unverified][index % 3])
        end
      end
    end

    def user(key, phone, **attributes)
      now = Time.current
      { email: "#{key}@#{DOMAIN}", phone_number: phone, phone_number_status: "verified", active: true,
        encrypted_password: "synthetic-not-a-bcrypt-hash", created_at: now, updated_at: now }.merge(attributes)
    end

    def insert_users(rows) = rows.each_slice(5_000) { |slice| User.insert_all!(slice) }

    def enable_switch
      ActiveRecord::Base.transaction do
        connection = ActiveRecord::Base.connection
        connection.execute("SET LOCAL workpulse.operator = 'phone OTP timing diagnostics'")
        connection.execute("SET LOCAL workpulse.change_reason = 'synthetic timing run on a disposable database'")
        connection.execute("INSERT INTO phone_sign_in_switch (id, enabled) VALUES (1, false) ON CONFLICT (id) DO NOTHING")
        connection.execute("UPDATE phone_sign_in_switch SET enabled = true WHERE id = 1")
      end
    end

    # A run sends thousands of (fake) codes: the daily budget would open the WhatsApp
    # breaker mid-run and move every later start to SMS. The operator's own waiver
    # (bin/rails messaging:reset[channel]) lifts it for this UTC day, here only.
    # It also creates both channel rows, which otherwise appear on first use.
    def waive_delivery_budgets = %w[whatsapp sms].each { |channel| Messaging::CircuitBreaker.reset!(channel) }

    # The data mean what their class says: only the eligible ones find an account
    # (since §2.12, 2026-12-22, an unverified number is eligible too).
    BOUND = %w[eligible eligible_legacy unverified undeliverable].freeze

    def check_sample!(by_class)
      wrong = by_class.reject do |name, number|
        found = OrganizationAccess::Identity::PhoneSignInAccounts.eligible_for(number)
        BOUND.include?(name) ? found : found.nil?
      end
      abort "class set-up is wrong for: #{wrong.keys.join(', ')}" if wrong.any?
    end
  end
end

PhoneOtpTiming::Seed.call
