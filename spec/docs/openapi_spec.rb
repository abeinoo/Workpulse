require "rails_helper"

# Keeps docs/api/openapi.yaml in sync with the /api/v1 routes that actually
# work (a route counts only when its controller and action exist). No route may
# be declared without an implementation (docs/api/baseline.md → D2, resolved by
# BUG-047).
RSpec.describe "docs/api/openapi.yaml" do
  let(:http_methods) { %w[get post put patch delete] }

  let(:spec) do
    YAML.safe_load_file(Rails.root.join("docs/api/openapi.yaml"), aliases: true)
  end

  let(:documented) do
    spec.fetch("paths").flat_map do |path, operations|
      (operations.keys & http_methods).map { |verb| "#{verb.upcase} #{path}" }
    end.to_set
  end

  let(:api_routes) do
    Rails.application.routes.routes.filter_map do |route|
      path = route.path.spec.to_s.sub("(.:format)", "")
      next unless path.start_with?("/api/v1/")

      verb = route.verb.to_s
      next if verb.empty?

      { key: "#{verb} #{path.gsub(/:(\w+)/, '{\1}')}", controller: route.defaults[:controller], action: route.defaults[:action] }
    end
  end

  def implemented?(route)
    klass = "#{route[:controller]}_controller".camelize.safe_constantize
    klass && klass.action_methods.include?(route[:action])
  end

  let(:implemented_routes)   { api_routes.select { |r| implemented?(r) }.map { |r| r[:key] }.to_set }
  let(:unimplemented_routes) { api_routes.reject { |r| implemented?(r) }.map { |r| r[:key] }.to_set }

  it "is valid OpenAPI 3.1 metadata" do
    expect(spec["openapi"]).to eq("3.1.0")
    expect(spec.dig("info", "version")).to eq("v1")
  end

  it "documents every implemented /api/v1 route" do
    expect(implemented_routes - documented).to be_empty
  end

  it "documents nothing that is not an implemented route" do
    expect(documented - implemented_routes).to be_empty
  end

  # D2 is resolved (BUG-047): routes.rb declares only implemented actions;
  # spec/routing/api_routes_resolve_spec.rb guards it as well.
  it "declares no route without an implementation (D2 resolved, BUG-047)" do
    expect(unimplemented_routes).to be_empty
  end

  describe "operationIds" do
    let(:operations) do
      spec.fetch("paths").flat_map do |path, entry|
        (entry.keys & http_methods).map { |verb| [ "#{verb.upcase} #{path}", entry[verb]["operationId"] ] }
      end
    end

    # docs/api/operation_ids.txt: the published ids ("METHOD path id").
    let(:registry) do
      File.readlines(Rails.root.join("docs/api/operation_ids.txt"), chomp: true)
          .reject { |line| line.blank? || line.start_with?("#") }
          .to_h { |line| verb, path, id = line.split; [ "#{verb} #{path}", id ] }
    end

    it "gives every operation an operationId" do
      expect(operations.select { |_, id| id.blank? }.map(&:first)).to be_empty
    end

    it "keeps operationIds unique and lowerCamelCase" do
      ids = operations.map(&:last).compact
      expect(ids.tally.select { |_, count| count > 1 }.keys).to be_empty
      expect(ids.grep_v(/\A[a-z][a-zA-Z0-9]*\z/)).to be_empty
    end

    it "never renames or drops a published operationId (docs/api/operation_ids.txt)" do
      expect(operations.to_h).to eq(registry)
    end
  end

  it "resolves every $ref" do
    refs = spec.to_s.scan(%r{"#/components/(\w+)/(\w+)"})
    refs.each do |section, name|
      expect(spec.dig("components", section, name)).not_to be_nil, "missing #/components/#{section}/#{name}"
    end
  end
end
