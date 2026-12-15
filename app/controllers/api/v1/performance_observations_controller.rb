module Api
  module V1
    # Performance observations (read) — the Performance → Observations list.
    # Gate: PerformanceObservationPolicy#index? (view_notes or create_observations);
    # rows: PerformanceObservationPolicy::Scope (the first held of those two
    # permissions decides the data scope). Another business's observation, or one
    # outside the scope, is a 404.
    #
    # Writes (create_observations): Performance::ObservationSaver / ObservationRemover
    # — the web form's path, audited. The employee must be one the caller may
    # observe (PerformanceObservationPolicy.observable_employees); revising or
    # deleting needs the author (or the owner). `criteria` lists the criteria an
    # observation of an employee may use.
    class PerformanceObservationsController < BaseController
      standard_api_contract!

      LIST_QUERY = Api::ListQuery.new(
        filters: {
          employee_id:             { column: PerformanceObservation.arel_table[:employee_id],             type: :integer },
          observed_by_id:          { column: PerformanceObservation.arel_table[:observed_by_id],          type: :integer },
          evaluation_criterion_id: { column: PerformanceObservation.arel_table[:evaluation_criterion_id], type: :integer },
          observation_type:        { column: PerformanceObservation.arel_table[:observation_type], type: :enum,
                                     values: PerformanceObservation::TYPES },
          observed_from:           { column: PerformanceObservation.arel_table[:observation_date], type: :date, operator: :gteq },
          observed_to:             { column: PerformanceObservation.arel_table[:observation_date], type: :date, operator: :lteq }
        },
        sorts: {
          "observation_date" => PerformanceObservation.arel_table[:observation_date],
          "created_at"       => PerformanceObservation.arel_table[:created_at]
        },
        default_sort: "-observation_date,-created_at",
        tiebreaker:   PerformanceObservation.arel_table[:id]
      )

      def index
        authorize PerformanceObservation, :index?
        observations = LIST_QUERY.apply(
          policy_scope(PerformanceObservation).includes(:employee, :observed_by, :evaluation_criterion), params
        )
        observations, pagination = paginate_if_requested(observations)
        render_api_success(observations.map { serialize(_1) }, meta: pagination ? { pagination: pagination } : {})
      end

      def show
        observation = policy_scope(PerformanceObservation)
                      .includes(:employee, :observed_by, :evaluation_criterion).find(params[:id])
        authorize observation
        render_api_success(serialize(observation))
      end

      def criteria
        authorize PerformanceObservation, :create?
        employee = PerformanceObservationPolicy.observable_employees(current_user).find_by(id: params[:employee_id])
        return render_api_error(:not_found) unless employee

        department = employee.department
        render_api_success({
          employee_id: employee.id,
          department: department && { id: department.id, name: department.name },
          criteria: Performance::ObservationCriteria.for(employee).map { { id: _1.id, name: _1.name } }
        })
      end

      def create
        authorize PerformanceObservation.new(business_id: current_user.business_id, observed_by: current_user)
        result = Performance::ObservationSaver.new(actor: current_user, attributes: observation_params).call
        render_saved(result, status: :created)
      end

      def update
        observation = policy_scope(PerformanceObservation).find(params[:id])
        authorize observation
        result = Performance::ObservationSaver.new(actor: current_user, observation_id: observation.id,
                                                   attributes: observation_params).call
        render_saved(result)
      end

      def destroy
        observation = policy_scope(PerformanceObservation).find(params[:id])
        authorize observation
        result = Performance::ObservationRemover.new(actor: current_user, observation_id: observation.id).call
        return render_api_error(:business_rule_violation, message: result.error) unless result.ok?

        render_api_success({ id: observation.id, deleted: true })
      end

      private

      def observation_params
        params.require(:performance_observation)
              .permit(:employee_id, :evaluation_criterion_id, :observation_date, :observation_type, :note)
      end

      def render_saved(result, status: :ok)
        if result.ok?
          observation = PerformanceObservation.includes(:employee, :observed_by, :evaluation_criterion).find(result.record.id)
          render_api_success(serialize(observation), status: status)
        elsif result.record&.errors&.any?
          render_validation_errors(result.record)
        else
          render_api_error(:business_rule_violation, message: result.error)
        end
      end

      def serialize(observation)
        {
          id: observation.id,
          employee: person(observation.employee), observed_by: person(observation.observed_by),
          criterion: { id: observation.evaluation_criterion.id, name: observation.evaluation_criterion.name },
          observation_type: observation.observation_type, observation_date: observation.observation_date.iso8601,
          note: observation.note, created_at: observation.created_at.iso8601, updated_at: observation.updated_at.iso8601
        }
      end

      def person(user) = { id: user.id, full_name: user.full_name }
    end
  end
end
