module OrganizationAccess
  # Whether a business accepts employee join requests through the 3asb
  # business directory (2026-12-28). The ONE place that decides it: the
  # directory's accepting_requests, the validate / submit endpoints and the
  # (currently switched-off) verified directory route all ask accepting?.
  #
  # Two separate questions, never mixed:
  #
  #   1. The business's decision (Business#accepts_join_requests?) — an
  #      operational preference its owner, or an administrator allowed by
  #      RegistrationRequestPolicy#manage_intake?, switches on and off through
  #      the audited JoinRequestIntakeSetting. Off by default.
  #   2. The system's technical prerequisites (technically_ready?) — owned by
  #      the platform, never by the business, and never changed by the
  #      business's decision:
  #        * while directory contact verification is off
  #          (RegistrationSubmission::DIRECTORY_CONTACT_VERIFICATION, the
  #          current state) a directory request sends no message, so nothing
  #          is required;
  #        * once it is on, the applicant must receive a one-time code, so the
  #          OTP registration switches and a live channel must be in place
  #          (RegistrationSubmission.available?, unchanged).
  #
  # Switching the business's decision on never switches an OTP flow on, never
  # changes messaging, and never makes the business responsible for (1)'s
  # counterpart (2). Join requests through a registration link keep their own
  # rule (RegistrationSubmission.available?), as before.
  module JoinRequestIntake
    module_function

    # The business accepts directory join requests right now.
    def accepting?(business)
      return false unless business&.active?

      business.accepts_join_requests? && technically_ready?(business)
    end

    # The platform side only (see above); true while no code is sent.
    def technically_ready?(business)
      return true unless Identity::RegistrationSubmission.directory_contact_verification?

      Identity::RegistrationSubmission.available?(business)
    end
  end
end
