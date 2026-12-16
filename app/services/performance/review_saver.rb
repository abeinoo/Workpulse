module Performance
  # Creates or edits a monthly review — the single write path of the Monthly
  # Reviews form and /api/v1. manage_reviews, with the review's employee (the
  # current one and any new one) inside manage_reviews' own employee scope
  # (DEC-Review). A finalized review is never edited. The reviewer is the actor
  # on create and is never changed. Audited (log_audit!) with the previous values.
  class ReviewSaver
    include ReviewWrites

    ATTRIBUTES = %w[employee_id department_id review_year review_month review_period notes].freeze

    def initialize(actor:, attributes:, review_id: nil)
      @actor      = actor
      @attributes = attributes.to_h.stringify_keys
      @review_id  = review_id
    end

    def call
      permitted!(:manage_reviews)
      review   = @review_id ? load_review(@review_id) : PerformanceReview.new(business_id: @actor.business_id, reviewer: @actor)
      creating = review.new_record?
      return refused(review, I18n.t("performance.review_writes.finalized")) if review.finalized?

      employee_in_scope!(review.employee_id, :manage_reviews) unless creating
      before = creating ? nil : snapshot(review)
      review.assign_attributes(@attributes.slice(*ATTRIBUTES))
      review.performance_review_scores_attributes = Array(score_attributes) if score_attributes
      employee_in_scope!(review.employee_id, :manage_reviews)

      ActiveRecord::Base.transaction do
        review.save!
        log_audit!(actor: @actor, auditable: review,
                   action: creating ? "performance_review_created" : "performance_review_updated",
                   metadata: { employee_id: review.employee_id, before: before, after: snapshot(review.reload) }.compact)
      end
      Result.new(ok: true, record: review)
    rescue ReviewWrites::Refused => e
      refused(review, e.message)
    rescue ActiveRecord::RecordInvalid => e
      Result.new(ok: false, record: e.record, error: e.record.errors.full_messages.to_sentence)
    rescue AuditLoggable::AuditWriteFailed
      audit_failed(review)
    end

    private

    def score_attributes
      raw = @attributes["performance_review_scores_attributes"]
      return if raw.nil?

      (raw.respond_to?(:values) ? raw.values : raw).map { _1.to_h.stringify_keys.slice("id", "evaluation_criterion_id", "score", "_destroy") }
    end
  end
end
