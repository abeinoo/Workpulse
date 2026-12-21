require "rails_helper"

# config/google_sign_in.yml: development turns on only with a locally set client
# id (never committed); test is unchanged; production is switched on but takes its
# client ids only from GOOGLE_SIGN_IN_CLIENT_IDS (DEPLOY.md §6c), so without the
# variable it stays off.
RSpec.describe "Google Sign-In configuration" do
  # The 3asb web OAuth client (a public identifier, not a secret): configured on
  # the production server through .env, never committed to config.
  let(:production_web_client) { "914158317178-hv85hs1q0mu4qkng9o7vsocree2u0fe3.apps.googleusercontent.com" }

  def with_client_ids(client_ids)
    previous = ENV["GOOGLE_SIGN_IN_CLIENT_IDS"]
    client_ids ? ENV["GOOGLE_SIGN_IN_CLIENT_IDS"] = client_ids : ENV.delete("GOOGLE_SIGN_IN_CLIENT_IDS")
    yield
  ensure
    previous ? ENV["GOOGLE_SIGN_IN_CLIENT_IDS"] = previous : ENV.delete("GOOGLE_SIGN_IN_CLIENT_IDS")
  end

  def rendered(client_ids)
    with_client_ids(client_ids) do
      yaml = YAML.safe_load(ERB.new(Rails.root.join("config/google_sign_in.yml").read).result, aliases: true)
      %w[development test production].to_h { |env| [ env, yaml.fetch("shared").merge(yaml.fetch(env, {})) ] }
    end
  end

  # OrganizationAccess::Identity::Google as a production process resolves it:
  # the production block of the file plus the process environment.
  def production_google(client_ids)
    google = OrganizationAccess::Identity::Google
    config = rendered(client_ids).fetch("production").symbolize_keys
    with_client_ids(client_ids) do
      allow(google).to receive(:config).and_return(config)
      yield google
    end
  end

  it "enables development only when GOOGLE_SIGN_IN_CLIENT_IDS is set, committing no client id" do
    expect(rendered(nil)["development"]).to eq("enabled" => false, "client_ids" => [])
    expect(rendered("  ")["development"]).to eq("enabled" => false, "client_ids" => [])
    expect(rendered("123-abc.apps.googleusercontent.com")["development"]).to eq("enabled" => true, "client_ids" => [])
    expect(Rails.root.join("config/google_sign_in.yml").read).not_to match(/\d+-[a-z0-9]+\.apps\.googleusercontent\.com/)
  end

  it "switches production on with no committed client id, and keeps test unchanged, whatever the variable" do
    [ nil, production_web_client ].each do |ids|
      expect(rendered(ids)["production"]).to eq("enabled" => true, "client_ids" => [])
      expect(rendered(ids)["test"]).to eq("enabled" => true,
                                          "client_ids" => %w[test-web-client.apps.googleusercontent.com test-ios-client.apps.googleusercontent.com])
    end
  end

  describe "production resolution" do
    it "is enabled with the configured web client id, which is then the only accepted audience" do
      production_google(production_web_client) do |google|
        expect(google.enabled?).to be(true)
        expect(google.client_ids).to eq([ production_web_client ])
      end
    end

    it "accepts a comma-separated list, ignoring blanks and surrounding spaces" do
      production_google(" #{production_web_client} , ,other-client.apps.googleusercontent.com ") do |google|
        expect(google.client_ids).to eq([ production_web_client, "other-client.apps.googleusercontent.com" ])
      end
    end

    it "stays disabled while GOOGLE_SIGN_IN_CLIENT_IDS is missing or blank" do
      [ nil, "", "  ", " , " ].each do |ids|
        production_google(ids) do |google|
          expect(google.client_ids).to eq([])
          expect(google.enabled?).to be(false)
        end
      end
    end
  end

  it "passes GOOGLE_SIGN_IN_CLIENT_IDS from the server's .env into the production web container, unset by default" do
    web_env = YAML.safe_load(Rails.root.join("docker-compose.yml").read, aliases: true).dig("services", "web", "environment")
    expect(web_env.fetch("GOOGLE_SIGN_IN_CLIENT_IDS")).to eq("${GOOGLE_SIGN_IN_CLIENT_IDS:-}")
    expect(web_env.keys.grep(/GOOGLE.*SECRET/)).to be_empty
  end
end
