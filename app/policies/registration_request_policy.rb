# Self-registration review (OTP TQ-3): reuses the onboarding permission codes
# (D4) with the all-branches rule — a registration request has no submitter
# account and (with business-level links, D3) no branch, so only reviewers whose
# scope covers every branch may see or decide it. The owner passes through
# can? / all_branches_for?. Only view_all_employee_requests is branch-scopable,
# so it carries the all-branches requirement; approve / reject additionally
# need their own permission codes.
class RegistrationRequestPolicy < ApplicationPolicy
  def index?   = reviewer?
  def show?    = reviewer? && same_business?
  def approve? = show? && can?(:approve_employee_requests)
  def reject?  = show? && can?(:reject_employee_requests)
  # A directory applicant's ID photos: reviewers in reviewer mode only, as
  # for an Employee Add Request's photos (EmployeeDataRequestPolicy#document?).
  def document? = show? && can?(:review_employee_requests)

  # Registration link / QR management: who may approve may invite applicants.
  def manage_links? = reviewer? && can?(:approve_employee_requests)

  # Whether the business accepts employee join requests from the 3asb
  # directory (Business#accepts_join_requests?): the owner, or an
  # administrator explicitly given the same rights as for the registration
  # link — the people who decide the requests decide whether they may arrive.
  def manage_intake? = manage_links?

  class Scope < Scope
    def resolve
      return scope.none unless RegistrationRequestPolicy.new(user, RegistrationRequest).index?

      scope.where(business_id: user.business_id)
    end
  end

  private

  def reviewer? = can?(:view_all_employee_requests) && all_branches_for?(:view_all_employee_requests)
end
