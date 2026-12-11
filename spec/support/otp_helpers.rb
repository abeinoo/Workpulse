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
