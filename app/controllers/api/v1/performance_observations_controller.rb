module Api
  module V1
    # Performance observations (read) — the Performance → Observations list.
    # Gate: PerformanceObservationPolicy#index? (view_notes or create_observations);
    # rows: PerformanceObservationPolicy::Scope (the first held of those two
    # permissions decides the data scope). Another business's observation, or one
    # outside the scope, is a 404. Writes stay web-only until the observation
    # workflow moves into a service.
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

      private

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
