# One branch a role's "selected_branches" scope allows for one permission
# (permission_role_branch_scopes). Rows are written only by
# OrganizationAccess::RoleBranchScopes.replace!; read by
# OrganizationAccess::BranchAccess. Same-business integrity is enforced by the
# composite foreign keys; the validations here only give a readable error.
class PermissionRoleBranchScope < ApplicationRecord
  belongs_to :business
  belongs_to :permission_role
  belongs_to :branch

  validates :permission, presence: true
  validate  :same_business

  private

  def same_business
    return if business_id.nil?

    errors.add(:permission_role, :invalid) if permission_role && permission_role.business_id != business_id
    errors.add(:branch, :invalid) if branch && branch.business_id != business_id
  end
end
