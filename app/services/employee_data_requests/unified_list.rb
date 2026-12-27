module EmployeeDataRequests
  # The one Employee Add Requests list (طلبات إضافة الموظفين) over the two
  # request workflows, which stay separate aggregates with their own rules
  # (D4; consolidation decided 2026-12-25):
  #
  #   manager   — EmployeeDataRequest, submitted by a signed-in manager;
  #   directory — RegistrationRequest from the self-service business search;
  #   link      — RegistrationRequest through the business's invite link.
  #
  # Read-only, and never an authorization decision: the caller passes each
  # workflow's relation ALREADY scoped by its own policy
  # (EmployeeDataRequestPolicy::Scope / RegistrationRequestPolicy::Scope), so a
  # viewer sees exactly what each workflow's page showed before. This only
  # filters, counts, orders and pages the union of the two.
  class UnifiedList
    MANAGER  = "manager".freeze
    # Display order; the registration sources are RegistrationRequest::SOURCES (spec-pinned).
    REGISTRATION_SOURCES = %w[directory link].freeze
    SOURCES  = [ MANAGER, *REGISTRATION_SOURCES ].freeze
    # Display order of the statuses of both workflows.
    STATUSES = %w[pending_review changes_requested approved rejected expired].freeze

    Row = Struct.new(:source, :record, keyword_init: true) do
      def manager?      = source == MANAGER
      def registration? = !manager?
      def status        = record.status
    end

    # registration_visible: RegistrationRequestPolicy#index? for the viewer.
    # filters: status, source, submitted_by_id, date_from, date_to (blank = any).
    def initialize(manager_scope:, registration_scope:, registration_visible:, filters: {})
      @manager_scope        = manager_scope
      @registration_scope   = registration_scope
      @registration_visible = registration_visible
      @filters              = filters
    end

    # The sources this viewer can see at all: a workflow its policy hides is
    # never counted or offered as a filter.
    def visible_sources
      @visible_sources ||= [ MANAGER ] + (@registration_visible ? REGISTRATION_SOURCES : [])
    end

    def registration_visible? = @registration_visible

    # Requests per source, independent of every other filter (the source tabs).
    def source_counts
      @source_counts ||= begin
        registration = @registration_visible ? @registration_scope.group(:source).count : {}
        counts = { MANAGER => @manager_scope.count }
        counts.merge!(REGISTRATION_SOURCES.index_with { registration[_1].to_i }) if @registration_visible
        counts
      end
    end

    # Requests per status within the selected source (or all sources),
    # independent of the status, submitter and date filters (the stat cards).
    def status_counts
      @status_counts ||= begin
        counts = Hash.new(0)
        manager_base&.group(:status)&.count&.each { |status, n| counts[status] += n }
        registration_base&.group(:status)&.count&.each { |status, n| counts[status] += n }
        counts
      end
    end

    # The statuses that exist in the selected source(s).
    def statuses
      sources = source ? [ source ] : visible_sources
      allowed = sources.flat_map { _1 == MANAGER ? EmployeeDataRequest::STATUSES : RegistrationRequest::STATUSES }
      STATUSES & allowed
    end

    def total_count
      @total_count ||= [ manager_filtered, registration_filtered ].compact.sum(&:count)
    end

    # One page of rows: pending first (the reviewer's queue), then requests
    # awaiting the manager's corrections, then the rest — newest activity
    # first within each, across both workflows.
    def page(offset:, limit:)
      parts = [ manager_filtered&.reselect(row_columns(EmployeeDataRequest, Arel::Nodes.build_quoted(MANAGER))),
                registration_filtered&.reselect(row_columns(RegistrationRequest, RegistrationRequest.arel_table[:source])) ]
      asts = parts.compact.map { _1.reorder(nil).arel.ast }
      return [] if asts.empty?

      # Built from Arel nodes only: each part keeps its own bind values.
      rows  = Arel::Table.new(:request_rows)
      union = asts.reduce { |left, right| Arel::Nodes::UnionAll.new(left, right) }
      query = rows.project(rows[:row_source], rows[:row_id])
                  .from(Arel::Nodes::TableAlias.new(Arel::Nodes::Grouping.new(union), rows.name))
                  .order(rows[:row_rank].asc, rows[:row_updated_at].desc, rows[:row_id].desc)
                  .take(Integer(limit)).skip(Integer(offset))
      load_rows(ApplicationRecord.connection.select_rows(query))
    end

    private

    def source = @filters[:source].presence_in(visible_sources)
    def status = @filters[:status].presence

    def wants?(name) = source.nil? || source == name

    # Selected source, before the status / submitter / date filters.
    def manager_base
      @manager_scope if wants?(MANAGER)
    end

    def registration_base
      return if !@registration_visible || source == MANAGER

      source ? @registration_scope.where(source: source) : @registration_scope
    end

    def manager_filtered
      return unless (base = manager_base)
      return if status && !status.in?(EmployeeDataRequest::STATUSES)

      dated(base.with_status(status).submitted_by_user(@filters[:submitted_by_id]), EmployeeDataRequest)
    end

    # A registration request has no submitter account: a submitter filter
    # leaves only manager requests.
    def registration_filtered
      return unless (base = registration_base)
      return if @filters[:submitted_by_id].present?
      return if status && !status.in?(RegistrationRequest::STATUSES)

      dated(status ? base.where(status: status) : base, RegistrationRequest)
    end

    def dated(relation, model)
      column = model.arel_table[:created_at]
      relation = relation.where(column.gteq(@filters[:date_from].in_time_zone.beginning_of_day)) if @filters[:date_from]
      relation = relation.where(column.lteq(@filters[:date_to].in_time_zone.end_of_day)) if @filters[:date_to]
      relation
    end

    def row_columns(model, source)
      table = model.arel_table
      rank  = Arel::Nodes::Case.new(table[:status]).when("pending_review").then(0).when("changes_requested").then(1).else(2)
      { row_source: source, row_id: table[:id], row_updated_at: table[:updated_at], row_rank: rank }
        .map { |name, node| Arel::Nodes::As.new(node, Arel::Nodes::SqlLiteral.new(name.to_s)) }
    end

    def load_rows(keys)
      manager_ids, registration_ids = keys.partition { |row_source, _| row_source == MANAGER }.map { |part| part.map { _2.to_i } }
      managers = @manager_scope.where(id: manager_ids).includes(:latest_revision, :submitted_by, :reviewed_by).index_by(&:id)
      registrations = @registration_scope.where(id: registration_ids).includes(:reviewed_by).index_by(&:id)

      keys.filter_map do |row_source, id|
        record = row_source == MANAGER ? managers[id.to_i] : registrations[id.to_i]
        Row.new(source: row_source, record: record) if record
      end
    end
  end
end
