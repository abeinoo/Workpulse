require "rails_helper"
load Rails.root.join("script/quality/route_inventory.rb").to_s # defines the module; runs only as the runner's script

# script/quality/route_inventory.rb — the UI/UX route baseline generator.
RSpec.describe QualityTools::RouteInventory do
  describe ".framework?" do
    it "excludes Rails, Active Storage, Action Mailbox, Turbo and Devise's own gem controllers" do
      %w[rails/health active_storage/blobs/redirect action_mailbox/ingresses turbo/native devise/passwords].each do |c|
        expect(described_class.framework?(c)).to be(true), c
      end
    end

    it "keeps the application's controllers, its Devise controllers included" do
      %w[users/sessions users/registrations admin/branches devices api/v1/punches].each do |c|
        expect(described_class.framework?(c)).to be(false), c
      end
    end
  end

  describe ".controller_auth (controller-level, not per action)" do
    it "reads pundit, custom or none from the controller source" do
      expect(described_class.controller_auth("def index; authorize Foo; end")).to eq("pundit")
      expect(described_class.controller_auth("scope = policy_scope(Foo)")).to eq("pundit")
      expect(described_class.controller_auth("before_action :authenticate_device!")).to eq("custom")
      expect(described_class.controller_auth("def show; end")).to eq("none")
    end
  end

  describe ".build over the real routes" do
    subject(:result) { described_class.build }

    let(:rows) { result[:rows] }

    it "lists app routes with the header's columns, sorted and unique" do
      expect(rows).not_to be_empty
      expect(rows).to all(have_attributes(size: described_class::HEADER.size))
      expect(rows).to eq(rows.uniq.sort)
      expect(described_class.csv(rows).lines.first.chomp).to eq(described_class::HEADER.join(","))
    end

    it "includes the application's Devise routes and no framework routes" do
      controllers = rows.map(&:second).uniq
      expect(controllers).to include("users/sessions", "users/registrations")
      expect(controllers.select { |c| described_class.framework?(c) }).to be_empty
    end

    it "has a controller file for every row, and every API route resolves (BUG-047 resolved)" do
      expect(rows.map(&:second).uniq).to all(satisfy { |c| Rails.root.join("app/controllers/#{c}_controller.rb").exist? })
      expect(result[:missing].grep(%r{\Aapi/})).to eq([])
    end
  end
end
