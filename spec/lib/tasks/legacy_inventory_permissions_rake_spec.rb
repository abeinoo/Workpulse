require "rails_helper"
require "rake"

# The data step for the retired view_inventory / manage_product_availability
# (2026-11-29) never runs by accident: the grant task refuses without the
# confirmation word and an explicit role list, and changes nothing; the
# report changes nothing.
RSpec.describe "organization_access:legacy_inventory_permissions" do
  before(:all) { Rails.application.load_tasks unless Rake::Task.task_defined?("organization_access:legacy_inventory_permissions:grant") }

  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main", kind: "central") }
  # Saved before the retirement: the retired key written to the columns.
  let!(:role) do
    inventory_role!(business, name: "Keepers", permissions: %w[view_products], warehouses: [ main ]).tap do |r|
      r.update_columns(permissions: r.permissions + %w[view_inventory],
                       permission_scopes: r.permission_scopes.merge("view_inventory" => "branch_warehouse"))
    end
  end

  def run(name, env = {})
    task = Rake::Task["organization_access:legacy_inventory_permissions:#{name}"]
    task.reenable
    with_env(env) { task.invoke }
  end

  def with_env(env)
    previous = env.keys.to_h { [ _1, ENV[_1] ] }
    env.each { ENV[_1] = _2 }
    yield
  ensure
    previous.each { ENV[_1] = _2 }
  end

  it "offers no migrate task any more — only report and grant" do
    expect(Rake::Task.task_defined?("organization_access:legacy_inventory_permissions:migrate")).to be(false)
    expect(Rake::Task.task_defined?("organization_access:legacy_inventory_permissions:report")).to be(true)
  end

  it "refuses to grant without CONFIRM, and without ROLE_IDS, changing nothing" do
    expect { run(:grant, "CONFIRM" => nil, "ROLE_IDS" => role.id.to_s) }.to raise_error(SystemExit).and output.to_stderr
    expect { run(:grant, "CONFIRM" => "GRANT_LEGACY_INVENTORY_REPLACEMENTS", "ROLE_IDS" => nil) }.to raise_error(SystemExit).and output.to_stderr
    expect(role.reload.permissions).to eq(%w[view_products view_inventory])
  end

  it "reports without changing anything" do
    expect { run(:report, "BUSINESS_IDS" => business.id.to_s) }.to output(/role #{role.id} \(Keepers\)/).to_stdout
    expect(role.reload.permissions).to eq(%w[view_products view_inventory])
  end
end
