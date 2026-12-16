module Performance
  # Deletes a review that is not finalized (the web Delete action):
  # manage_reviews, employee inside manage_reviews' own scope (DEC-Review).
  # The row and its scores are gone afterwards, so the deletion is audited with
  # a full snapshot; nothing is deleted if that entry cannot be written.
  class ReviewRemover
    include ReviewWrites

    def initialize(actor:, review_id:)
      @actor     = actor
      @review_id = review_id
    end

    def call
      review = load_review(@review_id)
      permitted!(:manage_reviews)
      employee_in_scope!(review.employee_id, :manage_reviews)
      return refused(review, I18n.t("performance.review_writes.finalized")) if review.finalized?

      ActiveRecord::Base.transaction do
        log_audit!(actor: @actor, auditable: review, action: "performance_review_deleted",
                   metadata: { snapshot: snapshot(review) })
        review.destroy!
      end
      Result.new(ok: true, record: review)
    rescue ReviewWrites::Refused => e
      refused(review, e.message)
    rescue AuditLoggable::AuditWriteFailed
      audit_failed(review)
    end
  end
end
