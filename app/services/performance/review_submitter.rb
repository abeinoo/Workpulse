module Performance
  # Submits a draft review: manage_reviews, employee inside manage_reviews' own
  # scope (DEC-Review). Audited.
  class ReviewSubmitter
    include ReviewWrites

    def initialize(actor:, review_id:)
      @actor     = actor
      @review_id = review_id
    end

    def call
      review = load_review(@review_id)
      permitted!(:manage_reviews)
      employee_in_scope!(review.employee_id, :manage_reviews)
      return refused(review, I18n.t("performance.review_writes.not_draft")) unless review.draft?

      ActiveRecord::Base.transaction do
        review.update!(status: "submitted")
        log_audit!(actor: @actor, auditable: review, action: "performance_review_submitted",
                   metadata: { employee_id: review.employee_id })
      end
      Result.new(ok: true, record: review)
    rescue ReviewWrites::Refused => e
      refused(review, e.message)
    rescue AuditLoggable::AuditWriteFailed
      audit_failed(review)
    end
  end
end
