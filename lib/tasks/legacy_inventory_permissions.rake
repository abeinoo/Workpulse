# Retired inventory permissions view_inventory and manage_product_availability
# (owner decision 2026-11-29): the application no longer recognizes them.
#
# 1. REPORT (read-only): every role still holding them — what it loses, what an
#    approved grant would add (each replacement with a copy of the retired
#    key's own scope), operations left without their View, and blockers.
#      bin/rails organization_access:legacy_inventory_permissions:report
#      BUSINESS_IDS=2 AVAILABILITY_ROLE_IDS=7 bin/rails organization_access:legacy_inventory_permissions:report
#
# 2. OPTIONAL GRANT (owner-approved roles only; before step 3, which deletes
#    the scopes it copies): grants the replacements and drops the retired keys
#    from those roles. Refuses without CONFIRM and ROLE_IDS.
#      CONFIRM=GRANT_LEGACY_INVENTORY_REPLACEMENTS ROLE_IDS=4 [AVAILABILITY_ROLE_IDS=7] \
#        bin/rails organization_access:legacy_inventory_permissions:grant
#
# 3. REMOVAL from every role (granted or not) — the retired-permission cleanup:
#      bin/rails organization_access:retired_permissions:report
#      CONFIRM=REMOVE_RETIRED_PERMISSIONS bin/rails organization_access:retired_permissions:cleanup
namespace :organization_access do
  namespace :legacy_inventory_permissions do
    ids = ->(name) { ENV[name].to_s.split(",").map(&:strip).reject(&:empty?).map(&:to_i) }

    print_entry = lambda do |e|
      puts "business #{e.business_id} · role #{e.role_id} (#{e.role_name}) · #{e.user_count} user(s)" \
           "#{' · GRANT BLOCKED' if e.blocked?}"
      e.legacy.each { |key, v| puts "  holds #{key}: #{v[:held] ? 'granted' : 'stale data only'} · scope #{v[:scope].inspect} · warehouses #{v[:warehouse_ids].inspect}" }
      e.loses.each { puts "  LOSES:    #{_1}" }
      e.mappings.each do |m|
        puts "  #{m.action == :add ? 'GAIN (if granted)' : 'KEEPS'} #{m.permission}: scope #{m.scope.inspect} warehouses #{m.warehouse_ids.inspect}" \
             "#{' (narrows)' if m.narrows}"
      end
      e.gaps_without_grant.each { puts "  WITHOUT GRANT, NEEDS: #{_1}" }
      e.narrowing.each  { puts "  NARROWS:  #{_1}" }
      e.broadening.each { puts "  BROADENS: #{_1}" }
      e.blockers.each   { puts "  BLOCKED:  #{_1}" }
    end

    desc "Read-only: roles still holding view_inventory / manage_product_availability, their losses and proposed grants"
    task report: :environment do
      entries = OrganizationAccess::LegacyInventoryPermissionMigration.report(
        business_ids: ids.call("BUSINESS_IDS").presence, availability_decisions: ids.call("AVAILABILITY_ROLE_IDS")
      )
      puts "Retired keys: #{OrganizationAccess::LegacyInventoryPermissionMigration::KEYS.join(', ')}"
      puts "Affected roles: #{entries.size} (grant blocked: #{entries.count(&:blocked?)})"
      entries.each(&print_entry)
    end

    desc "Grants the replacements to the named roles (audited, per role). Needs CONFIRM=GRANT_LEGACY_INVENTORY_REPLACEMENTS and ROLE_IDS"
    task grant: :environment do
      unless ENV["CONFIRM"] == "GRANT_LEGACY_INVENTORY_REPLACEMENTS"
        abort "Refusing: set CONFIRM=GRANT_LEGACY_INVENTORY_REPLACEMENTS after reviewing the report and getting approval."
      end
      role_ids = ids.call("ROLE_IDS")
      abort "Refusing: name the roles (ROLE_IDS=1,2)." if role_ids.empty?

      result = OrganizationAccess::LegacyInventoryPermissionMigration.grant!(
        role_ids: role_ids, availability_role_ids: ids.call("AVAILABILITY_ROLE_IDS")
      )
      puts "Granted #{result.applied.size} role(s): #{result.applied.map(&:role_id).join(', ')}"
      puts "Skipped #{result.skipped.size} role(s):"
      result.skipped.each(&print_entry)
    end
  end
end
