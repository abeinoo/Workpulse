module Api
  module V1
    # GET /api/v1/payroll_periods/:payroll_period_id/bank_transfer_export — the
    # bank-transfer CSV of a finalized or paid period, as the web export builds
    # it (Reports::BankTransferCsvExporter over the caller's payroll-entry scope;
    # PayrollPeriodPolicy#export_payroll_bank_csv?). Recorded as a salary view
    # (Payroll::EntryViewAudit), exactly like the web export. Never cached.
    class PayrollBankTransferExportsController < BaseController
      def show
        period = policy_scope(PayrollPeriod).find(params[:payroll_period_id])
        authorize period, :export_payroll_bank_csv?

        entries  = policy_scope(PayrollEntry).where(payroll_period: period)
        exporter = ::Reports::BankTransferCsvExporter.new(period: period, entries: entries)
        csv      = exporter.to_csv
        Payroll::EntryViewAudit.record(actor: current_user, entries: exporter.eligible_entries, source: "bank_transfer_export")

        response.headers["Cache-Control"] = "private, no-store"
        send_data csv, filename: exporter.filename, type: "text/csv", disposition: "attachment"
      end
    end
  end
end
