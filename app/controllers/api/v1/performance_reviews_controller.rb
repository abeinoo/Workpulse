module Api
  module V1
    # Monthly performance reviews (read) — the Performance → Monthly Reviews
    # list and review page. Rows: PerformanceReviewPolicy::Scope (view_monthly_reviews
    # within its data scope; without it, only the caller's own FINALIZED
    # reviews — the web rule). Show: PerformanceReviewPolicy#show?. Another
    # business's review, or one outside the scope, is a 404.
    #
    # Writes (DEC-Review): create / update / submit / destroy need manage_reviews
    # and the employee inside manage_reviews' own scope; finalize needs
    # finalize_reviews and the employee inside finalize_reviews' own scope — each
    # enforced on its own (policy + Performance::Review* services, shared with the
    # web form, audited). `employees` lists whom the caller may review; `composer`
    # is the scoring sheet (criteria of the employee's active template, with the
    # month's observation counts).
    class PerformanceReviewsController < BaseController
      standard_api_contract!

      LIST_QUERY = Api::ListQuery.new(
        filters: {
          status:        { column: PerformanceReview.arel_table[:status], type: :enum, values: PerformanceReview::STATUSES },
          employee_id:   { column: PerformanceReview.arel_table[:employee_id],   type: :integer },
          reviewer_id:   { column: PerformanceReview.arel_table[:reviewer_id],   type: :integer },
          department_id: { column: PerformanceReview.arel_table[:department_id], type: :integer },
          branch_id:     { column: PerformanceReview.arel_table[:branch_id],     type: :integer },
          review_year:   { column: PerformanceReview.arel_table[:review_year],   type: :integer },
          review_month:  { column: PerformanceReview.arel_table[:review_month],  type: :integer }
        },
        sorts: {
          "review_year"   => PerformanceReview.arel_table[:review_year],
          "review_month"  => PerformanceReview.arel_table[:review_month],
          "average_score" => PerformanceReview.arel_table[:average_score],
          "created_at"    => PerformanceReview.arel_table[:created_at]
        },
        default_sort: "-review_year,-review_month,-created_at",
        tiebreaker:   PerformanceReview.arel_table[:id]
      )

      def index
        authorize PerformanceReview, :index?
        reviews = LIST_QUERY.apply(policy_scope(PerformanceReview).includes(:employee, :reviewer, :department), params)
        reviews, pagination = paginate_if_requested(reviews)
        render_api_success(reviews.map { serialize(_1) }, meta: pagination ? { pagination: pagination } : {})
      end

      def show
        review = policy_scope(PerformanceReview)
                 .includes(:employee, :reviewer, :department, performance_review_scores: :evaluation_criterion)
                 .find(params[:id])
        authorize review
        render_api_success(serialize(review).merge(scores: scores_of(review)))
      end

      def employees
        authorize PerformanceReview, :new?
        rows = PerformanceReviewPolicy.employees_for(current_user, :manage_reviews).active.order(:first_name, :last_name)
        render_api_success(rows.map { { id: _1.id, full_name: _1.full_name, department_id: _1.department_id } })
      end

      def composer
        authorize PerformanceReview, :new?
        employee = PerformanceReviewPolicy.employees_for(current_user, :manage_reviews).find_by(id: params[:employee_id])
        return render_api_error(:not_found) unless employee

        year  = Integer(params[:review_year].to_s, 10, exception: false)
        month = Integer(params[:review_month].to_s, 10, exception: false)
        return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) unless year && month&.between?(1, 12)

        sheet = ::Performance::ReviewComposer.new(employee: employee, year: year, month: month)
        render_api_success({
          employee_id: employee.id, department_id: employee.department_id, template: sheet.template?,
          criteria: sheet.criterion_rows.map do |row|
            { criterion: { id: row.criterion.id, name: row.criterion.name },
              observations: { positive: row.positive_count, negative: row.negative_count, neutral: row.neutral_count } }
          end
        })
      end

      def create
        authorize PerformanceReview.new(business_id: current_user.business_id, employee_id: review_params[:employee_id])
        render_saved(::Performance::ReviewSaver.new(actor: current_user, attributes: review_params).call, status: :created)
      end

      def update
        review = policy_scope(PerformanceReview).find(params[:id])
        authorize review
        render_saved(::Performance::ReviewSaver.new(actor: current_user, review_id: review.id, attributes: review_params).call)
      end

      def submit
        review = policy_scope(PerformanceReview).find(params[:id])
        authorize review
        render_saved(::Performance::ReviewSubmitter.new(actor: current_user, review_id: review.id).call)
      end

      def finalize
        review = policy_scope(PerformanceReview).find(params[:id])
        authorize review
        render_saved(::Performance::ReviewFinalizer.new(actor: current_user, review_id: review.id).call)
      end

      def destroy
        review = policy_scope(PerformanceReview).find(params[:id])
        authorize review, :update?
        result = ::Performance::ReviewRemover.new(actor: current_user, review_id: review.id).call
        return render_api_error(:business_rule_violation, message: result.error) unless result.ok?

        render_api_success({ id: review.id, deleted: true })
      end

      private

      def review_params
        @review_params ||= params.require(:performance_review).permit(
          :employee_id, :department_id, :review_year, :review_month, :review_period, :notes,
          performance_review_scores_attributes: %i[id evaluation_criterion_id score _destroy]
        ).to_h
      end

      def render_saved(result, status: :ok)
        unless result.ok?
          return render_validation_errors(result.record) if result.record&.errors&.any? && !result.record.errors.key?(:base)

          return render_api_error(:business_rule_violation, message: result.error)
        end

        review = PerformanceReview.includes(:employee, :reviewer, :department, performance_review_scores: :evaluation_criterion)
                                  .find(result.record.id)
        render_api_success(serialize(review).merge(scores: scores_of(review)), status: status)
      end

      def scores_of(review)
        review.performance_review_scores.sort_by { [ _1.evaluation_criterion.sort_order, _1.evaluation_criterion_id ] }.map do |score|
          { criterion: { id: score.evaluation_criterion_id, name: score.evaluation_criterion.name }, score: score.score }
        end
      end

      def serialize(review)
        {
          id: review.id,
          employee: person(review.employee), reviewer: person(review.reviewer),
          department: { id: review.department.id, name: review.department.name },
          branch_id: review.branch_id,
          review_year: review.review_year, review_month: review.review_month, review_period: review.review_period,
          status: review.status, average_score: review.average_score&.to_d&.to_s, notes: review.notes,
          finalized_at: review.finalized_at&.iso8601, created_at: review.created_at.iso8601,
          updated_at: review.updated_at.iso8601
        }
      end

      def person(user) = { id: user.id, full_name: user.full_name }
    end
  end
end
