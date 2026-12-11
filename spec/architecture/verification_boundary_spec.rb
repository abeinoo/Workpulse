require "rails_helper"

# Verification is Infrastructure (docs/architecture/otp_verification_architecture.md §3):
# it may use Messaging, never a domain model, OA's PhoneNumber or any domain service.
RSpec.describe "Verification boundary" do
  files = Dir[Rails.root.join("app/{services,models,jobs}/verification{.rb,/**/*.rb}")].sort
  forbidden = /\b(User|Business|Branch|PermissionRole|PhoneNumber|OrganizationAccess|Workforce|EmployeeDataRequest|RegistrationRequest|Users::|Employee[A-Z]\w*)\b/

  it "has files to check" do
    expect(files.size).to be >= 6
  end

  files.each do |file|
    relative = file.delete_prefix("#{Rails.root}/")
    code = File.readlines(file).reject { |line| line.strip.start_with?("#") }.join

    it "#{relative} references no domain constant" do
      expect(code.scan(forbidden).flatten).to be_empty
    end

    it "#{relative} never logs or prints" do
      expect(code).not_to match(/Rails\.logger|\blogger\.|\bputs\b|\bpp?\(/)
    end
  end

  it "passes only ids to its jobs" do
    code = File.read(Rails.root.join("app/services/verification.rb"))
    expect(code.scan(/perform_later\(([^)]*)\)/).flatten).to all(eq("challenge.id"))
  end
end
