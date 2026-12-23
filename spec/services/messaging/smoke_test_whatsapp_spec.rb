require "rails_helper"
require "rake"

# Messaging::SmokeTest.whatsapp and messaging:smoke_test_whatsapp
# (docs/operations/whatsapp_otp_activation.md §6). Meta is replaced at the
# transport; every credential is a per-run placeholder.
RSpec.describe "WhatsApp smoke test" do
  let(:adapter)  { Messaging::Adapters::MetaWhatsapp }
  let(:requests) { [] }
  let(:accepted) do
    ->(request) { requests << request; adapter::HttpResponse.new(code: 200, body: JSON.generate("messages" => [ { "id" => "wamid.SMOKE1" } ])) }
  end

  before { stub_meta_sending_configuration }

  def in_production(&) = allow(adapter).to(receive(:network_allowed?).and_return(true)).then { adapter.with_transport(accepted, &) }

  describe "Messaging::SmokeTest.whatsapp" do
    it "sends one approved template with a random code, writing no row and leaving the breaker alone" do
      outcome = nil
      expect { in_production { outcome = Messaging::SmokeTest.whatsapp(destination: "+201012345678", locale: "ar") } }
        .not_to change { [ Messaging::Delivery.count, Messaging::ChannelState.count, Verification::Challenge.count ] }

      expect(outcome).to have_attributes(status: :accepted, reference: "wamid.SMOKE1", error_code: nil)
      payload = JSON.parse(requests.sole.body)
      expect(payload).to include("to" => "201012345678")
      expect(payload.dig("template", "language", "code")).to eq("ar")
      code = payload.dig("template", "components", 0, "parameters", 0, "text")
      expect(code).to match(/\A\d{6}\z/)
      expect(outcome.to_h.values.join(" ")).not_to include(code)
    end

    it "works while the whatsapp channel is still disabled (the check before switching it on)" do
      expect(Messaging::Config.channel("whatsapp").adapter_name).not_to eq("meta_whatsapp")
      in_production { expect(Messaging::SmokeTest.whatsapp(destination: "+201012345678")).to be_accepted }
    end

    it "refuses outside production, without configuration, a non-canonical or invalid number and an unknown locale" do
      expect(Messaging::SmokeTest.whatsapp(destination: "+201012345678").error_code).to eq("not_production")

      in_production do
        expect(Messaging::SmokeTest.whatsapp(destination: "01012345678").error_code).to eq("invalid_destination")
        expect(Messaging::SmokeTest.whatsapp(destination: "+2001012345678").error_code).to eq("invalid_destination")
        expect(Messaging::SmokeTest.whatsapp(destination: "+20101234567").error_code).to eq("invalid_destination")
        expect(Messaging::SmokeTest.whatsapp(destination: "+201012345678", locale: "fr").error_code).to eq("invalid_locale")
        stub_meta_credentials
        expect(Messaging::SmokeTest.whatsapp(destination: "+201012345678").error_code).to eq("not_configured")
      end
      expect(requests).to be_empty
    end

    it "reports Meta's numeric error code only" do
      rejected = ->(_) { adapter::HttpResponse.new(code: 400, body: JSON.generate("error" => { "code" => 131_026, "message" => "+201012345678" })) }
      allow(adapter).to receive(:network_allowed?).and_return(true)
      outcome = adapter.with_transport(rejected) { Messaging::SmokeTest.whatsapp(destination: "+201012345678") }

      expect(outcome).to have_attributes(status: :failed, error_code: "meta:131026", reference: nil)
    end
  end

  describe "rake messaging:smoke_test_whatsapp" do
    before(:all) { Rails.application.load_tasks unless Rake::Task.task_defined?("messaging:smoke_test_whatsapp") }

    let(:task) { Rake::Task["messaging:smoke_test_whatsapp"] }

    before { task.reenable }
    after { ENV.delete("CONFIRM") }

    def run_task(*args)
      out = StringIO.new
      original = [ $stdout, $stderr ]
      $stdout = $stderr = out
      status = begin
        task.invoke(*args)
        0
      rescue SystemExit => e
        e.status
      ensure
        $stdout, $stderr = original
      end
      [ status, out.string ]
    end

    it "refuses without CONFIRM=yes and sends nothing" do
      status, output = in_production { run_task("+201012345678") }

      expect(status).not_to eq(0)
      expect(output).to include("CONFIRM=yes")
      expect(requests).to be_empty
    end

    it "prints Meta's acceptance and message id, never the number or the code" do
      ENV["CONFIRM"] = "yes"
      status, output = in_production { run_task("+201012345678", "en") }

      expect(status).to eq(0)
      expect(output).to include("accepted by Meta", "wamid.SMOKE1")
      code = JSON.parse(requests.sole.body).dig("template", "components", 0, "parameters", 0, "text")
      expect(output).not_to include("201012345678", code, MetaWhatsappHelpers::META_TEST_ACCESS_TOKEN)
    end
  end
end
