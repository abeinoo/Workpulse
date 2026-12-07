module OrganizationAccess
  # Legacy role → new branch scope migration (2026-12-06). The retired general
  # scope values (branch / area / business, and unset — the manager-based
  # default) are NEVER mapped automatically: until a role is migrated with the
  # owner's per-role approval, each such permission resolves to no branch
  # (BranchAccess fails closed).
  #
  #   report(business_ids:)  READ-ONLY. Per role: its holders, every held
  #     scopable permission with its stored value, what EACH holder could
  #     actually reach under the OLD code (OrganizationAccess::LegacyBranchAccessRules:
  #     managed / area-managed branches, laundry shift branches, own shift days
  #     with their dates, fail-open "everything", scopes no old check read —
  #     manager assignments rebuilt from branches.branch_manager_id /
  #     area_manager_id while those columns exist, else from the
  #     "branch_manager_assignments_retired" audit snapshot; shift data through
  #     the membership contract), and per holder what each new scope would give
  #     (preserves / expands / reduces). A Selected Branches list is suggested
  #     only when one list preserves every holder. Changes nothing.
  #
  #   apply!(decisions:, actor:)  ONLY with the owner's approval of the report
  #     (lib/tasks/branch_scopes.rake, CONFIRM=yes). decisions:
  #       { role_id => { permission => { "scope" => value, "branch_ids" => [..] } } }
  #     A role is migrated only when EVERY one of its held scopable permissions
  #     whose stored value is not a valid new scope has a decision; otherwise it
  #     is skipped and stays fail-closed. Each migrated role is saved through
  #     the audited role save (RoleScopeSave — validations, owner-only All
  #     Branches, branch checks, "branch_scopes_update" entry) in the owner's
  #     name, plus one "legacy_branch_scopes_migrated" entry. No other role,
  #     permission or warehouse scope is touched.
  class LegacyBranchScopeMigration
    extend AuditLoggable

    AUDIT_ACTION    = "legacy_branch_scopes_migrated".freeze
    SNAPSHOT_ACTION = "branch_manager_assignments_retired".freeze
    CANDIDATES      = PermissionRole::SCOPE_OPTIONS

    Holder = Struct.new(:user_id, :name, :active, :current_shift_branch_id, keyword_init: true)
    Permission = Struct.new(:permission, :stored, :status, :old_access, :candidates, keyword_init: true)
    Entry = Struct.new(:business_id, :role_id, :role_name, :role_type, :holders, :permissions, keyword_init: true) do
      def needs_decision = permissions.reject { _1.status == :valid }
    end
    Result = Struct.new(:migrated, :skipped, keyword_init: true)

    class << self
      def report(business_ids: nil)
        roles = PermissionRole.order(:business_id, :id)
        roles = roles.where(business_id: business_ids) if business_ids
        roles.includes(:users).map { |role| entry_for(role) }
      end

      def apply!(decisions:, actor_for:)
        migrated = []
        skipped  = {}
        decisions.each do |role_id, by_permission|
          role = PermissionRole.find_by(id: role_id.to_i)
          next skipped[role_id.to_i] = :unknown_role if role.nil?

          actor = actor_for.call(role)
          next skipped[role.id] = :no_owner if actor.nil? || !actor.owner? || actor.business_id != role.business_id

          by_permission = by_permission.to_h.transform_keys(&:to_s)
          undecided = pending_permissions(role) - by_permission.keys
          next skipped[role.id] = { undecided: undecided } if undecided.any?

          outcome = migrate_role!(role, by_permission, actor)
          outcome == true ? migrated << role.id : skipped[role.id] = outcome
        end
        Result.new(migrated: migrated, skipped: skipped)
      end

      # Held scopable permissions whose stored value is not a valid new scope.
      def pending_permissions(role)
        (Array(role.permissions) & PermissionRole::SCOPABLE_PERMISSIONS).reject do |perm|
          PermissionRole.scope_options_for(perm).include?(role.scope_for(perm))
        end
      end

      private

      def migrate_role!(role, by_permission, actor)
        scopes  = (role.permission_scopes || {}).to_h
        lists   = RoleBranchScopes.selections_for(role: role)
        before  = scopes.slice(*by_permission.keys)
        by_permission.each do |perm, decision|
          decision = decision.to_h.transform_keys(&:to_s)
          scopes[perm] = decision["scope"].to_s
          lists[perm]  = Array(decision["branch_ids"]).map(&:to_i) if decision["scope"].to_s == PermissionRole::SELECTED_BRANCHES
        end
        result = UpdateRole.new(role.id, actor: actor, attributes: { permission_scopes: scopes },
                                         warehouse_scopes: RoleWarehouseScopes.selections_for(role: role),
                                         branch_scopes: lists).call
        return result.record.errors.full_messages unless result.ok?

        log_audit!(actor: actor, auditable: role, action: AUDIT_ACTION,
                   changes: { "scopes" => by_permission.keys.to_h { |perm| [ perm, [ before[perm], scopes[perm] ] ] } },
                   metadata: { business_id: role.business_id, role_name: role.name, approved_decisions: by_permission })
        true
      rescue AuditLoggable::AuditWriteFailed => e
        [ e.message ]
      end

      def entry_for(role)
        business   = role.business
        branch_ids = Branch.where(business_id: role.business_id).order(:id).pluck(:id)
        managers   = manager_assignments(role.business_id)
        context    = LegacyBranchAccessRules::Context.new(
          branch_ids: branch_ids,
          area_manager_by_branch: managers.select { _1[:area_manager_id] }.to_h { [ _1[:branch_id], _1[:area_manager_id] ] }
        )
        users   = role.users.sort_by(&:id)
        facts   = users.to_h { |user| [ user.id, legacy_holder(user, managers) ] }
        holders = users.map do |user|
          Holder.new(user_id: user.id, name: user.full_name, active: user.active?,
                     current_shift_branch_id: BranchAccess.current_shift_branch(user)&.id)
        end
        stored_scopes = (role.permission_scopes || {}).to_h
        perms = (Array(role.permissions) & PermissionRole::SCOPABLE_PERMISSIONS).sort.map do |perm|
          stored = role.scope_for(perm)
          status = if stored.nil? then :missing
          elsif PermissionRole.scope_options_for(perm).include?(stored) then :valid
          elsif PermissionRole::LEGACY_SCOPE_VALUES.include?(stored) then :legacy
          else :invalid
          end
          old = holders.to_h do |h|
            [ h.user_id, LegacyBranchAccessRules.reach(perm, scopes: stored_scopes, holder: facts[h.user_id], context: context) ]
          end
          Permission.new(permission: perm, stored: stored, status: status, old_access: old,
                         candidates: candidates_for(perm, holders, old, branch_ids))
        end
        Entry.new(business_id: business.id, role_id: role.id, role_name: role.name, role_type: role.role_type,
                  holders: holders, permissions: perms)
      end

      # The facts the legacy rules need about one holder: their old manager
      # assignments, today's assignment branches (calendar day, as the old
      # BranchMembership.current_branch_ids) and their full assignment history
      # (branch + date range) — all read through the membership contract.
      def legacy_holder(user, managers)
        LegacyBranchAccessRules::Holder.new(
          user_id: user.id,
          managed_ids: managers.select { _1[:branch_manager_id] == user.id }.map { _1[:branch_id] },
          area_ids: managers.select { _1[:area_manager_id] == user.id }.map { _1[:branch_id] },
          shift_branch_ids: MembershipProvider.current_branch_ids(user),
          history: MembershipProvider.assignment_branch_history(user)
        )
      end

      # Each new scope's reach per holder, compared with that holder's ACTUAL
      # old reach. Selected Branches is offered with a list only when ONE list
      # reproduces every holder's old branch reach — never a union that would
      # widen some holders (for own-shift-days reconciliation access that list
      # is empty: the new scope keeps own shift days by itself).
      def candidates_for(perm, holders, old, branch_ids)
        own_days_kept = PermissionRole::OWN_SHIFT_DAYS_SCOPE_PERMISSIONS.include?(perm)
        list = single_preserving_list(old.values)
        PermissionRole.scope_options_for(perm).to_h do |scope|
          per_holder = holders.to_h do |h|
            new_reach =
              case scope
              when PermissionRole::ALL_BRANCHES         then :all
              when PermissionRole::CURRENT_SHIFT_BRANCH then Array(h.current_shift_branch_id)
              when PermissionRole::SELECTED_BRANCHES    then list || :no_single_list
              else []
              end
            [ h.user_id, { reach: new_reach, **verdict(old[h.user_id], new_reach, branch_ids, own_days_kept: own_days_kept) } ]
          end
          [ scope, { selected_branch_ids: (list if scope == PermissionRole::SELECTED_BRANCHES), holders: per_holder } ]
        end
      end

      # The one Selected Branches list reproducing every holder's old branch
      # reach, or nil when none does (holders differ, or someone had all).
      def single_preserving_list(reaches)
        return [] if reaches.empty?
        return nil if reaches.any? { _1.all? || _1.kind == :no_effect }

        lists = reaches.map { _1.kind == :own_shift_days ? [] : _1.branch_ids }.uniq
        lists.one? ? lists.first : nil
      end

      # :preserves / :expands / :reduces / :mixed / :no_effect / :not_offered,
      # with the branches gained and lost. Own shift days (reconciliation) count
      # as kept on both sides when the new scope keeps them.
      def verdict(old_reach, new_reach, branch_ids, own_days_kept:)
        return { verdict: :no_effect, gained: [], lost: [] } if old_reach.kind == :no_effect
        return { verdict: :not_offered, gained: [], lost: [] } if new_reach == :no_single_list

        old_all = old_reach.all?
        new_all = new_reach == :all
        old_set = old_all ? branch_ids : (old_reach.kind == :own_shift_days ? [] : old_reach.branch_ids)
        new_set = new_all ? branch_ids : Array(new_reach)
        gained  = (new_set - old_set).sort
        lost    = (old_set - new_set).sort
        lost   |= old_reach.branch_ids if old_reach.kind == :own_shift_days && !own_days_kept
        lost.sort!
        business_level_lost   = old_all && !new_all
        business_level_gained = new_all && !old_all
        expands = gained.any? || business_level_gained
        reduces = lost.any? || business_level_lost
        v = if expands && reduces then :mixed
        elsif expands then :expands
        elsif reduces then :reduces
        else :preserves
        end
        { verdict: v, gained: gained, lost: lost, fail_open_closed: old_reach.kind == :all_fail_open && !new_all }
      end

      # [{ branch_id:, branch_manager_id:, area_manager_id: }] — the live columns
      # while they exist, else the retirement audit snapshot.
      def manager_assignments(business_id)
        if Branch.column_names.include?("branch_manager_id")
          Branch.where(business_id: business_id).pluck(:id, :branch_manager_id, :area_manager_id)
                .map { |id, bm, am| { branch_id: id, branch_manager_id: bm, area_manager_id: am } }
        else
          AuditLog.where(business_id: business_id, action: SNAPSHOT_ACTION, auditable_type: "Branch")
                  .pluck(:auditable_id, :metadata).map do |id, meta|
                    { branch_id: id, branch_manager_id: meta["branch_manager_id"], area_manager_id: meta["area_manager_id"] }
                  end
        end
      end
    end
  end
end
