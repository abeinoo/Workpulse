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
end
