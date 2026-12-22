require "rails_helper"

# The test-only code outbox (docs/architecture/phone_otp_sign_in.md §14, D5, Q6).
RSpec.describe "End-to-end test profile" do
  let(:outbox) { Deployment::E2eOutbox }
  let(:path) { Pathname(Dir.mktmpdir).join("e2e/otp-outbox.jsonl") }

  before { allow(outbox).to receive(:path).and_return(path) }
  after { FileUtils.rm_rf(path.dirname.dirname) }

  def append = outbox.append(channel: "sms", destination: "+201012345678", code: "123456")
  def profile_on = allow(Deployment::E2eProfile).to receive(:active?).and_return(true)

  it "needs both the test environment and the variable" do
    profile = Deployment::E2eProfile
    expect(profile.active?(env: "test", flag: "1")).to be(true)
    [ [ "test", nil ], [ "test", "0" ], [ "development", "1" ], [ "production", "1" ] ].each do |env, flag|
      expect(profile.active?(env: env, flag: flag)).to be(false)
    end
    expect(profile.active?).to be(false) # this run
  end

  it "refuses any other database" do
    expect { Deployment::E2eProfile.check! }.to raise_error(Deployment::E2eProfile::WrongDatabase)
    expect { Deployment::E2eProfile.check!(database: "work_pulse_development") }.to raise_error(Deployment::E2eProfile::WrongDatabase)
    expect { Deployment::E2eProfile.check!(database: "work_pulse_3asb_e2e") }.not_to raise_error
  end

  it "writes nothing without the profile, or outside the test environment" do
    append
    expect(path).not_to exist
    profile_on
    allow(Rails).to receive(:env).and_return("production".inquiry)
    outbox.reset!
    append
    expect(path).not_to exist
  end

  it "keeps the codes in a private file that starts empty" do
    profile_on
    outbox.reset!
    append
    expect(path.stat.mode & 0o777).to eq(0o600)
    expect(JSON.parse(path.read)).to include("channel" => "sms", "destination" => "+201012345678", "code" => "123456")
    outbox.reset!
    expect(path.read).to eq("")

    path.chmod(0o644)
    expect { append }.to raise_error(outbox::Unsafe)
    expect(path.read).to eq("")
  end

  it "does not follow a link" do
    profile_on
    FileUtils.mkdir_p(path.dirname)
    File.symlink(path.dirname.join("elsewhere"), path)
    expect { append }.to raise_error(Errno::ELOOP)
  end

  it "keeps the real file out of Git" do
    allow(outbox).to receive(:path).and_call_original
    expect(system("git", "-C", Rails.root.to_s, "check-ignore", "-q", outbox.path.to_s)).to be(true)
  end
end
