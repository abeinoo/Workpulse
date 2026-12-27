module EmployeeDataRequestsHelper
  # One status vocabulary for both request workflows on the Employee Add
  # Requests pages (expired: a join / invite-link request nobody decided in time).
  EDR_STATUS_BADGES = {
    "pending_review"    => "badge-warning",
    "changes_requested" => "badge-accent",
    "approved"          => "badge-success",
    "rejected"          => "badge-danger",
    "expired"           => "badge-neutral"
  }.freeze

  # request: an EmployeeDataRequest, a RegistrationRequest, or a status string.
  def edr_status_badge(request)
    status = request.respond_to?(:status) ? request.status : request.to_s
    tag.span(t("employee_data_requests.statuses.#{status}"),
             class: "badge #{EDR_STATUS_BADGES.fetch(status, 'badge-neutral')}")
  end

  # Which workflow a request came through (EmployeeDataRequests::UnifiedList::SOURCES).
  def edr_source_badge(source)
    tag.span(t("employee_data_requests.sources.#{source}"), class: "badge badge-neutral badge-xs edr-source",
                                                            data: { testid: "request-source", source: source })
  end

  # ── Unified list rows (EmployeeDataRequests::UnifiedList::Row) ──

  def edr_row_path(row)
    row.manager? ? employee_data_request_path(row.record) : employee_data_requests_join_request_path(row.record)
  end

  def edr_row_name(row)
    name = row.manager? ? row.record.latest_revision&.full_name : row.record.full_name.presence
    name || "—"
  end

  # A join / invite-link request has no submitter account: the applicant sent it.
  def edr_row_submitter(row)
    row.manager? ? row.record.submitted_by.full_name : t("employee_data_requests.index.submitted_by_applicant")
  end

  # The row's next step for this viewer. Rows are already policy-scoped; every
  # target page re-authorizes, and each workflow's own policy decides here.
  def edr_row_action(row, can_create:, can_review:)
    record = row.record
    if row.manager?
      own = record.submitted_by_id == current_user.id
      if record.pending_review? && can_review && !own
        link_to t("employee_data_requests.index.review"), employee_data_request_path(record), class: "btn btn-sm btn-primary"
      elsif record.changes_requested? && own && can_create
        link_to t("employee_data_requests.show.edit_and_resubmit"), edit_employee_data_request_path(record), class: "btn btn-sm btn-primary"
      else
        link_to t("employee_data_requests.index.view"), employee_data_request_path(record), class: "link-muted"
      end
    elsif record.open? && (policy(record).approve? || policy(record).reject?)
      link_to t("employee_data_requests.index.review"), employee_data_requests_join_request_path(record), class: "btn btn-sm btn-primary"
    else
      link_to t("employee_data_requests.index.view"), employee_data_requests_join_request_path(record), class: "link-muted"
    end
  end
end
