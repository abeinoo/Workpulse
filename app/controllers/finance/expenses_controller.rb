class Finance::ExpensesController < Finance::BaseController
  helper_method :index_filter_params

  def index
    authorize Expense
    @expenses = policy_scope(Expense)
                .with_status(params[:status])
                .for_branch(params[:branch_id])
                .for_category(params[:expense_category_id])
                .for_type(params[:expense_type_id])
                .on_or_after(params[:from])
                .on_or_before(params[:to])
                .recent
                .includes(:branch, :expense_category, :expense_type, :created_by)
    @expenses = @expenses.where(created_by_id: params[:created_by_id]) if params[:created_by_id].present?
    @paid_amounts = FinancialSettlement.where(settleable_type: "Expense", settleable_id: @expenses.map(&:id))
                                        .group(:settleable_id).sum(:amount)
    @filter_branches    = assignable_branches(:view_expenses)
    @filter_categories  = current_user.business.expense_categories.active.ordered
    @filter_types       = current_user.business.expense_types.active.ordered
    @filter_creators    = User.where(
                            id: Expense.where(business: current_user.business).select(:created_by_id)
                          ).order(:first_name, :last_name)
  end

  def show
    @expense = find_expense
    authorize @expense
    @allocations = @expense.expense_allocations.includes(:branch)
    @audit_logs  = AuditLog.for_auditable(@expense).recent
    @settlements = @expense.financial_settlements.chronological.includes(:funding_source, :created_by)
  end

  def new
    @expense = current_user.business.expenses.build(expense_date: Date.current)
    auto_assign_expense_branch(@expense)
    authorize @expense
    load_options
  end

  def create
    @expense = current_user.business.expenses.build(expense_params)
    @expense.created_by = current_user
    auto_assign_expense_branch(@expense)
    authorize @expense

    if foreign_expense_tags_submitted?
      reject_foreign_expense_tags(:new)
    elsif save_expense
      redirect_to finance_expense_path(@expense), notice: t("finance.expenses.created")
    else
      load_options
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    @expense = find_expense
    authorize @expense, :update?
    load_options
  end

  def update
    @expense = find_expense
    authorize @expense, :update?
    # Checked before assign_attributes: tag ids are written immediately on a
    # persisted expense.
    return reject_foreign_expense_tags(:edit) if foreign_expense_tags_submitted?

    @expense.assign_attributes(expense_params)

    if save_expense
      redirect_to finance_expense_path(@expense), notice: t("finance.expenses.updated")
    else
      load_options
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @expense = find_expense
    authorize @expense, :destroy?
    @expense.destroy
    redirect_to finance_expenses_path, notice: t("finance.expenses.deleted")
  end

  def submit  = run_transition(:submit?,  :submit!,  :submitted)
  def approve = run_transition(:approve?, :approve!, :approved)

  def reject
    @expense = find_expense
    authorize @expense, :reject?
    result = approval.reject!(reason: params[:rejection_reason])
    transition_redirect(result, :rejected)
  end

  def cancel
    @expense = find_expense
    authorize @expense, :cancel?
    result = approval.cancel!(reason: params[:cancellation_reason])
    transition_redirect(result, :cancelled)
  end

  private

  INDEX_FILTER_PARAMS = %i[status branch_id expense_category_id expense_type_id created_by_id from to].freeze

  def find_expense
    policy_scope(Expense).find(params[:id])
  end

  def approval
    Finance::ExpenseApproval.new(@expense, actor: current_user)
  end

  def run_transition(policy_method, service_method, flash_key)
    @expense = find_expense
    authorize @expense, policy_method
    result = approval.public_send(service_method)
    transition_redirect(result, flash_key)
  end

  def transition_redirect(result, flash_key)
    target = params[:from_index].present? ? finance_expenses_path(index_filter_params) : finance_expense_path(@expense)

    if result.ok?
      redirect_to target, notice: t("finance.expenses.#{flash_key}")
    else
      redirect_to target, alert: result.error
    end
  end

  def index_filter_params
    params.permit(*INDEX_FILTER_PARAMS).to_h.compact_blank
  end

  def save_expense
    if @expense.branch_id.blank? && @expense.expense_allocations.reject(&:marked_for_destruction?).any?
      Finance::AllocationCalculator.new(@expense, mode: @expense.distribution_method || "percentage").call
    end

    ActiveRecord::Base.transaction do
      if @expense.reference_number.blank?
        @expense.reference_number = Finance::NumberSequencer.new(current_user.business, :expense).next_number
      end
      @expense.save!
    end
    true
  rescue ActiveRecord::RecordInvalid
    false
  rescue ActiveRecord::RecordNotUnique => e
    # Expense#allocations_consistent_when_shared rejects duplicate branches up
    # front; this only covers what in-memory validation can't see (e.g. two
    # existing rows swapping branches, whose row-by-row UPDATEs collide on the
    # unique index). Anything else is a genuine error and re-raises.
    raise unless e.message.include?("index_expense_allocations_on_expense_id_and_branch_id")

    @expense.errors.add(:base, :allocation_duplicate_branch)
    false
  end

  def load_options
    @categories          = current_user.business.expense_categories.active.ordered
    @types               = current_user.business.expense_types.active.ordered
    @tags                = current_user.business.expense_tags.active.ordered
    @hide_branch         = hide_expense_branch_selector?
    @branches            = @hide_branch ? [] : assignable_expense_branches
    @show_shared_section = show_shared_expense_section?
    # "Paid from my balance/custody" is an OPTIONAL, independent choice — see
    # Expense model comment. It's only ever shown when an eligible account
    # actually exists; otherwise the whole control is hidden (never a
    # disabled checkbox or a validation nag). Checking it auto-settles from
    # the CREATOR's own custody account at approval (unchanged
    # Finance::ExpenseApproval mechanism) — not necessarily current_user's,
    # since a manager may be editing someone else's draft — so the preview
    # must reflect whichever account will actually be debited.
    account_owner = @expense.created_by || current_user
    @eligible_custody_account =
      CustodyAccount.where(business: current_user.business, user: account_owner, active: true).first
  end

  # The branch <select> submits the literal string "shared" for the
  # Shared (Organization Level) option — translate it to a nil branch_id,
  # which is what the model treats as "shared" throughout.
  def expense_params
    permitted = params.require(:expense).permit(
      :branch_id, :expense_category_id, :expense_type_id, :amount, :expense_date, :notes,
      :payment_type, :deduct_from_balance, :distribution_method,
      expense_tag_ids: [], documents: [],
      expense_allocations_attributes: [ :id, :branch_id, :allocation_percentage, :allocated_amount, :_destroy ]
    )
    permitted[:branch_id] = nil if permitted[:branch_id] == "shared"
    if permitted.key?(:expense_tag_ids)
      permitted[:expense_tag_ids] = current_user.business.expense_tags.where(id: submitted_expense_tag_ids).pluck(:id)
    end
    permitted
  end

  # Tag ids from the form, minus the blank placeholder that clears the selection.
  def submitted_expense_tag_ids
    Array(params.dig(:expense, :expense_tag_ids)).reject(&:blank?).map(&:to_i).uniq
  end

  # Any submitted tag that is not one of this business's tags (SEC-M2-12).
  def foreign_expense_tags_submitted?
    ids = submitted_expense_tag_ids
    ids.any? && current_user.business.expense_tags.where(id: ids).count != ids.size
  end

  def reject_foreign_expense_tags(template)
    @expense.errors.add(:expense_tags, :invalid)
    load_options
    render template, status: :unprocessable_entity
  end
end
