module Api
  module V1
    # Monthly performance reviews (read) — the Performance → Monthly Reviews
    # list and review page. Rows: PerformanceReviewPolicy::Scope (view_monthly_reviews
    # within its data scope; without it, only the caller's own FINALIZED
    # reviews — the web rule). Show: PerformanceReviewPolicy#show?. Another
    # business's review, or one outside the scope, is a 404. Writes stay web-only
    # until the review workflow moves into a service.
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
        scores = review.performance_review_scores.sort_by { [ _1.evaluation_criterion.sort_order, _1.evaluation_criterion_id ] }
        render_api_success(serialize(review).merge(
          scores: scores.map do |score|
            { criterion: { id: score.evaluation_criterion_id, name: score.evaluation_criterion.name }, score: score.score }
          end
        ))
      end

      private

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
