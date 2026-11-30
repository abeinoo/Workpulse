class SupplierPolicy < ApplicationPolicy
  # view_suppliers: read-only (2026-11-29); manage_inventory keeps its reach.
  def index?   = can?(:view_suppliers) || can?(:manage_inventory)
  def show?    = index?
  def create?  = can?(:manage_inventory) || can?(:manage_suppliers)
  def update?  = create?
  def destroy? = create?

  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.for_business(user.business)
    end
  end
end
