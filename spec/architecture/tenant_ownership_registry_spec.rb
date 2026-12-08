require "spec_helper"
require_relative "../../script/architecture/tenant_ownership"

# Tenant ownership registry — ENFORCED. Every table of db/schema.rb is
# classified in docs/architecture/tenant-ownership.yml (tenant_root / direct /
# direct_nullable / indirect / global / infrastructure) and the classification
# must match the schema's shape. Static (no database), so deterministic in CI.
#
# This is a classification and schema-shape gate, not proof of query scoping
# and not database-level isolation. See docs/architecture/tenant-ownership.md.
RSpec.describe "Tenant ownership registry" do
  root = File.expand_path("../..", __dir__)
  checker = ArchitectureTools::TenantOwnership.from_repository(root)

  it "classifies every table of db/schema.rb consistently with the schema" do
    expect(checker.violations).to be_empty, -> { "Tenant ownership violations:\n  " + checker.violations.join("\n  ") }
  end

  it "reads every table of db/schema.rb (guards against a silently broken parser)" do
    schema = File.read(File.join(root, "db/schema.rb"))
    expect(checker.tables.keys.sort).to eq(schema.scan(/^  create_table "([^"]+)"/).flatten.sort)
    expect(checker.tables.fetch("businesses")).to include("name")
    expect(checker.tables.fetch("branches").fetch("business_id").null).to be(false)
  end

  it "keeps the tenant root as the businesses table" do
    expect(checker.category_of("businesses")).to eq("tenant_root")
  end

  # Planted probes: the checker must catch each defect on a synthetic schema.
  describe "planted probes" do
    def check(schema, registry)
      ArchitectureTools::TenantOwnership.new(schema_source: schema, registry: registry).violations
    end

    let(:base_schema) do
      <<~RUBY
        ActiveRecord::Schema[8.1].define(version: 1) do
          create_table "businesses", force: :cascade do |t|
            t.string "name", null: false
          end

          create_table "orders", force: :cascade do |t|
            t.bigint "business_id", null: false
            t.index ["business_id"], name: "index_orders_on_business_id"
          end

          create_table "order_lines", force: :cascade do |t|
            t.bigint "order_id", null: false
          end

          create_table "solid_queue_jobs", force: :cascade do |t|
            t.string "queue_name", null: false
          end

          add_foreign_key "orders", "businesses"
          add_foreign_key "order_lines", "orders"
        end
      RUBY
    end

    let(:base_registry) do
      {
        "tenant_root" => [ "businesses" ],
        "direct" => [ "orders" ],
        "indirect" => { "order_lines" => { "via" => "order_id", "parent" => "orders" } },
        "infrastructure" => { "solid_queue_jobs" => { "reason" => "job state" } }
      }
    end

    it "accepts a consistent registry" do
      expect(check(base_schema, base_registry)).to be_empty
    end

    it "fails on a new unclassified table" do
      schema = base_schema.sub("  add_foreign_key", "  create_table \"refunds\", force: :cascade do |t|\n  end\n\n  add_foreign_key")
      expect(check(schema, base_registry)).to include(a_string_matching(/Unclassified table refunds/))
    end

    it "fails on a stale registry entry" do
      registry = base_registry.merge("direct" => %w[orders gone])
      expect(check(base_schema, registry)).to include(a_string_matching(/Stale entry gone/))
    end

    it "fails when a table is classified twice" do
      registry = base_registry.merge("global" => { "orders" => { "reason" => "x" } })
      expect(check(base_schema, registry)).to include(a_string_matching(/orders is classified more than once/))
    end

    it "fails on an unknown category" do
      expect(check(base_schema, base_registry.merge("shared" => []))).to include(a_string_matching(/Unknown category "shared"/))
    end

    it "fails when a direct table lacks business_id" do
      registry = base_registry.merge("direct" => %w[orders order_lines], "indirect" => {})
      expect(check(base_schema, registry)).to include(a_string_matching(/Direct table order_lines has no business_id/))
    end

    it "fails when a direct table's business_id is nullable" do
      schema = base_schema.sub('t.bigint "business_id", null: false', 't.bigint "business_id"')
      expect(check(schema, base_registry)).to include(a_string_matching(/orders: business_id is nullable/))
    end

    it "fails when a direct table has no foreign key to businesses" do
      schema = base_schema.sub(%(add_foreign_key "orders", "businesses"\n), "")
      expect(check(schema, base_registry)).to include(a_string_matching(/orders: no foreign key business_id → businesses/))
    end

    it "fails when a direct_nullable exception is no longer needed" do
      registry = base_registry.merge("direct" => [], "direct_nullable" => { "orders" => { "reason" => "legacy" } })
      expect(check(base_schema, registry)).to include(a_string_matching(/orders: business_id is now NOT NULL — move it to direct/))
    end

    it "fails when an indirect table actually has business_id" do
      schema = base_schema.sub('t.bigint "order_id", null: false', "t.bigint \"order_id\", null: false\n    t.bigint \"business_id\", null: false")
      expect(check(schema, base_registry)).to include(a_string_matching(/Indirect table order_lines has a business_id column/))
    end

    it "fails when an indirect via column is missing" do
      registry = base_registry.merge("indirect" => { "order_lines" => { "via" => "nope_id", "parent" => "orders" } })
      expect(check(base_schema, registry)).to include(a_string_matching(/via column nope_id does not exist/))
    end

    it "fails when an indirect via column is nullable without a documented reason" do
      schema = base_schema.sub('t.bigint "order_id", null: false', 't.bigint "order_id"')
      expect(check(schema, base_registry)).to include(a_string_matching(/via column order_id is nullable/))
    end

    it "fails when the documented parent relationship has no foreign key" do
      schema = base_schema.sub(%(add_foreign_key "order_lines", "orders"\n), "")
      expect(check(schema, base_registry)).to include(a_string_matching(/no foreign key order_id → orders/))
    end

    it "fails when the parent is not tenant-owned" do
      registry = base_registry.merge("indirect" => { "order_lines" => { "via" => "order_id", "parent" => "solid_queue_jobs" } })
      expect(check(base_schema, registry)).to include(a_string_matching(/parent solid_queue_jobs is not tenant-owned/))
    end

    it "fails on a cyclic ownership chain" do
      schema = base_schema.sub('t.bigint "business_id", null: false', 't.bigint "line_id", null: false')
                          .sub(%(add_foreign_key "orders", "businesses"), %(add_foreign_key "orders", "order_lines", column: "line_id"))
      registry = base_registry.merge("direct" => [],
                                     "indirect" => { "order_lines" => { "via" => "order_id", "parent" => "orders" },
                                                     "orders" => { "via" => "line_id", "parent" => "order_lines" } })
      expect(check(schema, registry)).to include(a_string_matching(/ownership chain .* is cyclic/))
    end

    it "fails when an infrastructure table references tenant data" do
      schema = base_schema.sub(%(add_foreign_key "orders", "businesses"), %(add_foreign_key "orders", "businesses"\n  add_foreign_key "solid_queue_jobs", "orders"))
      expect(check(schema, base_registry)).to include(a_string_matching(/Infrastructure table solid_queue_jobs references tenant-owned orders/))
    end

    it "requires a reason for global and infrastructure tables" do
      registry = base_registry.merge("infrastructure" => { "solid_queue_jobs" => {} })
      expect(check(base_schema, registry)).to include(a_string_matching(/solid_queue_jobs: a reason is required/))
    end

    it "requires NOT NULL polymorphic columns for a polymorphic indirect table" do
      schema = base_schema.sub('t.bigint "order_id", null: false', "t.string \"owner_type\"\n    t.bigint \"owner_id\", null: false")
      registry = base_registry.merge("indirect" => { "order_lines" => { "polymorphic" => "owner", "reason" => "x" } })
      expect(check(schema, registry)).to include(a_string_matching(/polymorphic column owner_type is nullable/))
    end
  end
end
