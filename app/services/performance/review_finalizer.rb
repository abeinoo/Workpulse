module Performance
  # Finalizes (locks) a review: finalize_reviews, employee inside
  # finalize_reviews' own scope (DEC-Review) — never inferred from manage_reviews —
  # and never by the review's own subject (no self-approval, the owner included).
  # Audited.
  class ReviewFinalizer
    include ReviewWrites

    def initialize(actor:, review_id:)
      @actor     = actor
      @review_id = review_id
    end

    def call
      review = load_review(@review_id)
      permitted!(:finalize_reviews)
      # Self-review is not self-approval: the subject never finalizes their own review.
      return refused(review, I18n.t("performance.review_writes.self_finalize")) if review.employee_id == @actor.id

      employee_in_scope!(review.employee_id, :finalize_reviews)
      return refused(review, I18n.t("performance.review_writes.finalized")) if review.finalized?

      ActiveRecord::Base.transaction do
        review.finalize!
        log_audit!(actor: @actor, auditable: review, action: "performance_review_finalized",
                   metadata: { employee_id: review.employee_id, average_score: review.average_score&.to_s })
      end
      Result.new(ok: true, record: review)
    rescue ReviewWrites::Refused => e
      refused(review, e.message)
    rescue AuditLoggable::AuditWriteFailed
      audit_failed(review)
    end
  end
end
