module OrganizationAccess
  # THE resolver for branch-level access (2026-12-06): which branches may this
  # user reach through a permission? Every branch- and employee-scoped decision
  # (EmployeeScope, BranchScope, ApplicationPolicy's filter_by_* /
  # *_within_scope? helpers, controllers that pick branches) goes through here,
  # so one rule applies everywhere. Permission Roles are the single source of
  # truth: nothing is derived from branch records or management assignments.
  #
  #   BranchAccess.for(user, :approve_requests, :view_requests, :view_employees)
  #
  # Permissions are given most-specific first; the FIRST branch-scopable one
  # (PermissionRole::SCOPABLE_PERMISSIONS) the user holds decides, with ITS OWN
  # scope (a scope is never borrowed from, merged with or widened by another
  # permission). A listed permission that cannot carry a branch scope (e.g.
  # adjust_towel_balances before :view_towel_balances) is skipped, as it was
  # when it simply had no configured scope:
  #   owner                 every branch of their business (the one exemption)
  #   all_branches          every branch of the user's business, and its
  #                         business-level (branch-less) records
  #   current_shift_branch  the branch of the user's applicable shift on the
  #                         current business day — User#effective_branch_on with
  #                         BusinessDay.current, the same resolution the
  #                         Branch Warehouse scope uses. It must be an ACTIVE
  #                         branch of the user's own business; otherwise none.
  #   selected_branches     the role's permission_role_branch_scopes rows for that
  #                         permission, branches of the user's business only. An
  #                         empty list is no branch. A selected branch that has
  #                         since been deactivated stays readable (its history);
  #                         writes to an inactive branch are refused by the
  #                         workflows themselves (BUG-029).
  #   self                  no branch — own records only (callers add those)
  #   anything else         no branch: no permission held, no role, a missing
  #                         scope, a retired value (branch/area/business) or an
  #                         unknown string. Never a fallback to more access.
  #
  # Cross-business access is impossible: every branch id returned belongs to
  # user.business_id.
  class BranchAccess
    Grant = Data.define(:permission, :scope, :branch_ids) do
      # Every branch of the business, plus business-level records.
      def all? = branch_ids == :all

      def includes?(branch_id) = all? || (!branch_id.nil? && branch_ids.include?(branch_id))

      def self_scope? = scope == PermissionRole::SELF_SCOPE
      def selected_branches? = scope == PermissionRole::SELECTED_BRANCHES

      # The explicit branch ids (never :all) — callers that need a list for an
      # all-branches grant ask BranchAccess.branch_ids instead.
      def ids = all? ? raise(ArgumentError, "an all-branches grant has no finite id list here") : branch_ids
    end

    NONE = Grant.new(permission: nil, scope: nil, branch_ids: []).freeze

    # Values that are scopes, never permissions — the scope helpers refuse them
    # (the pre-2026-12-06 call shape passed a scope value instead of permissions).
    NOT_A_PERMISSION = (PermissionRole::SCOPE_OPTIONS + PermissionRole::LEGACY_SCOPE_VALUES + %w[default]).freeze

    def self.assert_permissions!(permissions)
      names = Array(permissions).flatten.compact.map(&:to_s)
      raise ArgumentError, "name the permission(s) the scope is about" if names.empty?

      misuse = names & NOT_A_PERMISSION
      raise ArgumentError, "pass permissions, not scope values (#{misuse.join(', ')})" if misuse.any?
    end

    class << self
      def for(user, *permissions)
        new(user).grant(*permissions)
      end

      # Array of branch ids (an all-branches grant expands to every branch of
      # the business, active or not).
      def branch_ids(user, *permissions)
        grant = self.for(user, *permissions)
        grant.all? ? Branch.where(business_id: user.business_id).pluck(:id) : grant.branch_ids
      end

      # The scope value that decides `permissions` for `user`, or nil.
      def scope_for(user, *permissions)
        self.for(user, *permissions).scope
      end

      # Whether `permissions` reach every branch of the business (the owner, or
      # an All Branches scope on the deciding permission) — the same decision
      # as self.for(...).all?, without resolving any branch list (no shift or
      # Selected Branches lookup: the answer depends on the scope alone).
      def all_branches?(user, *permissions)
        new(user).all_branches?(*permissions)
      end

      # { permission => Grant } for several permissions, each decided on its
      # own exactly as self.for(user, permission), sharing ONE Current Shift
      # Branch resolution and ONE Selected Branches query between them — for
      # screens that need the user's reach for many permissions at once
      # (Role Edit's branch options).
      def grants(user, permissions)
        new(user).grants(permissions)
      end

      # The branch of the user's applicable shift today (business day), if it is
      # an active branch of their own business — else nil. The one definition
      # of "Current Shift Branch".
      def current_shift_branch(user)
        business = user&.business
        return nil if business.nil?

        branch = user.effective_branch_on(BusinessDay.current(context: business))
        branch if branch && branch.business_id == user.business_id && branch.active?
      end
    end

    def initialize(user)
      @user = user
    end

    def grant(*permissions)
      decision = decide(permissions)
      return decision if decision.is_a?(Grant)

      role, permission, scope = decision
      Grant.new(permission: permission, scope: scope, branch_ids: resolve(role, permission, scope))
    end

    def all_branches?(*permissions)
      decision = decide(permissions)
      return decision.all? if decision.is_a?(Grant)

      _role, permission, scope = decision
      valid_scope?(permission, scope) && scope == PermissionRole::ALL_BRANCHES
    end

    def grants(permissions)
      permissions.map(&:to_s).uniq.to_h do |permission|
        decision = decide([ permission ])
        next [ permission, decision ] if decision.is_a?(Grant)

        role, perm, scope = decision
        [ permission, Grant.new(permission: perm, scope: scope, branch_ids: resolve(role, perm, scope, batch: true)) ]
      end
    end

    private

    # Either a finished Grant (owner, or no usable role / permission) or
    # [role, deciding permission, its stored scope]. The ONE place the
    # deciding permission is chosen: the first branch-scopable one held.
    def decide(permissions)
      requested = permissions.flatten.compact.map(&:to_s)
      raise ArgumentError, "name the permission(s) this branch access is about" if requested.empty?
      return NONE if @user.nil? || @user.business_id.nil?
      return Grant.new(permission: requested.first, scope: PermissionRole::ALL_BRANCHES, branch_ids: :all) if @user.owner?

      role = @user.permission_role
      return NONE if role.nil?

      permission = requested.find { |perm| PermissionRole.branch_scopable?(perm) && role.has_permission?(perm) }
      return NONE if permission.nil?

      [ role, permission, role.scope_for(permission) ]
    end

    def valid_scope?(permission, scope)
      scope.present? && PermissionRole.scope_options_for(permission).include?(scope)
    end

    # batch: true shares the shift branch and the Selected Branches rows
    # across calls on this instance (#grants) — same values, fewer queries.
    def resolve(role, permission, scope, batch: false)
      return [] unless valid_scope?(permission, scope)

      case scope
      when PermissionRole::ALL_BRANCHES         then :all
      when PermissionRole::CURRENT_SHIFT_BRANCH then Array((batch ? shift_branch_once : self.class.current_shift_branch(@user))&.id)
      when PermissionRole::SELECTED_BRANCHES    then batch ? selected_rows_once(role).fetch(permission, []) : selected_branch_ids(role, permission)
      else []
      end
    end

    def shift_branch_once
      return @shift_branch if defined?(@shift_branch)

      @shift_branch = self.class.current_shift_branch(@user)
    end

    # { permission => [branch_id] } of the role's Selected Branches rows.
    def selected_rows_once(role)
      @selected_rows ||= selected_rows(role).pluck(:permission, :branch_id)
                                            .group_by(&:first).transform_values { |pairs| pairs.map(&:last).sort }
    end

    def selected_branch_ids(role, permission)
      selected_rows(role).where(permission: permission).order(:branch_id).pluck(:branch_id)
    end

    def selected_rows(role)
      PermissionRoleBranchScope.where(business_id: @user.business_id, permission_role_id: role.id)
                               .joins(:branch).where(branches: { business_id: @user.business_id })
    end
  end
end
