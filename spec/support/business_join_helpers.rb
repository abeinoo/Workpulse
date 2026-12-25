# Self-service join requests through the public business directory (2026-12-25).
module BusinessJoinHelpers
  def directory_id(business) = OrganizationAccess::BusinessDirectory.public_id(business)

  # The applicant's own employee data (an Employee Add Request's fields, no job
  # title and no hire date: the reviewer sets that at approval).
  def join_profile(**overrides)
    edr_params(**overrides).except(:job_title, :hire_date, :manager_notes).merge(applicant_notes: overrides[:applicant_notes])
  end

  def join_json = JSON.parse(response.body)

  def start_join(business, phone_number: nil, email: nil, channel: nil, headers: {})
    body = { business_id: directory_id(business), phone_number: phone_number, email: email, channel: channel }.compact
    perform_enqueued_jobs { post "/api/v1/business_join_requests", params: body, as: :json, headers: headers }
    join_json.dig("data", "challenge_token")
  end

  def verify_join(token, code, profile: join_profile, headers: {})
    post "/api/v1/business_join_requests/verify",
         params: { challenge_token: token, otp_code: code, profile: profile }, headers: headers
  end

  # The temporary direct submission (no contact verification).
  def submit_join(business_or_id, profile: join_profile, headers: {})
    id = business_or_id.is_a?(Business) ? directory_id(business_or_id) : business_or_id
    post "/api/v1/business_join_requests/submit", params: { business_id: id, profile: profile }, headers: headers
  end

  # A pending directory request, as RegistrationSubmission creates it.
  def directory_request_for(business, phone: "+201001234567", email: nil, **profile_overrides)
    contact = email || phone
    request = RegistrationRequest.create!(
      business: business, source: "directory", first_name: "محمد", last_name: "أحمد علي حسن",
      phone_number: email ? nil : phone, email: email, contact_digest: Verification.digest_destination(contact),
      verified_channel: email ? "email" : "sms", contact_verified_at: Time.current, expires_at: 30.days.from_now
    )
    profile = RegistrationRequestProfile.new(join_profile(phone_number: email ? "01001234567" : phone, **profile_overrides))
    profile.registration_request = request
    profile.save!
    request
  end
end

RSpec.configure { |c| c.include BusinessJoinHelpers }
