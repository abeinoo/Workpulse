class ApplicationPolicy
  attr_reader :user, :record

  def initialize(user, record)
    raise Pundit::NotAuthorizedError, "must be logged in" unless user

    @user   = user
    @record = record
  end

  def index?   = false
  def show?    = false
  def create?  = false
  def update?  = false
  def destroy? = false
  def new?     = create?
  def edit?    = update?

  class Scope
    def initialize(user, scope)
      @user  = user
      @scope = scope
    end

    def resolve
      raise NotImplementedError, "#{self.class}#resolve is not implemented"
    end

    private

    attr_reader :user, :scope

    # Restricts an inventory relation to the warehouses the user may see.
    # nil from inventory_warehouse_ids (the owner only) means every warehouse — the relation
    # passes through unchanged. Pass the relevant column (e.g. :warehouse_id, :id)
    # and the permissions the screen is about (an Inventory::WarehousePermissions
    # visibility list), whose configured warehouse scopes decide (2026-11-26).
    def for_accessible_warehouses(relation, permissions:, column: :warehouse_id)
      ids = user.inventory_warehouse_ids(*permissions)
      return relation if ids.nil?

      relation.where(column => ids)
    end

    # Restricts a user_id-based relation to the employees `permissions` reach
    # (EmployeeScope → OrganizationAccess::BranchAccess: the first permission
    # the user holds decides, with its own scope). The current user's own
    # records are always included — under every scope, including "self" and
    # an unresolvable one (which reaches nobody else).
    def filter_by_data_scope(relation, *permissions, user_id_column: :user_id)
      ApplicationPolicy.assert_permissions!(permissions)
      employee_ids = EmployeeScope.new(user).for_permissions(*permissions).select(:id)
      relation.where(user_id_column => employee_ids)
              .or(relation.where(user_id_column => user.id))
    end

    # Branch-based equivalent of #filter_by_data_scope, for records scoped by
    # branch (expenses, custody, deposits, laundry, …). An all-branches grant
    # (and the owner) passes the relation through unchanged, so business-level
    # (NULL-branch) records stay visible; otherwise only the granted branches.
    # The user's own records are always included (own_column, e.g.
    # :created_by_id or :user_id); pass own_column: nil to skip that union.
    def filter_by_branch_scope(relation, *permissions, branch_column: :branch_id, own_column: :created_by_id)
      ApplicationPolicy.assert_permissions!(permissions)
      grant = BranchScope.new(user).grant(*permissions)
      return relation if grant.all?

      filtered = relation.where(branch_column => grant.branch_ids)
      if own_column && relation.klass.column_names.include?(own_column.to_s)
        filtered = filtered.or(relation.where(own_column => user.id))
      end
      filtered
    end
  end

  # Guards the scope helpers against the pre-2026-12-06 call shape, which
  # passed a scope VALUE ("branch", "business", :default, …) instead of the
  # permission(s) — a silent misuse would resolve to the wrong grant.
  def self.assert_permissions!(permissions)
    BranchScope.assert_permissions!(permissions)
  end

  protected

  # Primarily for Scope subclasses; also used directly in a handful of DR-domain
  # action methods that need to bypass an *identity* gate (not a permission
  # gate — `can?` already covers those) for the business owner, e.g.
  # TillDepositPolicy#create?, TillHandoverPolicy#accept?/#reject?.
  def owner? = user.owner?

  def can?(permission) = user.can?(permission)

  def same_business?(target = record)
    if target.respond_to?(:business_id) && target.business_id.present?
      target.business_id == user.business_id
    else
      # Class-level or unsaved records with no business_id: owners always pass.
      user.owner?
    end
  end

  # ── Branch write-scope enforcement (shared by branch-scoped policies) ─────
  # The Scope classes limit what a user can SEE; these limit what a user can
  # WRITE: a record attributed to a branch outside the permission's branch
  # scope is refused even though the permission is held. `permissions` is an
  # ordered, most-specific-first list; the first one the user holds decides,
  # with its own scope (OrganizationAccess::BranchAccess). Owners and an
  # all-branches grant authorize any branch of the business.

  # Single-branch records. allow_nil: true treats a NULL branch as allowed
  # (e.g. a user-held custody account with no branch); otherwise a NULL branch
  # needs an all-branches grant.
  def branch_within_scope?(branch_id, *permissions, allow_nil: false)
    grant = BranchScope.new(user).grant(*permissions)
    return true if grant.all?
    return allow_nil if branch_id.nil?

    grant.includes?(branch_id)
  end

  # Multi-branch records (shared expense / recurring expense with allocations).
  # Every attributed branch must be in scope; an empty set needs an
  # all-branches grant (business-level, branch-less records).
  def branches_within_scope?(branch_ids, *permissions)
    grant = BranchScope.new(user).grant(*permissions)
    return true if grant.all?

    branch_ids = Array(branch_ids).compact
    return false if branch_ids.empty?

    (branch_ids - grant.branch_ids).empty?
  end

  # Whether `permissions` reach every branch of the business (owner or an
  # all-branches grant) — the replacement for the retired `== "business"` checks.
  def all_branches_for?(*permissions)
    BranchScope.new(user).all_branches?(*permissions)
  end
end
