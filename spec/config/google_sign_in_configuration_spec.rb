require "rails_helper"

# config/google_sign_in.yml: development turns on only with a locally set client
# id (never committed); test and production are unchanged (production stays off).
RSpec.describe "Google Sign-In configuration" do
  def rendered(client_ids)
    previous = ENV["GOOGLE_SIGN_IN_CLIENT_IDS"]
    client_ids ? ENV["GOOGLE_SIGN_IN_CLIENT_IDS"] = client_ids : ENV.delete("GOOGLE_SIGN_IN_CLIENT_IDS")
    yaml = YAML.safe_load(ERB.new(Rails.root.join("config/google_sign_in.yml").read).result, aliases: true)
    %w[development test production].to_h { |env| [ env, yaml.fetch("shared").merge(yaml.fetch(env, {})) ] }
  ensure
    previous ? ENV["GOOGLE_SIGN_IN_CLIENT_IDS"] = previous : ENV.delete("GOOGLE_SIGN_IN_CLIENT_IDS")
  end

  it "enables development only when GOOGLE_SIGN_IN_CLIENT_IDS is set, committing no client id" do
    expect(rendered(nil)["development"]).to eq("enabled" => false, "client_ids" => [])
    expect(rendered("  ")["development"]).to eq("enabled" => false, "client_ids" => [])
    expect(rendered("123-abc.apps.googleusercontent.com")["development"]).to eq("enabled" => true, "client_ids" => [])
    expect(Rails.root.join("config/google_sign_in.yml").read).not_to match(/\d+-[a-z0-9]+\.apps\.googleusercontent\.com/)
  end

  it "keeps production off and test unchanged, whatever the variable" do
    [ nil, "123-abc.apps.googleusercontent.com" ].each do |ids|
      expect(rendered(ids)["production"]).to eq("enabled" => false, "client_ids" => [])
      expect(rendered(ids)["test"]).to eq("enabled" => true,
                                          "client_ids" => %w[test-web-client.apps.googleusercontent.com test-ios-client.apps.googleusercontent.com])
    end
  end
end
