# Helpers for OTP specs: the code a destination received through Messaging's
# Fake adapter (the only place a plaintext code exists outside the job).
module OtpHelpers
  def otp_code_sent_to(destination)
    Messaging::Adapters::Fake.last_to(destination)&.variables&.fetch(:code)
  end

  def otp_codes_sent_to(destination)
    Messaging::Adapters::Fake.inbox.select { |m| m.destination == destination }.map { |m| m.variables[:code] }
  end
end

RSpec.configure do |config|
  config.include OtpHelpers
end

# Switches an OTP flow on for one business (the per-business override).
module OtpFlagHelpers
  def enable_otp_flow(business, *flows)
    flows.each { |flow| business.assign_otp_flow_override(flow, true) }
    business.save!
    business
  end
end

RSpec.configure do |config|
  config.include OtpFlagHelpers
end

# Self-registration fixtures (OTP P6).
module OtpRegistrationHelpers
  # A business accepting requests by both routes: the registration link (OTP
  # switches) and the 3asb directory (its own "Accept Employee Join Requests").
  def registration_business(**attrs)
    business = create(:business, phone_country: "EG", **attrs)
    enable_otp_flow(business, :registration, :account_activation)
    accept_join_requests(business)
  end

  # The business's own directory decision only (no OTP switch).
  def accept_join_requests(business, value = true)
    business.assign_join_requests_setting(value)
    business.save!
    business
  end

  def registration_reviewer(business, *extra, scope: "all_branches")
    perms = %w[view_employee_requests view_all_employee_requests approve_employee_requests reject_employee_requests] + extra.map(&:to_s)
    role = create(:permission_role, business: business, permissions: perms,
                                    permission_scopes: { "view_all_employee_requests" => scope })
    create(:user, business: business, permission_role: role)
  end

  def registration_link_for(business, actor: nil)
    actor ||= create(:user, :owner, business: business)
    OrganizationAccess::Identity::RegistrationLinks.new.rotate!(actor: actor).record
  end
end

RSpec.configure do |config|
  config.include OtpRegistrationHelpers
end
