module Api
  module V1
    # The business's Holiday Calendar (manage_holidays, HolidayPolicy). Every
    # write goes through Scheduling::HolidayCalendar, the audited write path
    # (updates and deletes fail closed when their audit entry cannot be written).
    class HolidaysController < BaseController
      standard_api_contract!

      def index
        authorize Holiday
        year = params[:year].presence || BusinessDay.current(context: current_user.business).year
        year = Integer(year.to_s, 10, exception: false)
        return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) unless year&.between?(1900, 9999)

        holidays = policy_scope(Holiday).in_year(year).ordered
        render_api_success(holidays.map { ReferenceDataSerializer.holiday(_1) }, meta: { year: year })
      end

      def create
        authorize Holiday
        respond_with(calendar.create(holiday_params), status: :created)
      end

      def update
        authorize policy_scope(Holiday).find(params[:id])
        respond_with(calendar.update(params[:id], holiday_params))
      end

      def destroy
        holiday = policy_scope(Holiday).find(params[:id])
        authorize holiday
        result = calendar.destroy(holiday.id)
        return render_api_success({ id: holiday.id, deleted: true }) if result.ok?

        respond_with(result)
      end

      private

      def calendar = Scheduling::HolidayCalendar.new(actor: current_user)

      def holiday_params
        params.require(:holiday).permit(:date, :name, :kind)
      end

      def respond_with(result, status: :ok)
        return render_api_success(ReferenceDataSerializer.holiday(result.record), status: status) if result.ok?
        return render_validation_errors(result.record) if result.error == :invalid

        # :audit_failed — the change was rolled back because its audit entry
        # could not be written; nothing changed.
        render_api_error(:internal_error)
      end
    end
  end
end
