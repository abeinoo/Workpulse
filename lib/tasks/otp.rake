namespace :otp do
  desc "Per-business OTP flow override: otp:flow[business_id,flow,on|off|default,owner_user_id]"
  task :flow, %i[business_id flow value owner_user_id] => :environment do |_task, args|
    business = Business.find(args.fetch(:business_id))
    owner    = User.find(args.fetch(:owner_user_id))
    value    = { "on" => true, "off" => false, "default" => nil }.fetch(args.fetch(:value))
    OrganizationAccess::Identity::Flags.set!(business: business, flow: args.fetch(:flow), value: value, actor: owner)
    effective = OrganizationAccess::Identity::Flags.enabled?(args[:flow], business: business.reload)
    puts "#{business.name}: #{args[:flow]} override=#{value.inspect} effective=#{effective}"
    puts "(not effective: no live messaging channel)" if !effective && value == true
  end

  desc "Show the effective OTP flows of a business: otp:status[business_id]"
  task :status, [ :business_id ] => :environment do |_task, args|
    business = Business.find(args.fetch(:business_id))
    puts "live channels: #{OrganizationAccess::Identity::Flags.live_channels.join(', ').presence || 'none'}"
    puts "phone_country: #{business.phone_country || '(not set)'}"
    OrganizationAccess::Identity::Flags::FLOWS.each do |flow|
      puts format("%-22s override=%-6s effective=%s", flow, business.otp_flow_overrides[flow].inspect,
                  OrganizationAccess::Identity::Flags.enabled?(flow, business: business))
    end
  end

  # Global phone sign-in switch (docs/architecture/phone_otp_sign_in.md §7).
  #   OPERATOR="name" REASON="why" [ACTOR_ID=user_id] bin/rails otp:phone_sign_in:disable
  namespace :phone_sign_in do
    switch = lambda do
      OrganizationAccess::Identity::PhoneSignInGlobalSwitch.new(operator: ENV["OPERATOR"], reason: ENV["REASON"],
                                                                actor_id: ENV["ACTOR_ID"])
    end
    overridden_off = lambda do
      Business.order(:id).select { |business| business.otp_flow_overrides["phone_sign_in"] == false }
    end
    report = lambda do |row|
      puts "global phone sign-in: #{row.enabled ? 'ON' : 'OFF'} (generation #{row.generation}, since #{row.changed_at.iso8601})"
      # D4 (2026-12-24): the global switch is the master. While it is OFF no
      # business can sign in by phone, whatever its override says.
      next puts("Off for every business: no override reaches past the global switch.") unless row.enabled

      businesses = overridden_off.call
      next if businesses.empty?

      puts "Businesses kept out by their own override OFF: #{businesses.map { |b| "#{b.id} #{b.name}" }.join(', ')}."
    end

    desc "Switch phone sign-in ON for every business without an override OFF (OPERATOR, REASON, ACTOR_ID)"
    task(enable: :environment) { report.call(switch.call.enable!) }

    desc "Switch phone sign-in OFF for every business and end every phone session (OPERATOR, REASON, ACTOR_ID)"
    task(disable: :environment) { report.call(switch.call.disable!) }

    desc "End every phone session and pending code, leaving the switch as it is (OPERATOR, REASON, ACTOR_ID)"
    task end_all_sessions: :environment do
      report.call(switch.call.end_all_sessions!)
      puts "Every phone session and code issued before this moment is invalid."
    end

    desc "Show the global phone sign-in switch and what stops it from being offered"
    task status: :environment do
      row = PhoneSignInSwitch.current
      row ? report.call(row) : puts("global phone sign-in: switch row MISSING (off for everybody)")
      flags = OrganizationAccess::Identity::Flags
      puts "trusted web origin: #{OrganizationAccess::Identity::PhoneSignInOrigin.trusted || 'NOT CONFIGURED (not offered)'}"
      puts "encryption and a live phone channel: #{flags.phone_sign_in_ready? ? 'ready' : 'NOT READY (not offered)'}"
      bypasses = OrganizationAccess::Identity::PhoneSignInDatabaseGuards.bypasses
      puts "database role: #{bypasses.empty? ? 'cannot bypass the guards' : "CAN BYPASS THE GUARDS (#{bypasses.join('; ')})"}"
      puts "offered: #{flags.phone_sign_in_offered?}"
    end
  end
end
