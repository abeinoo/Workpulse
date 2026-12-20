require "rails_helper"
require "rake"

# messaging:smoke_test_email (docs/operations/resend_email_configuration.md §5).
RSpec.describe "messaging:smoke_test_email" do
  before(:all) { Rails.application.load_tasks unless Rake::Task.task_defined?("messaging:smoke_test_email") }

  let(:task) { Rake::Task["messaging:smoke_test_email"] }

  before do
    task.reenable
    channel = Messaging::Config.channel("email")
    allow(Messaging::Config).to receive(:channel).and_call_original
    allow(Messaging::Config).to receive(:channel).with("email").and_return(channel.with(sender: "no-reply@3asb.com"))
  end

  after do
    ENV.delete("CONFIRM")
    ActionMailer::Base.deliveries.clear
  end

  def run_task(recipient)
    output = StringIO.new
    errors = StringIO.new
    status = nil
    original_stdout = $stdout
    original_stderr = $stderr
    $stdout = output
    $stderr = errors
    begin
      task.invoke(recipient)
      status = 0
    rescue SystemExit => e
      status = e.status
    ensure
      $stdout = original_stdout
      $stderr = original_stderr
    end
    [ status, output.string + errors.string ]
  end

  it "refuses without CONFIRM=yes and sends nothing" do
    status, output = run_task("operator@example.com")
    expect(status).not_to eq(0)
    expect(output).to include("CONFIRM=yes")
    expect(ActionMailer::Base.deliveries).to be_empty
  end

  it "sends one message with CONFIRM=yes and prints acceptance without the recipient or content" do
    ENV["CONFIRM"] = "yes"
    status, output = run_task("operator@example.com")
    expect(status).to eq(0)
    expect(ActionMailer::Base.deliveries.size).to eq(1)
    expect(output).to match(/accepted by the SMTP server \(reference [A-Z0-9]{8}\)\. Not proof of delivery/)
    expect(output).not_to include("operator@example.com", "contains no code")
  end

  it "exits non-zero with a sanitized reason on refusal" do
    ENV["CONFIRM"] = "yes"
    status, output = run_task("not-an-email")
    expect(status).not_to eq(0)
    expect(output).to include("refused: invalid_recipient")
    expect(output).not_to include("not-an-email")
  end
end
