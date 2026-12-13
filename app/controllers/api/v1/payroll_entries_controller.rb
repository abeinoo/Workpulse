module Api
  module V1
    class PayrollEntriesController < BaseController
      before_action :set_entry, only: [ :show, :update ]

      def index
        authorize PayrollEntry
        entries = policy_scope(PayrollEntry)
                    .includes(:user, :payroll_period)
                    .order(created_at: :desc)
        entries = entries.where(payroll_period_id: params[:payroll_period_id]) if params[:payroll_period_id]
        entries = entries.to_a
        Payroll::EntryViewAudit.record(actor: current_user, entries: entries, source: "api_payroll_entries")
        render_success(entries.map { |e| entry_json(e) })
      end

      def show
        authorize @entry
        Payroll::EntryViewAudit.record(actor: current_user, entries: [ @entry ], source: "api_payroll_entry")
        render_success(entry_json(@entry, detailed: true))
      end

      # Notes, and an optional bonus that is recorded as a pending review-time
      # adjustment (Payroll::ReviewAdjustmentCreator, the web form's path): it
      # counts toward net salary only once another user approves it. A
      # finalized or paid period's entry is never modified. Everything is
      # written together or not at all.
      def update
        authorize @entry
        period = @entry.payroll_period
        return render_error(t("payroll_entries.api.period_locked.#{period.lock_reason}")) if period.locked?

        bonus = bonus_requested? ? bonus_amount : nil
        return render_error(t("payroll_entries.api.invalid_bonus_amount")) if bonus_requested? && bonus.nil?

        authorize bonus_adjustment_for_authorization(period), :create? if bonus

        error = nil
        ActiveRecord::Base.transaction do
          if bonus
            result = Payroll::ReviewAdjustmentCreator.call(actor: current_user, entry_id: @entry.id,
                                                           attributes: bonus_attributes(bonus))
            unless result.ok?
              error = result.error
              raise ActiveRecord::Rollback
            end
          end
          @entry.update!(notes: entry_params[:notes]) unless entry_params[:notes].nil?
        end
        return render_error(error) if error

        @entry.reload
        Payroll::EntryViewAudit.record(actor: current_user, entries: [ @entry ], source: "api_payroll_entry_update")
        render_success(entry_json(@entry, detailed: true))
      rescue ActiveRecord::RecordInvalid => e
        render_error(e.record.errors.full_messages.join(", "))
      end

      private

      def set_entry
        @entry = policy_scope(PayrollEntry)
                   .includes(:payroll_line_items, :payroll_period)
                   .find(params[:id])
      end

      def entry_params
        params.require(:payroll_entry).permit(:bonus_amount, :bonus_description, :notes)
      end

      def bonus_requested? = entry_params[:bonus_amount].present?

      # Payroll money columns are decimal(12, 2).
      MAX_BONUS_AMOUNT = BigDecimal("9999999999.99")

      # The bonus as an exact decimal: a positive number with at most two
      # decimal places that fits the money columns, never parsed through Float
      # arithmetic. nil when it is not one.
      def bonus_amount
        raw = entry_params[:bonus_amount]
        return nil unless raw.is_a?(String) || raw.is_a?(Numeric)

        amount = BigDecimal(raw.to_s.strip)
        return nil unless amount.finite? && amount.positive? && amount <= MAX_BONUS_AMOUNT

        amount if amount.round(2) == amount
      rescue ArgumentError, TypeError
        nil
      end

      def bonus_attributes(amount)
        { adjustment_type: "cash_incentive", amount: amount,
          reason: entry_params[:bonus_description].presence || t("payroll_entries.api.default_bonus_reason") }
      end

      # Built only for PayrollAdjustmentPolicy#create? (manage_adjustments, the
      # entry's business, an unlocked period); never saved.
      def bonus_adjustment_for_authorization(period)
        PayrollAdjustment.new(business: current_user.business, payroll_period: period, user: @entry.user,
                              period_month: period.period_month, period_year: period.period_year)
      end

      def entry_json(entry, detailed: false)
        data = entry.slice(
          :id, :user_id, :salary_type, :base_salary,
          :working_days, :days_worked, :total_deductions,
          :total_overtime, :total_bonuses, :already_paid_total,
          :advances_deducted, :obligations_deducted,
          :net_salary, :status, :notes
        ).merge(
          payroll_period_id: entry.payroll_period_id,
          gross_salary:      entry.gross_salary,
          total_adjustments: entry.total_adjustments,
          currency:          current_user.business.currency
        )

        if detailed
          data[:pending_review_count] = entry.payroll_line_items.count(&:pending_review?)
          data[:line_items]           = entry.payroll_line_items.map { |li| line_item_json(li) }
          data[:attendance]           = attendance_summary(entry)
        end

        data
      end

      def line_item_json(li)
        li.slice(
          :id, :item_type, :amount, :description,
          :source_type, :source_id, :already_paid,
          :review_status, :reviewed_at, :review_notes
        ).merge(reviewed_by_id: li.reviewed_by_id)
      end

      def attendance_summary(entry)
        records = AttendanceRecord
                    .active
                    .where(user_id: entry.user_id)
                    .for_period(
                      entry.payroll_period.period_start,
                      entry.payroll_period.period_end
                    )
                    .includes(shift_assignment: :shift)
        {
          total_worked_minutes:      records.sum(:worked_minutes),
          total_overtime_minutes:    records.select { |r| r.worked_minutes.to_i > 0 }.sum { |r|
                                       shift = r.shift_assignment&.shift
                                       next 0 unless shift
                                       Attendance::TimeCalculator.overtime_minutes(
                                         shift, r.worked_minutes,
                                         overtime_grace_minutes: current_user.business.overtime_grace_minutes.to_i
                                       )
                                     },
          total_late_minutes:        records.sum(:late_minutes),
          total_early_leave_minutes: records.sum(:early_leave_minutes),
          days_present:              records.count { |r| AttendanceRecord::ATTENDED_STATUSES.include?(r.status) },
          days_absent:               records.count(&:absent?)
        }
      end
    end
  end
end
