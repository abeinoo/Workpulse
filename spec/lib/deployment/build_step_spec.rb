require "rails_helper"
require "open3"
require "rake"

# The image build's asset step boots the app without runtime secrets; only that
# step skips the runtime readiness guards (Deployment::BuildStep).
RSpec.describe Deployment::BuildStep do
  let(:dummy) { { "SECRET_KEY_BASE_DUMMY" => "1" } }

  describe ".asset_precompile?" do
    it "is true only for SECRET_KEY_BASE_DUMMY together with asset tasks alone" do
      expect(described_class.asset_precompile?(env: dummy, tasks: %w[assets:precompile])).to be(true)
      expect(described_class.asset_precompile?(env: dummy, tasks: %w[assets:clean assets:precompile])).to be(true)
    end

    it "is false without SECRET_KEY_BASE_DUMMY, even for assets:precompile" do
      expect(described_class.asset_precompile?(env: {}, tasks: %w[assets:precompile])).to be(false)
      expect(described_class.asset_precompile?(env: { "SECRET_KEY_BASE_DUMMY" => "" }, tasks: %w[assets:precompile])).to be(false)
    end

    it "is false for a server, console, runner or job process (no Rake task), even with SECRET_KEY_BASE_DUMMY" do
      expect(described_class.asset_precompile?(env: dummy, tasks: [])).to be(false)
    end

    it "is false for any other task, alone or next to an asset task" do
      expect(described_class.asset_precompile?(env: dummy, tasks: %w[db:migrate])).to be(false)
      expect(described_class.asset_precompile?(env: dummy, tasks: %w[assets:precompile db:migrate])).to be(false)
      expect(described_class.asset_precompile?(env: dummy, tasks: %w[assets:reveal])).to be(false)
    end

    it "reads the running Rake command's top-level tasks" do
      allow(Rake.application).to receive(:top_level_tasks).and_return(%w[assets:precompile])
      expect(described_class.top_level_tasks).to eq(%w[assets:precompile])
    end
  end

  it "matches the Dockerfile's asset step exactly" do
    expect(Rails.root.join("Dockerfile").read).to include("RUN SECRET_KEY_BASE_DUMMY=1 ./bin/rails assets:precompile")
  end

  # Boots the real production application in a subprocess exactly as
  # `bin/rails <tasks>` does in the image build (no master key, no database, no
  # runtime secrets): Rake parses the tasks, loads the Rakefile and runs the
  # `environment` prerequisite — then stops, so nothing is compiled and no
  # public/assets is written.
  describe "production boot without runtime secrets" do
    let(:secret_variables) do
      %w[
        RAILS_MASTER_KEY SECRET_KEY_BASE DATABASE_URL RESEND_API_KEY RESEND_FROM_EMAIL
        ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY
        ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT DEVELOPMENT_EMAIL_DELIVERY
      ]
    end

    def boot(tasks)
      env = secret_variables.index_with(nil).merge("RAILS_ENV" => "production", "SECRET_KEY_BASE_DUMMY" => "1")
      script = <<~RUBY
        require "rake"
        begin
          Rake.application.init("rails", ARGV)
          Rake.application.load_rakefile
          Rake::Task["environment"].invoke
          puts "BOOTED"
        rescue StandardError, SystemExit => e
          puts "REFUSED \#{e.class}"
        end
      RUBY
      output, = Open3.capture2e(env, RbConfig.ruby, "-e", script, *tasks, chdir: Rails.root.to_s)
      output.lines.map(&:strip).grep(/\A(BOOTED|REFUSED)/).last
    end

    it "boots for the image build's assets:precompile" do
      expect(boot(%w[assets:precompile])).to eq("BOOTED")
    end

    # Without SECRET_KEY_BASE_DUMMY config/environment.rb already stops a boot
    # that has no RAILS_MASTER_KEY, before any guard; that case is covered by
    # .asset_precompile? above.
    it "still refuses any other task under SECRET_KEY_BASE_DUMMY" do
      expect(boot(%w[db:version])).to eq("REFUSED Deployment::EmailReadinessGuard::NotReady")
    end
  end
end
