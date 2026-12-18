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

  it "also covers the path variants the router accepts (repeated and trailing slashes)" do
    %w[//webhooks/meta/whatsapp /webhooks//meta/whatsapp/ /webhooks/meta/whatsapp/].each do |path|
      middleware.call("PATH_INFO" => path, "action_dispatch.parameter_filter" => [ :password ])
      expect(seen[:filter]).to eq(described_class::FILTER_EVERYTHING), path
    end
  end

  it "leaves the application's filter unchanged everywhere else" do
    [ "/api/v1/me", "/webhooksx/meta", "/" ].each do |path|
      middleware.call("PATH_INFO" => path, "action_dispatch.parameter_filter" => [ :password ])
      expect(seen[:filter]).to eq([ :password ]), path
    end
  end

  it "runs before every other middleware" do
    expect(Rails.application.middleware.first.klass).to eq(described_class)
  end
end
