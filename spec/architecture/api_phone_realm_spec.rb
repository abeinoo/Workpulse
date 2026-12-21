require "rails_helper"

# Api::PhoneCookieRealm classifies every API action: public (the phone cookie
# is ignored) or authenticated (it decides the caller).
RSpec.describe "API phone cookie realm" do
  let(:staff_actions) do
    Rails.application.routes.routes.filter_map do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      next unless controller&.start_with?("api/") && action

      klass = "#{controller.camelize}Controller".constantize
      [ klass, controller.delete_prefix("api/v1/"), action ] if klass < Api::V1::BaseController
    end.uniq
  end

  # Whether the action runs without authenticate_user! (skip_before_action, with or without only:).
  def skips_authentication?(klass, action)
    callbacks = klass._process_action_callbacks.select { |c| c.kind == :before && c.filter == :authenticate_user! }
    controller = klass.new.tap { |instance| instance.action_name = action }
    callbacks.none? do |callback|
      callback.instance_variable_get(:@unless).none? { |condition| condition.respond_to?(:match?) && condition.match?(controller) }
    end
  end

  it "lists exactly the actions that skip authenticate_user!, plus the cookie logout" do
    skipping = staff_actions.filter_map { |klass, controller, action| "#{controller}##{action}" if skips_authentication?(klass, action) }
    listed = Api::PhoneCookieRealm::PUBLIC_ACTIONS.flat_map { |controller, actions| actions.map { |a| "#{controller}##{a}" } }

    expect(listed).to match_array(skipping | [ "sessions#destroy" ])
  end

  it "answers current_user and authenticate_user! before Devise and Api::ErrorHandling" do
    ancestors = Api::V1::BaseController.ancestors
    expect(ancestors.index(Api::PhoneCookieRealm)).to be < ancestors.index(Api::ErrorHandling)
    expect(ancestors.index(Api::PhoneCookieRealm)).to be < ancestors.index(Devise::Controllers::Helpers)
  end

  it "is named nowhere outside the realm: no HTML controller, view or helper reads the cookie" do
    readers = Dir[Rails.root.join("{app,lib,config}/**/*.{rb,erb,js}")].select { |path| File.read(path).include?("wp_phone_session") }
    expect(readers.map { |path| path.delete_prefix("#{Rails.root}/") }).to eq([ "app/controllers/concerns/api/phone_cookie_realm.rb" ])
  end
end
