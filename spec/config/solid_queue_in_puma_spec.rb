require "spec_helper"
require "puma"
require "puma/configuration"
require_relative "../../config/solid_queue_in_puma"

# SOLID_QUEUE_IN_PUMA is an explicit opt-in (config/solid_queue_in_puma.rb):
# before, any value — even "" or "false" — started the in-Puma Solid Queue
# worker, because config/puma.rb only checked that the variable was present.
#
# No Rails and no database: the predicate is plain Ruby, and the integration
# examples load the real config/puma.rb into a fresh Puma::Configuration.
RSpec.describe SolidQueueInPuma do
  describe ".enabled?" do
    it "is off when the variable is missing" do
      expect(described_class.enabled?({})).to be(false)
    end

    [ "", "   ", "\t\n", "false", "FALSE", "False", "0", "1", "yes", "no", "on", "truthy", "true1", "t r u e" ].each do |value|
      it "is off for #{value.inspect}" do
        expect(described_class.enabled?("SOLID_QUEUE_IN_PUMA" => value)).to be(false)
      end
    end

    [ "true", "TRUE", "True", " true ", "\ttrue\n" ].each do |value|
      it "is on for #{value.inspect}" do
        expect(described_class.enabled?("SOLID_QUEUE_IN_PUMA" => value)).to be(true)
      end
    end

    it "reads ENV by default" do
      original = ENV.fetch("SOLID_QUEUE_IN_PUMA", nil)
      ENV["SOLID_QUEUE_IN_PUMA"] = "true"
      expect(described_class.enabled?).to be(true)
    ensure
      original.nil? ? ENV.delete("SOLID_QUEUE_IN_PUMA") : ENV["SOLID_QUEUE_IN_PUMA"] = original
    end
  end

  describe "config/puma.rb" do
    let(:puma_config) { File.expand_path("../../config/puma.rb", __dir__) }

    # Each example sets SOLID_QUEUE_IN_PUMA (or removes it) and restores the
    # previous value afterwards, so examples never leak into one another.
    around do |example|
      original = ENV.fetch("SOLID_QUEUE_IN_PUMA", nil)
      example.run
    ensure
      original.nil? ? ENV.delete("SOLID_QUEUE_IN_PUMA") : ENV["SOLID_QUEUE_IN_PUMA"] = original
    end

    # The plugin classes config/puma.rb loaded, read from a fresh
    # Puma::Configuration. Puma 8.0.4 exposes no public reader for the loaded
    # plugins, so this reads PluginLoader's @instances — the one place Puma
    # records them — and compares their classes with Puma's own registry
    # (Puma::Plugins.find), never with names or source text.
    def loaded_plugins(value)
      value.nil? ? ENV.delete("SOLID_QUEUE_IN_PUMA") : ENV["SOLID_QUEUE_IN_PUMA"] = value
      config = Puma::Configuration.new(config_files: [ puma_config ])
      config.load
      config.plugins.instance_variable_get(:@instances).map(&:class)
    end

    let(:solid_queue) { Puma::Plugins.find("solid_queue") }
    let(:tmp_restart) { Puma::Plugins.find("tmp_restart") }

    [ nil, "", "false", "1" ].each do |value|
      it "does not start the Solid Queue worker for #{value.inspect}, and keeps tmp_restart" do
        plugins = loaded_plugins(value)
        expect(plugins).not_to include(solid_queue)
        expect(plugins).to include(tmp_restart)
      end
    end

    it "starts the Solid Queue worker for an explicit true, and keeps tmp_restart" do
      plugins = loaded_plugins("true")
      expect(plugins).to include(solid_queue, tmp_restart)
    end

    it "does not carry the setting from one configuration to the next" do
      expect(loaded_plugins("true")).to include(solid_queue)
      expect(loaded_plugins(nil)).not_to include(solid_queue)
    end
  end
end
