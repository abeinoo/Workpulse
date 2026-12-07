class PayrollPeriodBranchReview < ApplicationRecord
  belongs_to :payroll_period
  # No branch: the period's central review (its floating employees). A slot —
  # central or branch — has no reviewer until someone completes it or requests
  # changes (2026-12-06: branch slots are no longer pre-assigned to a branch
  # manager; reviewer_id is the person who acted, kept as history).
  belongs_to :branch,   optional: true
  belongs_to :reviewer, class_name: "User", optional: true

  STATUSES = %w[pending completed changes_requested].freeze

  enum :status, { pending: "pending", completed: "completed", changes_requested: "changes_requested" }

  validates :payroll_period_id, uniqueness: { scope: :branch_id }
  validates :status, inclusion: { in: STATUSES }

  scope :central, -> { where(branch_id: nil) }

  # Who may complete the central review or request changes on it: holders of
  # complete_branch_review with the All Branches scope (owners included).
  def self.central_reviewer?(user)
    user.can?(:complete_branch_review) && OrganizationAccess::BranchAccess.all_branches?(user, :complete_branch_review)
  end

  # The branches whose review slot `user` may complete or request changes on —
  # their complete_branch_review branch scope, evaluated at the moment of
  # review: :all for the All Branches scope (and the owner), else an Array of
  # branch ids (empty without the permission or with an unresolvable scope).
  def self.reviewable_branch_ids(user)
    return [] unless user.can?(:complete_branch_review)

    grant = OrganizationAccess::BranchAccess.for(user, :complete_branch_review)
    grant.all? ? :all : grant.branch_ids
  end

  # Whether `user` may act on the slot of `branch_id` (nil = the central slot).
  def self.reviewable_by?(user, branch_id)
    return central_reviewer?(user) if branch_id.nil?

    ids = reviewable_branch_ids(user)
    ids == :all || ids.include?(branch_id)
  end

  def central? = branch_id.nil?
end
