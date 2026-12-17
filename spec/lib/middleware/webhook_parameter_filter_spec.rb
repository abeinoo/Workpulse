require "rails_helper"

RSpec.describe Middleware::WebhookParameterFilter do
  let(:seen) { {} }
  let(:middleware) { described_class.new(->(env) { seen[:filter] = env["action_dispatch.parameter_filter"]; [ 200, {}, [] ] }) }

  it "hides every parameter value on /webhooks/ paths" do
    middleware.call("PATH_INFO" => "/webhooks/meta/whatsapp", "action_dispatch.parameter_filter" => [ :password ])
    filter = ActiveSupport::ParameterFilter.new(seen[:filter])
    expect(filter.filter("hub.verify_token" => "t", "entry" => [ { "id" => "1" } ])).to eq(
      "hub.verify_token" => "[FILTERED]", "entry" => "[FILTERED]"
    )
  end

  it "leaves the application's filter unchanged everywhere else" do
    middleware.call("PATH_INFO" => "/api/v1/me", "action_dispatch.parameter_filter" => [ :password ])
    expect(seen[:filter]).to eq([ :password ])
  end

  it "runs before every other middleware" do
    expect(Rails.application.middleware.first.klass).to eq(described_class)
  end
end
