require "rails_helper"

# OTP boundaries (docs/architecture/otp_verification_architecture.md §3):
# * only Verification itself touches its internals (Challenge, Codes, jobs) —
#   everyone else uses the public Verification API;
# * the Organization & Access identity workflows reach Workforce only through
#   the OA-defined RegistrationProfile contract;
# * platform administration (future `platform` domain) never uses Verification.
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

  it "keeps platform administration off the business OTP engine" do
    platform = Dir[Rails.root.join("app/**/platform{,_admin}/**/*.{rb,erb}")]
    offenders = platform.select { |f| code_of(f).match?(/\bVerification\b|OrganizationAccess::Identity/) }
    expect(offenders.map { |f| relative(f) }).to be_empty
  end
end
