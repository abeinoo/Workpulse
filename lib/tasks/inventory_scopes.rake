# READ-ONLY deployment audit of inventory warehouse scopes on saved roles
# (OrganizationAccess::InventoryScopeAudit). Run it BEFORE deploying the
# per-permission scope redesign, and again after: a held warehouse-scopable
# inventory permission without a valid scope reaches NO warehouse.
#
#   bin/rails organization_access:inventory_scopes:report
#   BUSINESS_IDS=2,5 bin/rails organization_access:inventory_scopes:report
#
# Safe by design: one READ ONLY database transaction, always rolled back (any
# write raises); it assigns no scope and updates no role. Every gap it lists
# is a decision for the business — set the scope in Role Edit.
namespace :organization_access do
  namespace :inventory_scopes do
    desc "Read-only: roles whose inventory permissions reach no warehouse (missing / invalid / empty scopes), with warnings"
    task report: :environment do
      ids = ENV["BUSINESS_IDS"].to_s.split(",").map(&:strip).reject(&:empty?).map(&:to_i).presence
      entries = OrganizationAccess::InventoryScopeAudit.read_only_report(business_ids: ids)

      puts "Roles with warehouse-scoped inventory permissions: #{entries.size}"
      puts "Roles needing a scope decision (a permission reaches no warehouse): #{entries.count(&:needs_decision?)}"
      entries.each do |e|
        flag = e.needs_decision? ? "NEEDS DECISION" : "ok"
        puts "\nbusiness #{e.business_id} · role #{e.role_id} (#{e.role_name}) · #{e.user_count} user(s) · #{flag}"
        e.findings.each do |f|
          detail = f.scope == "selected_warehouses" ? " warehouses=#{f.warehouse_ids.inspect}" : ""
          puts "  #{f.reaches_nothing? ? 'NO ACCESS' : 'ok       '} #{f.permission}: #{f.status} (scope #{f.scope.inspect})#{detail}"
        end
        e.warnings.each { puts "  WARNING   #{_1}" }
      end
    end
  end
end
