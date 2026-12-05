require "rails_helper"
require Rails.root.join("lib/development/stale_boot_guard").to_s

# A server booted before an initializer existed never runs it: a code reload
# does not re-run boot code. The guard (development only) stops with a precise
# "restart" instead of letting a contract raise NotRegistered.
RSpec.describe Development::StaleBootGuard do
  let(:root) { Pathname(Dir.mktmpdir("stale-boot")) }
  let(:app)  { ->(_env) { [ 200, {}, [ "ok" ] ] } }

  def write(path, body = "# boot code\n", mtime: Time.current - 60)
    file = root.join(path)
    FileUtils.mkdir_p(file.dirname)
    File.write(file, body)
    File.utime(mtime.to_time, mtime.to_time, file)
  end

  before do
    write("config/application.rb")
    write("config/environments/development.rb")
    write("config/initializers/organization_access_branch_provisioning.rb")
  end

  after { FileUtils.remove_entry(root) }

  let(:guard) { described_class.new(app, root: root) }

  it "passes requests through while boot code is as it was at boot" do
    expect(guard.call({})).to eq([ 200, {}, [ "ok" ] ])
    write("app/services/anything.rb") # reloadable code is not boot code
    expect(guard.call({}).first).to eq(200)
  end

  it "stops with a restart instruction naming an initializer added after boot (the NotRegistered incident)" do
    guard
    write("config/initializers/organization_access_location_warehouse.rb", mtime: Time.current)

    expect { guard.call({}) }.to raise_error(described_class::RestartRequired,
                                             %r{config/initializers/organization_access_location_warehouse\.rb.*Restart the server})
  end

  it "stops when an initializer, environment or application file changes or disappears" do
    guard
    write("config/environments/development.rb", "# changed\n", mtime: Time.current)
    File.delete(root.join("config/initializers/organization_access_branch_provisioning.rb"))

    expect(guard.changed_since_boot).to eq(%w[config/environments/development.rb
                                              config/initializers/organization_access_branch_provisioning.rb])
    expect { guard.call({}) }.to raise_error(described_class::RestartRequired)
  end

  it "keeps stopping until the process is restarted" do
    guard
    write("config/initializers/new_contract.rb", mtime: Time.current)
    2.times { expect { guard.call({}) }.to raise_error(described_class::RestartRequired) }
  end

  it "offers a Restart the server action that asks Puma (tmp_restart) to restart" do
    allow(Rails).to receive(:root).and_return(root)
    FileUtils.mkdir_p(root.join("tmp"))

    expect(ActiveSupport::ActionableError.actions(described_class::RestartRequired)).to have_key("Restart the server")
    ActiveSupport::ActionableError.dispatch(described_class::RestartRequired, "Restart the server")

    expect(root.join("tmp/restart.txt")).to exist
  end

  it "is installed in development, ahead of the request handling" do
    source = File.read(Rails.root.join("config/environments/development.rb"))
    expect(source).to include("config.middleware.insert_after ActionDispatch::Callbacks, Development::StaleBootGuard")
    expect(File.read(Rails.root.join("config/environments/production.rb"))).not_to include("StaleBootGuard")
    expect(File.read(Rails.root.join("config/puma.rb"))).to match(/^plugin :tmp_restart$/)
  end
end
