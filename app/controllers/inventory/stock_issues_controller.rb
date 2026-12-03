class Inventory::StockIssuesController < Inventory::BaseController
  PER_PAGE = 25

  def index
    authorize StockIssue
    base = policy_scope(StockIssue).excluding_incomplete_imports
    @stock_issues = base
                    .for_warehouse(params[:warehouse_id])
                    .for_branch(params[:branch_id])
                    .for_status(params[:workflow_status])
                    .for_creator(params[:created_by_id])
                    .for_approver(params[:approved_by_id])
                    .for_issuer(params[:issued_by_id])
                    .on_or_after(params[:from])
                    .on_or_before(params[:to])
                    .search(params[:q])
                    .recent
                    .includes(:warehouse, :branch, :created_by, :approved_by, :issued_by, items: :product)
    @stock_issues = @stock_issues.active if params[:status] == "active"
    @stock_issues = @stock_issues.voided if params[:status] == "voided"

    @filter_warehouses   = accessible_warehouses(Inventory::WarehousePermissions.issues_visible)
    # Cost-attribution branches of the issues this user can see.
    @filter_branches     = current_user.business.branches.where(id: base.select(:branch_id)).order(:name)
    @filter_creators     = User.where(
                              id: base.select(:created_by_id)
                            ).order(:first_name, :last_name)
    @filter_approvers    = User.where(
                              id: base.select(:approved_by_id)
                            ).order(:first_name, :last_name)
    @filter_issuers      = User.where(
                              id: base.select(:issued_by_id)
                            ).order(:first_name, :last_name)
    @active_filter_count = params.values_at(:q, :warehouse_id, :branch_id, :status, :workflow_status,
                                             :created_by_id, :approved_by_id, :issued_by_id, :from, :to)
                                 .count(&:present?)

    # Summary bar figures — always scoped to the whole (unfiltered) accessible
    # set, so "Filtered Results" below reads as "N of the M total documents".
    # "Total Value" counts only actually-issued (physically deducted) stock —
    # never approved-but-not-yet-issued — so it never overstates real
    # inventory movement.
    @total_documents_count = base.count
    @total_value           = StockIssueItem.joins(:stock_issue).merge(base.issued.active).sum(:total_cost)
    @filtered_count        = @stock_issues.count

    # Only one page of issues (with their lines and products) is ever loaded —
    # the unpaginated list grew without bound and loaded every line of every
    # issue into memory on each visit.
    @page        = [ params[:page].to_i, 1 ].max
    @total_pages = [ (@filtered_count.to_f / PER_PAGE).ceil, 1 ].max
    @page        = @total_pages if @page > @total_pages
    @stock_issues = @stock_issues.limit(PER_PAGE).offset((@page - 1) * PER_PAGE).to_a

    # Pending/approved issues on this page that couldn't be approved/confirmed
    # right now (two queries for the whole page — see StockAvailability).
    @unfulfillable_issue_ids = Inventory::StockAvailability.unfulfillable_issue_ids(@stock_issues)
  end

  def show
    @stock_issue = find_issue(:show, includes: [ :branch, :submitted_by, :approved_by, :rejected_by, :issued_by, :cancelled_by, :voided_by,
                                          { items: { product: Product::IMAGE_PRELOAD } } ])
    authorize @stock_issue
    @items           = @stock_issue.items
    # Physical / reserved-by-others / available / requested per product while
    # the issue can still be approved or confirmed; the same figures the
    # approval and confirmation services enforce under lock.
    if !@stock_issue.voided? && (@stock_issue.draft? || @stock_issue.pending_approval? || @stock_issue.approved?)
      @availability_lines     = Inventory::StockAvailability.lines_for(@stock_issue)
      @availability_shortages = @availability_lines.select(&:shortfall?)
    end
    @audit_logs      = AuditLog.for_auditable(@stock_issue).recent.includes(:actor).to_a
    @attribution_branch_names = timeline_attribution_branch_names
    @timeline_events = build_timeline_events
    # A draft that was withdrawn from approval must be resubmitted — label the
    # primary action accordingly.
    @awaiting_resubmission = @stock_issue.draft? &&
                             @timeline_events.any? { |e| %i[reopened approval_revoked].include?(e[:type]) }
  end

  def new
    # The only warehouse the user may use is preselected; with several the
    # user chooses (Inventory::IssueWarehouseReach).
    @stock_issue = current_user.business.stock_issues.build(issued_on: Date.current,
                                                            warehouse_id: issue_warehouse_reach.default_warehouse_id)
    @stock_issue.items.build
    authorize @stock_issue
    load_options
  end

  def create
    @stock_issue = current_user.business.stock_issues.build(issue_params)
    @stock_issue.created_by = current_user
    authorize @stock_issue
    # The submitted warehouse is re-checked by the service (active, own
    # business, one the user may use) — never trusted.

    # The beneficiary is required for a central warehouse (no default) and
    # never taken as a raw branch id — Inventory::IssueAttribution resolves it.
    result = Inventory::StockIssueDraftService.new(@stock_issue, actor: current_user,
                                                   attribution: attribution_params(params[:stock_issue]),
                                                   require_choice: true).call
    if result.ok?
      redirect_to inventory_stock_issue_path(@stock_issue), notice: t("inventory.stock_issues.created")
    else
      load_options
      @stock_issue.items.build if @stock_issue.items.empty?
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    @stock_issue = find_issue(:create)
    authorize @stock_issue
    load_options
  end

  # Draft or pending_approval ("Edit Request"). Saving a pending issue
  # withdraws it to draft for resubmission, and saving an approved one also
  # revokes its approval and reservation — see Inventory::StockIssueEditor.
  def update
    @stock_issue = find_issue(:create)
    authorize @stock_issue
    ensure_warehouses_accessible!(@stock_issue.warehouse_id, permissions: Inventory::WarehousePermissions.issue(:create))

    result = Inventory::StockIssueEditor.new(stock_issue_id: @stock_issue.id, actor: current_user,
                                             attributes: issue_params.to_h.merge(attribution_params(params[:stock_issue])),
                                             lock_token: params[:lock_token]).call
    if result.ok?
      notice = if result.approval_revoked? then t("inventory.stock_issues.approval_revoked_for_editing")
      elsif result.reopened? then t("inventory.stock_issues.reopened_for_editing")
      else t("inventory.stock_issues.updated")
      end
      redirect_to inventory_stock_issue_path(@stock_issue), notice: notice
    elsif result.issue.nil? || !policy(result.issue).update?
      redirect_to inventory_stock_issue_path(@stock_issue), alert: result.error
    else
      @stock_issue = result.issue
      flash.now[:alert] = result.error if @stock_issue.errors.empty?
      load_options
      render :edit, status: :unprocessable_entity
    end
  end

  def submit
    @stock_issue = find_issue(:create)
    authorize @stock_issue, :submit?
    result = Inventory::StockIssueSubmission.new(stock_issue_id: @stock_issue.id, actor: current_user).call
    redirect_with_result(result, ok_message: t("inventory.stock_issues.submitted"))
  end

  def approve
    @stock_issue = find_issue(:approve)
    authorize @stock_issue, :approve?
    result = Inventory::StockIssueApproval.new(stock_issue_id: @stock_issue.id, actor: current_user).approve!
    redirect_with_result(result, ok_message: t("inventory.stock_issues.approved"))
  end

  def reject
    @stock_issue = find_issue(:approve)
    authorize @stock_issue, :reject?
    result = Inventory::StockIssueApproval.new(stock_issue_id: @stock_issue.id, actor: current_user)
                                          .reject!(reason: params[:rejection_reason])
    redirect_with_result(result, ok_message: t("inventory.stock_issues.rejected"))
  end

  def confirm
    @stock_issue = find_issue(:confirm)
    authorize @stock_issue, :confirm?
    result = Inventory::StockIssueConfirmationService.new(stock_issue_id: @stock_issue.id, actor: current_user).call
    redirect_with_result(result, ok_message: t("inventory.stock_issues.confirmed"))
  end

  def cancel
    @stock_issue = find_issue(:cancel)
    authorize @stock_issue, :cancel?
    result = Inventory::StockIssueCancellation.new(stock_issue_id: @stock_issue.id, actor: current_user,
                                                   reason: params[:cancellation_reason]).call
    redirect_with_result(result, ok_message: t("inventory.stock_issues.cancelled"))
  end

  # Draft deletion (create_stock_issues) through its service — no reason, no
  # extra audit entry.
  def destroy
    @stock_issue = find_issue(:create)
    authorize @stock_issue
    result = Inventory::StockIssueDraftDeletion.new(stock_issue_id: @stock_issue.id, actor: current_user).call
    if result.ok?
      redirect_to inventory_stock_issues_path, notice: t("inventory.stock_issues.deleted")
    else
      redirect_to inventory_stock_issue_path(@stock_issue), alert: result.error
    end
  end

  def void
    @stock_issue = find_issue(:void)
    authorize @stock_issue, :void?
    result = Inventory::DocumentVoider.new(@stock_issue, user: current_user, reason: params[:void_reason]).call
    if result.ok?
      redirect_to inventory_stock_issue_path(@stock_issue), notice: t("inventory.stock_issues.voided")
    else
      redirect_to inventory_stock_issue_path(@stock_issue),
                  alert: @stock_issue.errors.full_messages.to_sentence.presence || t("inventory.void.failed")
    end
  end

  def import
    authorize StockIssue, :create?
    @warehouses        = issue_warehouse_reach.warehouses
    @default_warehouse = issue_warehouse_reach.default_warehouse_id
    @warehouse_notice  = issue_warehouse_reach.message if @warehouses.empty?
    @beneficiary_branches = beneficiary_branches
  end

  # ?kind=xlsx serves the Excel version; both carry the same SKU/Quantity
  # columns and are only examples — any column names can be mapped.
  def import_template
    authorize StockIssue, :create?
    if params[:kind] == "xlsx"
      send_data Inventory::Imports::StockIssueImporter.sample_xlsx,
                filename: "stock_issue_import_sample.xlsx",
                type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    else
      send_data Inventory::Imports::StockIssueImporter.sample_csv,
                filename: "stock_issue_import_sample.csv", type: "text/csv"
    end
  end

  # Step 2 — Match Columns + Preview. Reached from the upload form (params[:file])
  # and re-submitted whenever the user changes a mapping (params[:csv_payload]).
  # Never writes anything.
  def preview_import
    authorize StockIssue, :create?
    return unless load_import_context

    @mapping = import_mapping
    render_import_preview
  end

  # Step 3 — Import with the confirmed mapping. A direct file upload (no
  # mapping) is auto-matched; if that can't satisfy the required fields the
  # user is sent to the mapping step instead of being rejected.
  #
  # Every row must pass the preview validation. The one exception is the
  # user's explicit "import and fix the rest" choice (allow_partial=1), which
  # hands the invalid rows to the existing Resolve Import Errors screen.
  #
  # An import never deducts stock: a clean import lands in pending_approval
  # (see Inventory::Imports::StockIssueImporter) and follows the normal
  # approve -> confirm workflow. params[:notes] is the form's document-level
  # "Stock Issue Notes", saved on the issue itself (never per line).
  def run_import
    authorize StockIssue, :create?
    return unless load_import_context

    @mapping = import_mapping
    unless @mapper.mapping_valid?(@mapping) && @mapper.data_row_count.positive?
      render_import_preview(status: :unprocessable_entity) and return
    end

    importer = Inventory::Imports::StockIssueImporter.new(
      current_user.business, @mapper.rows(@mapping), warehouse: @warehouse, user: current_user,
      notes: params[:notes], attribution: attribution_params(params), require_choice: true
    )
    if params[:allow_partial] != "1" && importer.preview.any? { |row| !row.valid? }
      @import_blocked = true
      render_import_preview(status: :unprocessable_entity) and return
    end

    result = begin
      importer.call
    rescue Inventory::StockIssueAuthorization::Denied, Inventory::WarehouseReach::Denied, Inventory::IssueAttribution::Refused => e
      redirect_to import_inventory_stock_issues_path, alert: e.message and return
    end

    if result.batch
      redirect_to inventory_stock_issue_import_batch_path(result.batch)
    else
      redirect_to inventory_stock_issue_path(result.issue), notice: t("inventory.imports.submitted_for_approval")
    end
  end

  private

  def admitted_without_inventory_view? = current_user.can?(:view_stock_issues)

  def issue_warehouse_reach = @issue_warehouse_reach ||= Inventory::IssueWarehouseReach.for(current_user)

  # P2: looked up through the view permissions OR `operation`'s own
  # (Inventory::WarehousePermissions.lookup) — each action names its own.
  def find_issue(operation, includes: [])
    find_inventory_document(StockIssue, :stock_issue, operation, includes: includes)
  end

  def redirect_with_result(result, ok_message:)
    if result.ok?
      redirect_to inventory_stock_issue_path(@stock_issue), notice: ok_message
    else
      redirect_to inventory_stock_issue_path(@stock_issue), alert: result.error
    end
  end

  # The import's warehouse (chosen on the upload form among the warehouses
  # the user may use — re-checked here, never trusted; the importer checks it
  # again) and the CSV (fresh upload or the payload carried through the
  # mapping step). Redirects back to the upload form and returns false on
  # anything unusable.
  def load_import_context
    fields = Inventory::Imports::StockIssueImporter::COLUMNS
    source = params[:file].presence || params[:csv_payload].presence
    warehouse_id = params[:warehouse_id].presence || issue_warehouse_reach.default_warehouse_id

    if source.nil? || warehouse_id.blank?
      redirect_to import_inventory_stock_issues_path, alert: t("inventory.imports.file_and_warehouse_required")
      return false
    end
    unless issue_warehouse_reach.issuable?(warehouse_id)
      redirect_to import_inventory_stock_issues_path, alert: issue_warehouse_reach.message
      return false
    end
    @warehouse = current_user.business.warehouses.find(warehouse_id)

    @file_name     = params[:file].respond_to?(:original_filename) ? params[:file].original_filename : params[:file_name].to_s
    @just_uploaded = params[:file].present?
    @mapper        = if params[:file].present?
      Inventory::Imports::CsvColumnMapper.from_upload(params[:file].read, filename: @file_name, fields: fields)
    else
      Inventory::Imports::CsvColumnMapper.from_payload(params[:csv_payload], fields: fields)
    end
    true
  rescue Inventory::Imports::CsvColumnMapper::ParseError => e
    redirect_to import_inventory_stock_issues_path, alert: t("inventory.imports.mapping.parse_errors.#{e.message}")
    false
  end

  # The user's confirmed mapping, or the auto-suggestion on first upload.
  def import_mapping
    return @mapper.suggested_mapping if params[:mapping].blank?

    keys = Inventory::Imports::StockIssueImporter::COLUMNS.map(&:key)
    @mapper.normalize_mapping(params.require(:mapping).permit(*keys))
  end

  def render_import_preview(status: :ok)
    @fields         = Inventory::Imports::StockIssueImporter::COLUMNS
    @mapping_errors = @mapper.mapping_errors(@mapping)
    if @mapping_errors.empty?
      @preview_rows = Inventory::Imports::StockIssueImporter.new(
        current_user.business, @mapper.rows(@mapping), warehouse: @warehouse
      ).preview
      @invalid_rows = @preview_rows.reject(&:valid?)
    end
    @preview_beneficiary = import_preview_beneficiary
    render :import_preview, status: status
  end

  # The beneficiary as chosen, for the preview only — the import resolves and
  # validates it again (Inventory::IssueAttribution).
  def import_preview_beneficiary
    chosen = params[:beneficiary].to_s
    if (owner = @warehouse.owning_branch) then owner.name
    elsif chosen == "unallocated" then t("inventory.stock_issues.beneficiary.unallocated")
    elsif chosen.match?(/\A\d+\z/) then current_user.business.branches.active.find_by(id: chosen)&.name
    end
  end

  # Warehouses: only the active ones the user may use
  # (Inventory::IssueWarehouseReach) — plus, when editing, the issue's current
  # warehouse (it may be inactive, or have been chosen under an earlier rule),
  # so an unchanged issue still renders it; keeping it is allowed, moving to
  # any other warehouse is re-checked by Inventory::StockIssueEditor.
  def load_options
    @warehouses = issue_warehouse_reach.warehouses.to_a
    if @stock_issue&.persisted? && @stock_issue.warehouse && @warehouses.none? { |w| w.id == @stock_issue.warehouse_id }
      @warehouses = [ *@warehouses, @stock_issue.warehouse ].sort_by(&:name)
    end
    @warehouse_notice = issue_warehouse_reach.message if issue_warehouse_reach.none?
    @beneficiary_branches = beneficiary_branches
    # Line pickers search the catalogue on demand; only each line's product is rendered.
    preload_line_products(@stock_issue&.items)
  end

  # Active branches of the business — any one may be named as the beneficiary
  # of a central issue (no separate permission; naming grants no access).
  def beneficiary_branches = current_user.business.branches.active.order(:name).to_a

  # The form's single beneficiary select ("unallocated" | a branch id | "")
  # and the Unallocated reason, as Inventory::IssueAttribution inputs. Never
  # a raw branch_id — the services resolve and validate it.
  def attribution_params(source)
    source = source.respond_to?(:permit) ? source.permit(:beneficiary, :unallocated_reason) : {}
    choice = source[:beneficiary].to_s
    if choice == "unallocated"
      { unallocated: true, unallocated_reason: source[:unallocated_reason] }
    else
      { beneficiary_branch_id: choice.presence }
    end
  end

  def issue_params
    params.require(:stock_issue).permit(
      :warehouse_id, :issued_on, :notes,
      items_attributes: [ :id, :product_id, :quantity, :_destroy ]
    )
  end

  # { branch_id => name } of every branch an audit entry names as the
  # beneficiary — one query in #show, so the timeline builder runs none.
  def timeline_attribution_branch_names
    ids = @audit_logs.filter_map do |log|
      next unless %w[create update].include?(log.action)

      (log.metadata || {})["branch_id"] || Array(log.changes_json&.dig("branch_id")).last
    end
    current_user.business.branches.where(id: ids.uniq).pluck(:id, :name).to_h
  end

  # "Unallocated — <reason>" / the beneficiary branch's name, from a create /
  # update audit entry that records an attribution; nil otherwise.
  def timeline_attribution_detail(log, names)
    return unless %w[create update].include?(log.action)

    attribution, branch_id, reason =
      if log.action == "create"
        (log.metadata || {}).values_at("cost_attribution", "branch_id", "unallocated_reason")
      else
        changes = log.changes_json || {}
        return unless changes.key?("cost_attribution") || changes.key?("branch_id") || changes.key?("unallocated_reason")

        [ Array(changes["cost_attribution"]).last || @stock_issue.cost_attribution,
          Array(changes["branch_id"]).last, Array(changes["unallocated_reason"]).last ]
      end
    case attribution
    when "unallocated" then [ t("inventory.stock_issues.beneficiary.unallocated"), reason ].compact.join(" — ")
    when "beneficiary", "warehouse_owner" then names[branch_id]
    end
  end

  # Builds the show page's Activity Timeline: one entry per event that
  # actually happened, in chronological order. Sourced from @audit_logs
  # rather than the issue's own approved_by/rejected_by/etc. columns, since
  # those would lose history across any resubmission. A legacy issue posted
  # before this workflow existed has no audit trail at all (the old
  # StockIssuePoster never logged one) — it falls back to a single synthetic
  # "issued (legacy)" entry sourced from its issued_at/issued_by backfill
  # (see the AddApprovalWorkflowToStockIssues migration) so the timeline is
  # never silently empty for a real, physically-issued document. No queries
  # here — everything is already preloaded by #show.
  def build_timeline_events
    events = [ { type: :created, time: @stock_issue.created_at, actor: @stock_issue.created_by } ]

    @audit_logs.each do |log|
      # The beneficiary as set (create) or changed (update) — who, when, and
      # the Unallocated reason: the attribution's own history.
      if (detail = timeline_attribution_detail(log, @attribution_branch_names))
        events << { type: :attributed, time: log.created_at, actor: log.actor, data: detail, detail: :attribution }
      end
      case log.action
      when "submit_for_approval"
        events << { type: :submitted, time: log.created_at, actor: log.actor }
      when "reopen_for_editing"
        from = Array(log.changes_json["status"]).first
        events << { type: from == "approved" ? :approval_revoked : :reopened, time: log.created_at, actor: log.actor }
      when "approve"
        # A Products-index quick issue approves its own submission
        # (Inventory::StockIssueQuickIssue) — shown as such, never as a
        # regular independent approval.
        quick = log.metadata["quick_issue"]
        events << { type: quick ? :quick_issue_approved : :approved, time: log.created_at, actor: log.actor,
                    data: (helpers.stock_issue_reason_text(@stock_issue) if quick && @stock_issue.issue_reason) }
      when "reject"
        events << { type: :rejected, time: log.created_at, actor: log.actor, data: log.metadata["reason"] }
      when "confirm"
        events << { type: :issued, time: log.created_at, actor: log.actor }
      when "cancel"
        events << { type: :cancelled, time: log.created_at, actor: log.actor, data: log.metadata["reason"] }
      when "void"
        events << { type: :voided, time: log.created_at, actor: log.actor, data: log.metadata["reason"] }
      end
    end

    if @stock_issue.issued? && events.none? { |e| e[:type] == :issued }
      events << { type: :issued_legacy, time: @stock_issue.issued_at || @stock_issue.created_at, actor: @stock_issue.issued_by }
    end

    events.sort_by { |event| event[:time] }
  end
end
