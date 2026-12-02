require "rails_helper"
require "rake"

# inventory:warehouse_classification_plan — rollout step 1, read-only.
RSpec.describe "inventory:warehouse_classification_plan" do
  before(:all) { Rails.application.load_tasks unless Rake::Task.task_defined?("inventory:warehouse_classification_plan") }

  let(:task)       { Rake::Task["inventory:warehouse_classification_plan"] }
  let!(:business)  { create(:business) }
  let!(:owner)     { create(:user, :owner, business: business) }
  let!(:laundry)   { create(:branch, business: business, name: "Wash", branch_type: "laundry") }
  let!(:site)      { business.warehouses.create!(name: "Wash store") }

  before { task.reenable }

  def run(env)
    stub_const("ENV", ENV.to_h.merge(env.transform_values(&:to_s)))
    output = StringIO.new
    allow($stdout).to receive(:puts) { |*lines| output.puts(*lines) }
    task.invoke
    output.string
  end

  it "prints each unclassified warehouse with its candidate branches and writes nothing" do
    output = nil
    expect { output = run("ACTOR_ID" => owner.id) }.not_to change { [ Warehouse.count, AuditLog.count, site.reload.kind ] }

    expect(output).to include("SINGLE_CANDIDATE", "warehouse=#{site.id}", "candidate branch=#{laundry.id}", "NOTHING WAS WRITTEN.")
  end

  it "says so when nothing is left to classify" do
    site.update!(kind: "central")
    expect(run("ACTOR_ID" => owner.id)).to include("none — every warehouse is classified")
  end
end
