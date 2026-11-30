# Retired inventory permissions (PermissionRole::RETIRED_PERMISSIONS) on saved
# roles — owner decision 2026-11-28. The report is read-only. The cleanup
# changes saved role data and runs ONLY with the owner's explicit approval for
# that database: it refuses unless CONFIRM=REMOVE_RETIRED_PERMISSIONS is set.
#
#   bin/rails organization_access:retired_permissions:report
#   CONFIRM=REMOVE_RETIRED_PERMISSIONS bin/rails organization_access:retired_permissions:cleanup
namespace :organization_access do
  namespace :retired_permissions do
    desc "Read-only: roles still holding retired inventory permissions, their scope values and selection rows"
    task report: :environment do
      entries = OrganizationAccess::RetiredPermissionCleanup.report
      puts "Retired permissions: #{OrganizationAccess::PermissionCatalog.retired_permissions.join(', ')}"
      puts "Affected roles: #{entries.size}"
      entries.each do |e|
        puts "  business #{e.business_id} · role #{e.role_id} (#{e.role_name}) · permissions #{e.permissions.inspect} · " \
             "scopes #{e.scopes.inspect} · selection rows #{e.scope_rows.inspect}"
      end
    end

    desc "Removes retired inventory permissions from saved roles (transactional, audited). Needs CONFIRM=REMOVE_RETIRED_PERMISSIONS"
    task cleanup: :environment do
      abort "Refusing: set CONFIRM=REMOVE_RETIRED_PERMISSIONS after reviewing the report and getting approval." unless ENV["CONFIRM"] == "REMOVE_RETIRED_PERMISSIONS"

      result = OrganizationAccess::RetiredPermissionCleanup.call!
      abort "Cleanup failed and was rolled back: #{result.error}" unless result.ok?

      puts "Cleaned #{result.entries.size} role(s): #{result.entries.map(&:role_id).join(', ')}"
      remaining = OrganizationAccess::RetiredPermissionCleanup.report
      abort "Verification failed: #{remaining.size} role(s) still affected" if remaining.any?
      puts "Verified: no role holds a retired permission."
    end
  end
end
