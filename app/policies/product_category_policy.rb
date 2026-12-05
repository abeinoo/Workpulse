class ProductCategoryPolicy < ApplicationPolicy
  def index?   = can?(:view_products) || can?(:manage_inventory) # product catalogue
  def show?    = index?
  def create?  = can?(:manage_inventory) || can?(:manage_products)
  def update?  = create?
  def destroy? = create?

  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.for_business(user.business)
    end
  end
end
