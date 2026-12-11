require "rails_helper"

# OTP boundaries (docs/architecture/otp_verification_architecture.md §3):
# * only Verification itself touches its internals (Challenge, Codes, jobs) —
#   everyone else uses the public Verification API;
# * the Organization & Access identity workflows reach Workforce only through
#   the OA-defined RegistrationProfile contract;
# * only the OA identity surfaces use Verification — so platform administration
#   (ADR D-2, TOTP) can never reach the business OTP engine.
RSpec.describe "OTP identity boundary" do
  def code_of(file) = File.readlines(file).reject { |l| l.strip.start_with?("#") }.join
  def relative(file) = file.delete_prefix("#{Rails.root}/")

  verification_own = Dir[Rails.root.join("app/{services,models,jobs}/verification{.rb,/**/*.rb}")]
  app_ruby = Dir[Rails.root.join("app/**/*.{rb,erb}")] - verification_own

  it "keeps Verification internals private to Verification" do
    offenders = app_ruby.select { |f| code_of(f).match?(/Verification::(Challenge|Codes|DeliverCodeJob|ExpiryJob|RetentionJob)\b/) }
    expect(offenders.map { |f| relative(f) }).to be_empty
  end

  it "keeps the OA identity workflows away from Workforce" do
    files = Dir[Rails.root.join("app/services/organization_access/identity/**/*.rb")]
    expect(files).not_to be_empty
    offenders = files.select { |f| code_of(f).match?(/\b(Workforce|EmployeeDataRequest\w*|EmployeeDataRequests)::?/) }
    expect(offenders.map { |f| relative(f) }).to be_empty
  end

  # Platform administration (ADR D-2) authenticates with TOTP on its own
  # identity and must never reach the business OTP engine. Rather than a glob
  # over platform code that does not exist yet, this pins WHO may use the
  # Verification API at all: only the Organization & Access identity surfaces.
  # Any other caller (a future platform-admin controller included) fails here.
  VERIFICATION_CALLERS = %r{\Aapp/(
      (services|models|jobs)/verification(/|\.rb\z) |
      services/organization_access/identity/ |
      models/user\.rb\z |
      controllers/(users|profile)/ |
      controllers/api/v1/(auth|me)/ |
      controllers/api/v1/registration_(links|requests)_controller\.rb\z |
      controllers/admin/(registration_(requests|links)|activation_invites)_controller\.rb\z |
      views/(users|profile)/ |
      views/admin/users/_activation_invite\.html\.erb\z
    )}x

  it "lets only the Organization & Access identity surfaces use the business OTP engine" do
    callers = Dir[Rails.root.join("app/**/*.{rb,erb}")].select { |f| code_of(f).match?(/\bVerification(\.|::)/) }
    expect(callers).not_to be_empty
    expect(callers.map { |f| relative(f) }.reject { |path| path.match?(VERIFICATION_CALLERS) }).to be_empty
  end
end
