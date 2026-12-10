require "rails_helper"

# Api::AuthorizationEnforcement — the fail-closed Pundit safety net on
# Api::V1::BaseController, exercised through anonymous controllers.
RSpec.describe Api::AuthorizationEnforcement, type: :controller do
  include Devise::Test::ControllerHelpers

  # Spec-local policies so the net is tested without depending on any real
  # permission rule.
  allow_policy = Class.new do
    def initialize(_user, _record); end
    def index?  = true
    def create? = true
  end
  allow_scope = Class.new do
    def initialize(_user, scope) = (@scope = scope)
    def resolve = @scope.none
  end

  let(:user) { create(:user) }

  def body = JSON.parse(response.body)

  controller(Api::V1::BaseController) do
    # Legacy contract on purpose: the net applies to every staff API
    # controller, whatever contract it renders.
    def unchecked_read      = render_success({ secret: "leaked" })
    def unchecked_write     = render_success({ secret: "leaked" })
    def unchecked_not_found = render_not_found
    def unchecked_file      = send_data("a,b\n1,2", filename: "secret.csv", type: "text/csv")
    def exempt_read         = render_success({ ok: true })

    def scoped_read
      policy_scope(User, policy_scope_class: self.class.allow_scope)
      render_success({ ok: true })
    end

    def scoped_write
      policy_scope(User, policy_scope_class: self.class.allow_scope)
      render_success({ secret: "leaked" })
    end

    def authorized_read
      authorize(User, :index?, policy_class: self.class.allow_policy)
      render_success({ ok: true })
    end

    def authorized_write
      authorize(User, :create?, policy_class: self.class.allow_policy)
      render_success({ ok: true }, status: :created)
    end

    skip_api_authorization_check :exempt_read, reason: "spec: explicit exemption"
  end

  before do
    controller.class.define_singleton_method(:allow_policy) { allow_policy }
    controller.class.define_singleton_method(:allow_scope)  { allow_scope }

    path = controller.controller_path
    routes.draw do
      %w[unchecked_read unchecked_not_found unchecked_file exempt_read scoped_read authorized_read].each do |action|
        get action, to: "#{path}##{action}"
      end
      %w[unchecked_write scoped_write authorized_write].each do |action|
        post action, to: "#{path}##{action}"
      end
    end

    sign_in user
  end

  def expect_fail_closed
    expect(response.status).to eq(500)
    expect(body["success"]).to be(false)
    expect(body.dig("error", "code")).to eq("internal_error")
    expect(response.body).not_to include("leaked")
  end

  describe "a successful action that performed no authorization" do
    it "fails closed on a read and discards the rendered data" do
      get :unchecked_read
      expect_fail_closed
    end

    it "fails closed on a write" do
      post :unchecked_write
      expect_fail_closed
    end

    it "discards a file download and its attachment headers" do
      get :unchecked_file
      expect_fail_closed
      expect(response.headers["Content-Disposition"]).to be_nil
      expect(response.media_type).to eq("application/json")
    end

    it "reports the miss through Rails.error, naming the action" do
      reported = []
      allow(Rails.error).to receive(:report) { |exception, **| reported << exception }

      get :unchecked_read

      expect(reported.map(&:class)).to eq([ Api::AuthorizationEnforcement::AuthorizationNotVerified ])
      expect(reported.first.message).to include("#unchecked_read")
    end
  end

  describe "actions that went through Pundit" do
    it "passes a read covered by policy_scope" do
      get :scoped_read
      expect(response.status).to eq(200)
    end

    it "passes a read covered by authorize" do
      get :authorized_read
      expect(response.status).to eq(200)
    end

    it "passes a write covered by authorize" do
      post :authorized_write
      expect(response.status).to eq(201)
    end

    it "does not accept policy_scope alone for a write" do
      post :scoped_write
      expect_fail_closed
    end
  end

  it "passes an explicitly exempted action" do
    get :exempt_read
    expect(response.status).to eq(200)
    expect(body["data"]).to eq("ok" => true)
  end

  it "leaves error responses untouched (a 404 before authorize stays a 404)" do
    get :unchecked_not_found
    expect(response.status).to eq(404)
  end

  it "does not run when authentication halts the request" do
    sign_out user
    get :unchecked_read, format: :json
    expect(response.status).to eq(401)
  end

  describe ".skip_api_authorization_check" do
    let(:klass) { Class.new(Api::V1::BaseController) }

    it "requires a reason" do
      expect { klass.skip_api_authorization_check(:index, reason: " ") }.to raise_error(ArgumentError, /reason/)
    end

    it "requires at least one action" do
      expect { klass.skip_api_authorization_check(reason: "x") }.to raise_error(ArgumentError, /action/)
    end

    it "never leaks an exemption into the parent or sibling controllers" do
      klass.skip_api_authorization_check(:index, reason: "x")
      expect(Api::V1::BaseController.api_authorization_exemptions).to be_empty
      expect(Class.new(Api::V1::BaseController).api_authorization_exemptions).to be_empty
    end
  end
end
