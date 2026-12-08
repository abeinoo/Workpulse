# frozen_string_literal: true

require "yaml"
require "active_support/core_ext/string/inflections"

module ArchitectureTools
  # Tenant ownership checker — every table of db/schema.rb must be classified in
  # docs/architecture/tenant-ownership.yml, and each classification must match
  # the schema's shape (tenant column, nullability, foreign keys, parent chain).
  #
  # Static: reads db/schema.rb as text and needs no database connection, so it
  # is deterministic and cheap in CI. CI builds its test database from the same
  # db/schema.rb, so the file is the schema under test.
  #
  # What it does NOT prove: that queries are scoped to the actor's business,
  # that a child row's parent belongs to the same business as the child's other
  # references, or any database-level isolation (RLS). See
  # docs/architecture/tenant-ownership.md.
  class TenantOwnership
    REGISTRY_PATH = "docs/architecture/tenant-ownership.yml"
    SCHEMA_PATH   = "db/schema.rb"
    CATEGORIES    = %w[tenant_root direct direct_nullable indirect global infrastructure].freeze
    TENANT_OWNED  = %w[tenant_root direct direct_nullable indirect].freeze
    TENANT_COLUMN = "business_id"
    TENANT_TABLE  = "businesses"

    Column     = Struct.new(:name, :null, keyword_init: true)
    ForeignKey = Struct.new(:from_table, :to_table, :column, keyword_init: true)

    def self.from_repository(root)
      new(schema_source: File.read(File.join(root, SCHEMA_PATH)),
          registry: YAML.safe_load_file(File.join(root, REGISTRY_PATH)))
    end

    attr_reader :tables, :foreign_keys, :registry

    def initialize(schema_source:, registry:)
      @tables, @foreign_keys = parse_schema(schema_source)
      @registry = normalize_registry(registry || {})
    end

    def violations
      structural_violations + classification_violations + chain_violations
    end

    def category_of(table)
      CATEGORIES.find { |category| @registry[category].key?(table) }
    end

    private

    # ------------------------------------------------------------- schema ---

    def parse_schema(source)
      tables = {}
      current = nil
      source.each_line(chomp: true) do |line|
        if (match = line.match(/\A  create_table "([^"]+)"/))
          current = tables[match[1]] = {}
        elsif line.match?(/\A  end\b/)
          current = nil
        elsif current && (match = line.match(/\A\s+t\.(\w+) "([^"]+)"(.*)\z/))
          next if %w[index check_constraint].include?(match[1])

          current[match[2]] = Column.new(name: match[2], null: !match[3].include?("null: false"))
        end
      end

      fks = source.scan(/^  add_foreign_key "([^"]+)", "([^"]+)"(.*)$/).filter_map do |from, to, options|
        next if options.include?("column: [") # composite same-business / same-product keys — not a parent link

        column = options[/column: "([^"]+)"/, 1] || "#{to.singularize}_id"
        ForeignKey.new(from_table: from, to_table: to, column: column)
      end
      [ tables, fks ]
    end

    def column(table, name) = @tables.fetch(table, {})[name]

    def foreign_key?(table, column, to_table)
      @foreign_keys.any? { |fk| fk.from_table == table && fk.column == column && fk.to_table == to_table }
    end

    # ----------------------------------------------------------- registry ---

    def normalize_registry(raw)
      unknown = raw.keys - CATEGORIES
      @unknown_categories = unknown
      CATEGORIES.to_h do |category|
        [ category, normalize_entries(raw[category]) ]
      end
    end

    def normalize_entries(value)
      case value
      when Array then value.to_h { |table| [ table.to_s, {} ] }
      when Hash  then value.to_h { |table, attrs| [ table.to_s, (attrs || {}).transform_keys(&:to_s) ] }
      else {}
      end
    end

    def classified_tables
      @registry.values.flat_map(&:keys)
    end

    # --------------------------------------------------------- violations ---

    def structural_violations
      found = @unknown_categories.map do |category|
        "Unknown category #{category.inspect} in #{REGISTRY_PATH} (allowed: #{CATEGORIES.join(', ')})"
      end

      classified_tables.tally.select { |_, count| count > 1 }.each_key do |table|
        found << "Table #{table} is classified more than once in #{REGISTRY_PATH} — keep exactly one category"
      end

      (@tables.keys - classified_tables).sort.each do |table|
        found << "Unclassified table #{table}: add it to #{REGISTRY_PATH} as direct (has a NOT NULL business_id), " \
                 "indirect (via: <fk column>, parent: <table>), global or infrastructure (with a reason) — " \
                 "see docs/architecture/tenant-ownership.md"
      end

      (classified_tables - @tables.keys).sort.each do |table|
        found << "Stale entry #{table} in #{REGISTRY_PATH}: no such table in #{SCHEMA_PATH} — remove it"
      end

      roots = @registry["tenant_root"].keys
      found << "tenant_root must be exactly [#{TENANT_TABLE}], got #{roots.inspect}" unless roots == [ TENANT_TABLE ]
      found
    end

    def classification_violations
      found = []
      @registry.each do |category, entries|
        entries.each do |table, attrs|
          next unless @tables.key?(table)

          found.concat(send("#{category}_violations", table, attrs))
        end
      end
      found
    end

    def tenant_root_violations(_table, _attrs) = []

    def direct_violations(table, _attrs)
      tenant = column(table, TENANT_COLUMN)
      return [ "Direct table #{table} has no #{TENANT_COLUMN} column — classify it as indirect, or add the column" ] unless tenant

      found = []
      if tenant.null
        found << "Direct table #{table}: #{TENANT_COLUMN} is nullable — add NOT NULL, or move it to direct_nullable " \
                 "with a reason"
      end
      found.concat(tenant_fk_violations(table))
    end

    def direct_nullable_violations(table, attrs)
      tenant = column(table, TENANT_COLUMN)
      return [ "direct_nullable table #{table} has no #{TENANT_COLUMN} column" ] unless tenant

      found = []
      found << "direct_nullable table #{table}: #{TENANT_COLUMN} is now NOT NULL — move it to direct" unless tenant.null
      found.concat(reason_violations(table, attrs, "direct_nullable"))
      found.concat(tenant_fk_violations(table))
    end

    def tenant_fk_violations(table)
      return [] if foreign_key?(table, TENANT_COLUMN, TENANT_TABLE)

      [ "Table #{table}: no foreign key #{TENANT_COLUMN} → #{TENANT_TABLE}" ]
    end

    def indirect_violations(table, attrs)
      found = no_tenant_column_violations(table, "indirect")
      if attrs.key?("polymorphic")
        name = attrs["polymorphic"].to_s
        %W[#{name}_type #{name}_id].each do |col|
          definition = column(table, col)
          if definition.nil?
            found << "Indirect table #{table}: polymorphic column #{col} does not exist"
          elsif definition.null
            found << "Indirect table #{table}: polymorphic column #{col} is nullable — a row could have no tenant"
          end
        end
        found.concat(reason_violations(table, attrs, "indirect (polymorphic)"))
        return found
      end

      via, parent = attrs["via"].to_s, attrs["parent"].to_s
      if via.empty? || parent.empty?
        return found << "Indirect table #{table}: declare `via: <fk column>, parent: <table>` (or `polymorphic:`)"
      end

      definition = column(table, via)
      if definition.nil?
        found << "Indirect table #{table}: via column #{via} does not exist"
      else
        if definition.null && attrs["nullable_reason"].to_s.strip.empty?
          found << "Indirect table #{table}: via column #{via} is nullable — a row could have no tenant; choose a " \
                   "NOT NULL parent column or document nullable_reason"
        end
        unless foreign_key?(table, via, parent)
          found << "Indirect table #{table}: no foreign key #{via} → #{parent}, so the database does not guarantee " \
                   "the parent exists"
        end
      end

      unless TENANT_OWNED.include?(category_of(parent))
        found << "Indirect table #{table}: parent #{parent} is not tenant-owned " \
                 "(category: #{category_of(parent) || 'unclassified'})"
      end
      found
    end

    def global_violations(table, attrs)         = shared_violations(table, attrs, "global")
    def infrastructure_violations(table, attrs) = shared_violations(table, attrs, "infrastructure")

    def shared_violations(table, attrs, category)
      found = no_tenant_column_violations(table, category) + reason_violations(table, attrs, category)
      @foreign_keys.select { |fk| fk.from_table == table }.each do |fk|
        next unless TENANT_OWNED.include?(category_of(fk.to_table))

        found << "#{category.capitalize} table #{table} references tenant-owned #{fk.to_table} (#{fk.column}) — " \
                 "it holds tenant data; classify it as indirect"
      end
      found
    end

    def no_tenant_column_violations(table, category)
      return [] unless column(table, TENANT_COLUMN)

      [ "#{category.capitalize} table #{table} has a #{TENANT_COLUMN} column — classify it as direct" ]
    end

    def reason_violations(table, attrs, category)
      attrs["reason"].to_s.strip.empty? ? [ "#{category.capitalize} table #{table}: a reason is required" ] : []
    end

    # Every indirect chain must end at a direct (or root) table without a cycle.
    def chain_violations
      @registry["indirect"].filter_map do |table, attrs|
        next if attrs.key?("polymorphic")

        seen = [ table ]
        current = attrs["parent"].to_s
        loop do
          break nil if current.empty? || %w[tenant_root direct direct_nullable].include?(category_of(current))
          break nil unless category_of(current) == "indirect" # reported by indirect_violations
          break "Indirect table #{table}: ownership chain #{(seen + [ current ]).join(' → ')} is cyclic" if seen.include?(current)

          seen << current
          current = @registry["indirect"][current]["parent"].to_s
        end
      end
    end
  end
end
