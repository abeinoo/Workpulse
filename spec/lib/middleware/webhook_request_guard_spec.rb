require "rails_helper"

RSpec.describe Middleware::WebhookRequestGuard do
  let(:limit) { described_class::MAX_BODY_BYTES }
  let(:reached) { [] }
  let(:middleware) { described_class.new(->(env) { reached << env; [ 200, {}, [ "app" ] ] }) }

  def call(path: "/webhooks/meta/whatsapp", method: "POST", length: "2", input: "{}")
    env = Rack::MockRequest.env_for("/", method: method, input: input).merge("PATH_INFO" => path)
    length.nil? ? env.delete("CONTENT_LENGTH") : env["CONTENT_LENGTH"] = length
    middleware.call(env)
  end

  it "uses the controller's limit: 256 KiB" do
    expect(limit).to eq(256 * 1024)
    expect(limit).to eq(Webhooks::MetaWhatsappController::MAX_BODY_BYTES)
  end

  it "passes a body of exactly the limit and refuses one byte more with an empty 413, unread" do
    expect(call(length: limit.to_s).first).to eq(200)

    input = instance_double(StringIO)
    env = Rack::MockRequest.env_for("/webhooks/meta/whatsapp", method: "POST")
    env.merge!("CONTENT_LENGTH" => (limit + 1).to_s, "rack.input" => input)
    status, headers, body = middleware.call(env)

    expect(status).to eq(413)
    expect(headers).to include("content-length" => "0")
    expect(body.to_a).to be_empty
    expect(reached.size).to eq(1) # only the first request reached the app
  end

  it "refuses a POST without a Content-Length (411) and a malformed Content-Length (400)" do
    expect(call(length: nil).first).to eq(411)
    expect(call(length: "12abc").first).to eq(400)
    expect(call(length: "-1").first).to eq(400)
    expect(reached).to be_empty
  end

  it "limits a GET body too, and lets a GET without a body through" do
    expect(call(method: "GET", length: (limit + 1).to_s).first).to eq(413)
    expect(call(method: "GET", length: nil, input: nil).first).to eq(200)
  end

  it "stops Rails from parsing the body of an accepted request" do
    call(input: '{"entry":[1]}', length: "13")
    expect(reached.sole["action_dispatch.request.request_parameters"]).to eq({})
    expect(ActionDispatch::Request.new(reached.sole).request_parameters).to eq({})
  end

  it "matches the path the way the router does (repeated and trailing slashes)" do
    %w[//webhooks/meta/whatsapp /webhooks//meta/whatsapp/ /webhooks/meta/whatsapp/].each do |path|
      expect(call(path: path, length: (limit + 1).to_s).first).to eq(413), path
    end
  end

  it "leaves every other path alone, including large uploads elsewhere" do
    expect(call(path: "/api/v1/me", length: (limit * 10).to_s).first).to eq(200)
    expect(call(path: "/webhooks/meta/whatsapp-other", length: (limit + 1).to_s).first).to eq(200)
    expect(reached.map { |env| env.key?("action_dispatch.request.request_parameters") }).to all(be(false))
  end

  it "runs right after the parameter filter, before any middleware that can read the body" do
    classes = Rails.application.middleware.map(&:klass)
    expect(classes.first(2)).to eq([ Middleware::WebhookParameterFilter, described_class ])
    expect(classes.index(described_class)).to be < classes.index(Rack::MethodOverride)
  end
end
