require "rails_helper"

# Register for the API authorization safety net (Api::AuthorizationEnforcement).
#
# * Every routed /api action runs behind a known authentication realm: the
#   staff realm (Api::V1::BaseController → Devise + Pundit + the safety net) or
#   the device realm (Api::V1::BiometricBaseController → device token).
# * The actions exempted from the Pundit check are pinned here with their
#   reason. Adding, removing or rewording an exemption is a reviewed change:
#   update this list in the same commit.
# * The net cannot be switched off from inside an API controller.
RSpec.describe "API authorization enforcement register" do
  let(:expected_exemptions) do
    {
      "api/v1/auth/sessions#destroy"     => "self-service: lists or revokes current_user's own API sessions only",
      "api/v1/auth/sessions#destroy_all" => "self-service: lists or revokes current_user's own API sessions only",
      "api/v1/auth/sessions#index"       => "self-service: lists or revokes current_user's own API sessions only",
      "api/v1/auth/csrf_tokens#show"     => "authentication flow: returns the caller's own session CSRF token; no record access",
      "api/v1/auth/tokens#create"        => "authentication flow: issues, rotates or ends the caller's own API session; no record access",
      "api/v1/auth/tokens#destroy"       => "authentication flow: issues, rotates or ends the caller's own API session; no record access",
      "api/v1/auth/tokens#refresh"       => "authentication flow: issues, rotates or ends the caller's own API session; no record access",
      "api/v1/auth/email_otps#create"         => "authentication flow: anonymous email one-time-code sign-in; no record access before the proof",
      "api/v1/auth/email_otps#resend"         => "authentication flow: anonymous email one-time-code sign-in; no record access before the proof",
      "api/v1/auth/email_otps#create_session" => "authentication flow: anonymous email one-time-code sign-in; no record access before the proof",
      "api/v1/auth/email_otps#create_tokens"  => "authentication flow: anonymous email one-time-code sign-in; no record access before the proof",
      "api/v1/auth/phone_otps#create"          => "authentication flow: anonymous phone one-time-code sign-in; no record access before the proof",
      "api/v1/auth/phone_otps#resend"          => "authentication flow: anonymous phone one-time-code sign-in; no record access before the proof",
      "api/v1/auth/phone_otps#create_session"  => "authentication flow: anonymous phone one-time-code sign-in; no record access before the proof",
      "api/v1/auth/phone_otps#create_tokens"   => "authentication flow: anonymous phone one-time-code sign-in; no record access before the proof",
      "api/v1/auth/phone_otps#csrf"            => "self-service: the caller's own phone session only",
      "api/v1/auth/phone_otps#destroy_session" => "self-service: the caller's own phone session only",
      "api/v1/auth/google_nonces#create"   => "authentication flow: issues a single-use Google Sign-In nonce; no record access",
      "api/v1/auth/google_sessions#create" => "authentication flow: signs the caller in with a verified Google ID token; no record access",
      "api/v1/auth/google_tokens#create"   => "authentication flow: issues the caller's own API session from a verified Google ID token; no record access",
      "api/v1/me/external_identities#index"   => "self-service: lists, links or unlinks current_user's own Google sign-in (password re-entry)",
      "api/v1/me/external_identities#create"  => "self-service: lists, links or unlinks current_user's own Google sign-in (password re-entry)",
      "api/v1/me/external_identities#destroy" => "self-service: lists, links or unlinks current_user's own Google sign-in (password re-entry)",
      "api/v1/auth/activations#create" => "retired authentication flow: answers 404 without reading the request; no record access",
      "api/v1/auth/activations#resend" => "retired authentication flow: answers 404 without reading the request; no record access",
      "api/v1/auth/activations#status" => "retired authentication flow: answers 404 without reading the request; no record access",
      "api/v1/auth/activations#verify" => "retired authentication flow: answers 404 without reading the request; no record access",
      "api/v1/auth/activations#complete" => "retired authentication flow: answers 404 without reading the request; no record access",
      "api/v1/auth/invitations#open" => "authentication flow: account invitation activation; the invitation token and a proven stored contact decide, no record access",
      "api/v1/auth/invitations#start_email_code" => "authentication flow: account invitation activation; the invitation token and a proven stored contact decide, no record access",
      "api/v1/auth/invitations#resend_email_code" => "authentication flow: account invitation activation; the invitation token and a proven stored contact decide, no record access",
      "api/v1/auth/invitations#verify_email_code" => "authentication flow: account invitation activation; the invitation token and a proven stored contact decide, no record access",
      "api/v1/auth/invitations#verify_google" => "authentication flow: account invitation activation; the invitation token and a proven stored contact decide, no record access",
      "api/v1/auth/invitations#activate" => "authentication flow: account invitation activation; the invitation token and a proven stored contact decide, no record access",
      "api/v1/business_directory#index" => "public business directory: approved public business fields only, no record access",
      "api/v1/business_directory#logo" => "public business directory: approved public business fields only, no record access",
      "api/v1/business_join_requests#validate" => "public self-service join request: anonymous submission for administrator review; no record access",
      "api/v1/business_join_requests#submit" => "public self-service join request: anonymous submission for administrator review; no record access",
      "api/v1/business_join_requests#create" => "public self-service join request: anonymous submission for administrator review; no record access",
      "api/v1/business_join_requests#resend" => "public self-service join request: anonymous submission for administrator review; no record access",
      "api/v1/business_join_requests#status" => "public self-service join request: anonymous submission for administrator review; no record access",
      "api/v1/business_join_requests#verify" => "public self-service join request: anonymous submission for administrator review; no record access",
      "api/v1/attendance#check_in"     => "self-service: acts only on current_user's own attendance; branch from their own current shift assignment",
      "api/v1/attendance#check_out"    => "self-service: acts only on current_user's own attendance; branch from their own current shift assignment",
      "api/v1/attendance#today"        => "self-service: acts only on current_user's own attendance; branch from their own current shift assignment",
      "api/v1/me/contact_changes#create"  => "self-service: changes current_user's own login contact only (password + one-time code)",
      "api/v1/me/contact_changes#resend"  => "self-service: changes current_user's own login contact only (password + one-time code)",
      "api/v1/me/contact_changes#status"  => "self-service: changes current_user's own login contact only (password + one-time code)",
      "api/v1/me#show" => "self-service: returns only current_user's own context and permissions",
      "api/v1/me/contact_changes#confirm" => "self-service: changes current_user's own login contact only (password + one-time code)",
      "api/v1/me/contact_verifications#create"  => "self-service: verifies current_user's own stored contact only; no record access",
      "api/v1/me/contact_verifications#resend"  => "self-service: verifies current_user's own stored contact only; no record access",
      "api/v1/me/contact_verifications#status"  => "self-service: verifies current_user's own stored contact only; no record access",
      "api/v1/me/contact_verifications#confirm" => "self-service: verifies current_user's own stored contact only; no record access",
      "api/v1/registration_links#resolve"     => "public self-registration: resolves a link capability to its business display name only",
      "api/v1/registration_requests#create"   => "public self-registration: anonymous submission through a link capability; no record access",
      "api/v1/registration_requests#resend"   => "public self-registration: anonymous submission through a link capability; no record access",
      "api/v1/registration_requests#status"   => "public self-registration: anonymous submission through a link capability; no record access",
      "api/v1/registration_requests#verify"   => "public self-registration: anonymous submission through a link capability; no record access",
      "api/v1/sessions#create"         => "authentication flow: signs the caller's own session in or out; no record access",
      "api/v1/sessions#destroy"        => "authentication flow: signs the caller's own session in or out; no record access"
    }
  end

  # Device-token endpoints: no Devise user, no Pundit (docs/api/authentication.md §2).
  let(:device_realm_actions) { %w[api/v1/punches#create] }

  let(:api_routes) do
    Rails.application.routes.routes.filter_map do |route|
      controller = route.defaults[:controller]
      action     = route.defaults[:action]
      next unless controller&.start_with?("api/") && action

      [ controller, action, "#{controller.camelize}Controller".constantize ]
    end.uniq
  end

  it "routes every API action through the staff realm (with the safety net) or the device realm" do
    stray = api_routes.filter_map do |controller, action, klass|
      key = "#{controller}##{action}"
      if device_realm_actions.include?(key)
        next if klass < Api::V1::BiometricBaseController

        "#{key} is listed as device realm but is not a BiometricBaseController"
      else
        next if klass < Api::V1::BaseController && klass.include?(Api::AuthorizationEnforcement)

        "#{key} (#{klass}) is outside Api::V1::BaseController"
      end
    end

    expect(stray).to be_empty, stray.join("\n")
  end

  it "pins every exemption from the Pundit check, with its reason" do
    actual = api_routes.each_with_object({}) do |(controller, action, klass), found|
      next unless klass.respond_to?(:api_authorization_exemptions)

      reason = klass.api_authorization_exemptions[action]
      found["#{controller}##{action}"] = reason if reason
    end

    expect(actual).to eq(expected_exemptions)
  end

  it "has no exemption naming an action that is not routed (stale entry)" do
    routed = api_routes.map { |controller, action, _| "#{controller}##{action}" }
    declared = api_routes.map(&:last).uniq.flat_map do |klass|
      next [] unless klass.respond_to?(:api_authorization_exemptions)

      klass.api_authorization_exemptions.keys.map { |action| "#{klass.controller_path}##{action}" }
    end

    expect(declared - routed).to be_empty
  end

  it "never bypasses the net from an API controller" do
    bypasses = Dir[Rails.root.join("app/controllers/api/**/*.rb")].flat_map do |path|
      File.readlines(path).each_with_index.filter_map do |line, index|
        code = line.sub(/#.*/, "")
        next unless code.match?(/\b(skip_authorization|skip_policy_scope|verify_api_authorization)\b/)

        "#{path.delete_prefix("#{Rails.root}/")}:#{index + 1}: #{line.strip}"
      end
    end

    expect(bypasses).to be_empty, "API controllers must not switch off authorization checks:\n#{bypasses.join("\n")}"
  end
end
