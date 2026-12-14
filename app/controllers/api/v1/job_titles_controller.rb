module Api
  module V1
    # Job titles of the business — the list the employee form offers
    # (JobTitlePolicy: manage_employees or manage_settings). Deactivation is the
    # lifecycle; there is no delete (employees keep the name they were saved
    # with), as on the web screen.
    class JobTitlesController < BaseController
      standard_api_contract!

      LIST_QUERY = Api::ListQuery.new(
        filters:      { active: { column: JobTitle.arel_table[:active], type: :boolean } },
        sorts:        { "name" => JobTitle.arel_table[:name] },
        default_sort: "name",
        tiebreaker:   JobTitle.arel_table[:id],
        search:       [ JobTitle.arel_table[:name] ]
      )

      def index
        authorize JobTitle
        job_titles = LIST_QUERY.apply(policy_scope(JobTitle), params)
        job_titles, pagination = paginate_if_requested(job_titles)
        render_api_success(job_titles.map { ReferenceDataSerializer.job_title(_1) },
                           meta: pagination ? { pagination: pagination } : {})
      end

      def create
        job_title = current_user.business.job_titles.build(job_title_params)
        authorize job_title
        return render_validation_errors(job_title) unless job_title.save

        render_api_success(ReferenceDataSerializer.job_title(job_title), status: :created)
      end

      def update
        job_title = policy_scope(JobTitle).find(params[:id])
        authorize job_title
        return render_validation_errors(job_title) unless job_title.update(job_title_params)

        render_api_success(ReferenceDataSerializer.job_title(job_title))
      end

      private

      def job_title_params
        params.require(:job_title).permit(:name, :active)
      end
    end
  end
end
