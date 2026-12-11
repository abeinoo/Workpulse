require "rails_helper"

# Owner decision M4 (2026-12-11): starting the app never changes the schema.
# Migrations run only through the explicit bin/migrate step, and a production
# web server refuses to boot while migrations are pending.
RSpec.describe "Deployment: migrations are separated from web boot" do
  schema_changing = /db:(prepare|migrate|setup|schema:load|reset)|load_schema|create_table/

  it "the container entrypoint never runs a schema change" do
    code = File.readlines(Rails.root.join("bin/docker-entrypoint")).reject { |l| l.strip.start_with?("#") }.join
    expect(code).not_to match(schema_changing)
  end

  it "the image's default command only starts the server" do
    cmd = File.read(Rails.root.join("Dockerfile"))[/^CMD .*$/]
    expect(cmd).to eq('CMD ["./bin/thrust", "./bin/rails", "server"]')
  end

  it "docker compose never overrides the command or entrypoint with a migration" do
    compose = File.read(Rails.root.join("docker-compose.yml"))
    expect(compose).not_to match(schema_changing)
  end

  it "has an explicit, confirmed migration step" do
    script = File.read(Rails.root.join("bin/migrate"))
    expect(script).to include("bin/rails db:prepare", "--yes", "Type 'migrate' to continue")
    expect(File.executable?(Rails.root.join("bin/migrate"))).to be(true)
  end

  describe Deployment::PendingMigrationGuard do
    let(:context) { instance_double(ActiveRecord::MigrationContext, migrations: migrations, get_all_versions: applied) }
    let(:migrations) { [ 1, 2, 3 ].map { |v| instance_double(ActiveRecord::MigrationProxy, version: v) } }

    context "with pending migrations" do
      let(:applied) { [ 1 ] }

      it "refuses to start, naming only versions" do
        expect { described_class.check!(context) }
          .to raise_error(described_class::PendingMigrations, /2 pending database migration\(s\) \(2, 3\).*bin\/migrate/)
      end
    end

    context "with an up-to-date schema" do
      let(:applied) { [ 1, 2, 3 ] }

      it "starts" do
        expect { described_class.check!(context) }.not_to raise_error
      end
    end

    it "applies only to a production server process" do
      production = ActiveSupport::EnvironmentInquirer.new("production")
      expect(described_class.applies?(env: production, server: "constant")).to be(true)
      expect(described_class.applies?(env: production, server: nil)).to be(false)
      expect(described_class.applies?(env: ActiveSupport::EnvironmentInquirer.new("development"), server: "constant")).to be(false)
    end
  end
end
