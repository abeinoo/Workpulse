module OrganizationAccess
  # Removes the RETIRED inventory permissions (PermissionRole::RETIRED_PERMISSIONS)
  # from saved roles — owner decision 2026-11-28. Prepared, run only with the
  # owner's explicit approval (lib/tasks/retired_permissions.rake).
  #
  #   report(scope:)  read-only: every affected role, the retired permission
  #                   values it holds, their stored scope values and their
  #                   Selected Warehouses rows. Changes nothing.
  #   call!(scope:)   ONE transaction for all affected roles: per role, drops
  #                   exactly the retired values from `permissions` and their
  #                   keys from `permission_scopes`, deletes exactly their
  #                   selection rows (RoleWarehouseScopes.remove_retired_rows!),
  #                   and writes one "retired_permissions_removed" audit entry
  #                   (fail-closed, in the business owner's name, marked as a
  #                   system cleanup). Any failure rolls everything back.
  #
  # Active permissions, their scope values and selection rows, every other
  # column, roles, users and audit history are never touched. Columns are
  # written directly (update_columns): the cleanup changes only the retired
  # values and must not fail on, or rewrite, unrelated data of an old role.
  # Idempotent — a second run finds nothing.
  class RetiredPermissionCleanup
    include AuditLoggable

    AUDIT_ACTION = "retired_permissions_removed".freeze

    Entry = Struct.new(:role_id, :business_id, :role_name, :permissions, :scopes, :scope_rows, keyword_init: true)
    Result = Struct.new(:ok, :entries, :error, keyword_init: true) { def ok? = ok }

    def self.report(scope: PermissionRole.all) = new(scope).report
    def self.call!(scope: PermissionRole.all) = new(scope).call!

    def initialize(scope)
      @scope = scope
    end

    def report
      affected_roles.map { |role| entry_for(role) }.select { |entry| entry.permissions.any? || entry.scopes.any? || entry.scope_rows.any? }
    end

    def call!
      entries = []
      PermissionRole.transaction do
        report.each do |entry|
          role = PermissionRole.lock.find(entry.role_id)
          retired = PermissionRole::RETIRED_PERMISSIONS
          before = { "permissions" => Array(role.permissions), "permission_scopes" => role.permission_scopes.to_h }
          role.update_columns(permissions: before["permissions"] - retired,
                              permission_scopes: before["permission_scopes"].except(*retired))
          removed_rows = RoleWarehouseScopes.remove_retired_rows!(role: role)
          log_audit!(actor: audit_actor!(role), auditable: role, action: AUDIT_ACTION,
                     changes: { "permissions" => [ entry.permissions, [] ], "permission_scopes" => [ entry.scopes, {} ] },
                     metadata: { business_id: role.business_id, role_name: role.name, system_cleanup: true,
                                 removed_scope_rows: removed_rows })
          entries << entry
        end
      end
      Result.new(ok: true, entries: entries)
    rescue ActiveRecord::ActiveRecordError, AuditLoggable::AuditWriteFailed, ArgumentError => e
      Result.new(ok: false, entries: [], error: "#{e.class}: #{e.message}")
    end

    private

    def affected_roles
      retired = PermissionRole::RETIRED_PERMISSIONS
      with_values = @scope.where("permissions ?| array[:retired] OR permission_scopes ?| array[:retired]", retired: retired)
      # A role can also hold stale selection rows of a retired permission
      # without the value itself (an admin task: one small query per role).
      with_rows = @scope.to_a.select { |role| RoleWarehouseScopes.retired_rows_for(role: role).any? }.map(&:id)
      PermissionRole.where(id: with_values.select(:id)).or(PermissionRole.where(id: with_rows)).order(:business_id, :id)
    end

    def entry_for(role)
      retired = PermissionRole::RETIRED_PERMISSIONS
      Entry.new(role_id: role.id, business_id: role.business_id, role_name: role.name,
                permissions: Array(role.permissions) & retired,
                scopes: role.permission_scopes.to_h.slice(*retired),
                scope_rows: RoleWarehouseScopes.retired_rows_for(role: role))
    end

    # The audit entry needs an actor: the business owner, the only user with
    # authority over every role (the entry is marked system_cleanup).
    def audit_actor!(role)
      role.business.owner || raise(ArgumentError, "business #{role.business_id} has no owner to attribute the cleanup to")
    end
  end
end
