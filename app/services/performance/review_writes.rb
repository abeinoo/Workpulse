module Performance
  # Shared pieces of the monthly-review write services (ReviewSaver,
  # ReviewSubmitter, ReviewFinalizer, ReviewRemover): the Result, loading a
  # review inside the actor's business, the employee check of the action's own
  # permission (PerformanceReviewPolicy.employees_for — DEC-Review), and the
  # fail-closed audit entry (log_audit!: edits overwrite the row and a deletion
  # removes it, so the entry is the only record of the previous values).
  module ReviewWrites
    Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

    class Refused < StandardError; end

    def self.included(base)
      base.include AuditLoggable
    end

    private

    def load_review(id)
      PerformanceReview.where(business_id: @actor.business_id).find(id)
    end

    def permitted!(permission)
      raise Refused, I18n.t("performance.review_writes.not_permitted") unless @actor.can?(permission)
    end

    def employee_in_scope!(employee_id, permission)
      return if employee_id.blank?
      return if PerformanceReviewPolicy.employees_for(@actor, permission).exists?(id: employee_id)

      raise Refused, I18n.t("performance.review_writes.employee_out_of_scope")
    end

    def snapshot(review)
      review.attributes.slice(*%w[id employee_id reviewer_id department_id branch_id review_year review_month
                                  review_period status average_score notes finalized_at])
            .merge("scores" => review.performance_review_scores.map { { "criterion_id" => _1.evaluation_criterion_id, "score" => _1.score } })
            .transform_values { _1.respond_to?(:iso8601) ? _1.iso8601 : _1 }
    end

    def refused(review, message)
      review&.errors&.add(:base, message)
      Result.new(ok: false, record: review, error: message)
    end

    def audit_failed(review) = refused(review, I18n.t("performance.review_writes.audit_failed"))
  end
end
