class Admin::UsersController < Admin::BaseController
  include ActiveStorage::Streaming

  before_action :set_user, only: [ :show, :edit, :update, :destroy, :transfer_ownership, :toggle_active, :national_id ]

  def index
    authorize User
    @status_filter = params[:status].presence_in(%w[active inactive]) || "active"
    scope = policy_scope(User)
              .includes(:permission_role, profile_photo_attachment: :blob)
              .order(:first_name, :last_name)
    @users = case @status_filter
             when "active"   then scope.where(active: true)
             when "inactive" then scope.where(active: false)
             else                 scope
             end
    # Employee Data Export dialog: only the fields this viewer may export.
    @export_fields = Employee::Export::FieldCatalog.permitted_fields(current_user) if policy(User).export?
    @export_id_documents = @export_fields.present? && policy(User).export_id_documents?
  end

  # Employee Data Export (Employee::Export::Exporter): the rows, fields and
  # field-level access are decided by the service, which refuses the whole
  # request when any requested field is not permitted.
  def export
    authorize User, :export?

    fields = params[:fields].is_a?(Array) ? params[:fields].map(&:to_s) : []
    result = Employee::Export::Exporter.new(actor_id: current_user.id, field_keys: fields,
                                            format: params[:file_format], status: params[:employee_status]).call
    if result.ok?
      download = result.record
      response.headers["Cache-Control"] = "no-store" # personal data: never cached
      send_data download.data, filename: download.filename, type: download.content_type, disposition: "attachment"
    else
      redirect_to admin_users_path(status: params[:employee_status].presence_in(%w[active inactive])),
                  alert: t("admin.users.export.errors.#{result.error}")
    end
  end

  # National ID photo export (Employee::Export::IdDocumentExporter): the rows,
  # document types, audit and temporary file are the service's. The archive is
  # streamed in chunks from its private temporary file (ActionController::Live,
  # as national_id), which is deleted when the response ends — sent, failed or
  # abandoned by the client. Never an Active Storage URL, never cached.
  def export_id_documents
    authorize User, :export_id_documents?

    types  = params[:document_types].is_a?(Array) ? params[:document_types].map(&:to_s).compact_blank : []
    result = Employee::Export::IdDocumentExporter.new(actor_id: current_user.id, document_types: types,
                                                      status: params[:employee_status]).call
    if result.ok?
      download = result.record
      begin
        response.headers["Cache-Control"]          = "no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"
        send_stream(filename: download.filename, type: download.content_type) do |stream|
          download.each_chunk { |chunk| stream.write(chunk) }
        end
      ensure
        download.discard
      end
    else
      redirect_to admin_users_path(status: params[:employee_status].presence_in(%w[active inactive])),
                  alert: t("admin.users.export.documents.errors.#{result.error}")
    end
  end

  def new
    @user = OrganizationAccess::Accounts.build(business_id: current_user.business_id)
    authorize @user
  end

  def create
    @user = OrganizationAccess::Accounts.build(business_id: current_user.business_id)
    authorize @user

    p = user_params
    p.delete(:remove_profile_photo)
    p.delete(:remove_national_id_front)
    p.delete(:remove_national_id_back)

    if OrganizationAccess::SaveEmployee.call(actor: current_user, user: @user, attributes: p).ok?
      redirect_to admin_users_path, notice: t("flash.employee_created")
    else
      render :new, status: :unprocessable_entity
    end
  end

  TIMELINE_PER_PAGE = 20

  def show
    authorize @user
    load_salary

    # Performance tab — finalized reviews for this employee, newest first.
    if current_user.can?(:view_monthly_reviews)
      @performance_reviews = @user.performance_reviews
                                  .includes(:department)
                                  .finalized_reviews.recent_first.limit(12)
    end

    load_shift_timeline
    # Account invitation box (pending accounts only): the open invitation, if any.
    @open_invitation = OrganizationAccess::Identity::AccountInvitations.open_for(@user) if @user.pending_activation?
  end

  def edit
    authorize @user
  end

  def update
    authorize @user

    p = user_params
    removals = p.extract!(:remove_profile_photo, :remove_national_id_front, :remove_national_id_back)

    if OrganizationAccess::SaveEmployee.call(actor: current_user, user: @user, attributes: p).ok?
      %i[profile_photo national_id_front national_id_back].each do |name|
        @user.public_send(name).purge if removals["remove_#{name}"] == "1"
      end
      redirect_to admin_users_path, notice: t("flash.employee_updated")
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    authorize @user
    if @user == current_user
      return redirect_to admin_users_path, alert: t("flash.cannot_delete_self")
    end

    result = OrganizationAccess::DeleteUser.new(@user.id, actor: current_user).call
    if result.ok?
      redirect_to admin_users_path, notice: t("flash.employee_removed")
    else
      # Back to the list, where the employee's Deactivate action is.
      redirect_to admin_users_path, alert: t("flash.employee_delete_refused.#{result.error}", name: @user.full_name)
    end
  end

  def transfer_ownership
    authorize @user
    OrganizationAccess::Accounts.transfer_ownership!(actor: current_user, user: @user)
    redirect_to admin_user_path(@user), notice: t("flash.ownership_transferred")
  end

  def toggle_active
    # Checked before authorize so the owner case keeps its specific message
    # (UserPolicy#toggle_active? also refuses it).
    if @user.owner?
      return redirect_to admin_users_path, alert: t("flash.cannot_deactivate_owner")
    end

    authorize @user

    active = OrganizationAccess::Accounts.toggle_active!(actor: current_user, user: @user)
    flash_key = active ? :user_activated : :user_deactivated
    redirect_to admin_users_path, notice: t("flash.#{flash_key}", name: @user.full_name)
  end

  # Streams a national ID image (or its thumb / preview variant) through this
  # authorized action — never through an Active Storage URL, which needs no
  # session and does not expire. Who may see it: whoever may see the employee
  # (UserPolicy#show?), as on the employee page. Never cached.
  def national_id
    authorize @user, :show?
    attachment = @user.public_send(params[:side] == "back" ? :national_id_back : :national_id_front)
    raise ActiveRecord::RecordNotFound unless attachment.attached?

    response.headers["Cache-Control"]          = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_blob_stream national_id_blob(attachment, params[:size]), disposition: :inline
  end

  private

  def set_user
    @user = current_user.business.users.find(params[:id])
  end

  def national_id_blob(attachment, size)
    variant = AttachmentHelper::NATIONAL_ID_VARIANTS[size&.to_sym]
    return attachment.blob unless variant && attachment.blob.variable?

    processed = attachment.variant(variant).processed
    processed.respond_to?(:image) && processed.image.attached? ? processed.image.blob : attachment.blob
  end

  # The salary card is Attendance & Payroll's: its visibility (SalaryProfilePolicy —
  # never because the employee page itself is visible, SEC-M2-5), the current
  # profile, the salary-view audit and the markup come from the Workforce
  # UI-composition contract Employee::ProfilePanels (SAL; module-boundaries.md §12.1).
  # nil when the viewer may neither see nor manage that salary. The obligations
  # card is read in the view — the documented Attendance & Payroll exception
  # (attendance_payroll_obligation_boundary_spec) — under EmployeeObligationPolicy.
  def load_salary
    @salary_panel = Employee::ProfilePanels.salary_panel(viewer: current_user, employee: @user)
    @salary_hold_panel = Employee::ProfilePanels.salary_hold_panel(viewer: current_user, employee: @user)
  end

  # ── Shift timeline helpers ────────────────────────────────────────────────

  # Populates all @timeline_* instance variables consumed by the partial.
  # Supports: tab (active/upcoming/historical/all), branch_id, shift_id,
  # from/to date range, and page.  All scoped strictly to @user.
  def load_shift_timeline
    @timeline_tab       = params[:timeline_tab].presence_in(
                            %w[active upcoming historical all]
                          ) || "all"
    @timeline_branch_id = params[:timeline_branch_id].presence
    @timeline_shift_id  = params[:timeline_shift_id].presence
    @timeline_from      = params[:timeline_from].presence
    @timeline_to        = params[:timeline_to].presence

    # ── Base scope ────────────────────────────────────────────────────────
    base = @user.shift_assignments

    # ── Tab filter ────────────────────────────────────────────────────────
    today = Date.current
    base = case @timeline_tab
           when "active"
             base.current
           when "upcoming"
             base.upcoming
           when "historical"
             base.expired
           else
             base
           end

    # ── Column filters ────────────────────────────────────────────────────
    base = base.where(branch_id: @timeline_branch_id)  if @timeline_branch_id
    base = base.where(shift_id:  @timeline_shift_id)   if @timeline_shift_id
    base = base.where("effective_from >= ?", @timeline_from) if @timeline_from.present?
    base = base.where("effective_from <= ?", @timeline_to)   if @timeline_to.present?

    @timeline_active_filters = [
      @timeline_branch_id, @timeline_shift_id, @timeline_from, @timeline_to
    ].count(&:present?)

    # ── Filter drop-down data ─────────────────────────────────────────────
    @timeline_branches = Branch.for_business(current_user.business).active.order(:name)
    @timeline_shifts   = Shift.for_business(current_user.business).active.order(:name)

    # ── Pagination ────────────────────────────────────────────────────────
    @timeline_total = base.count
    @timeline_pages = [(@timeline_total.to_f / TIMELINE_PER_PAGE).ceil, 1].max
    @timeline_page  = [[params[:timeline_page].to_i, 1].max, @timeline_pages].min

    # ── Eager-loaded paginated slice ──────────────────────────────────────
    @shift_assignments = base
      .includes(:shift, :branch, :created_by, :ended_by, :source_template, :rule_profile)
      .order(effective_from: :desc)
      .offset((@timeline_page - 1) * TIMELINE_PER_PAGE)
      .limit(TIMELINE_PER_PAGE)

    # ── Next-assignment lookup for active temporary assignments ───────────
    # For each active assignment that has an end date, find the next one
    # starting after it ends so we can show "Resumes: ShiftName from DATE".
    active_bounded = @shift_assignments.select { |a| a.effective_to.present? && a.current? }
    if active_bounded.any?
      @next_assignments = active_bounded.each_with_object({}) do |a, hash|
        hash[a.id] = @user.shift_assignments
                          .where("effective_from > ?", a.effective_to)
                          .includes(:shift)
                          .order(:effective_from)
                          .first
      end
    else
      @next_assignments = {}
    end
  end

  # Attribute tiers come from UserPolicy#permitted_attributes: self-service
  # profile fields vs employment, account-status/access and role fields
  # (OA-S1/S3/S5). Anything else in the request is dropped.
  def user_params
    params.require(:user).permit(*policy(@user).permitted_attributes)
  end

  # Account fields and role changes are staged and saved by
  # OrganizationAccess::SaveEmployee (the single employee write path, shared
  # with /api/v1/employees).
end
