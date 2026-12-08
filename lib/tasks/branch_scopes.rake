# Legacy role → new branch scope migration (2026-12-06). The retired general
# scope values (branch / area / business) and unset scopes are NEVER mapped
# automatically: they resolve to no branch access until a role is migrated.
#
# 1. REPORT (read-only): per role, its holders, each held scopable permission
#    with its stored value, each holder's reach under the old rules and under
#    every new scope, with expansion / reduction. Markdown on stdout.
#      bin/rails organization_access:branch_scopes:report
#      BUSINESS_IDS=2 bin/rails organization_access:branch_scopes:report > role_scope_report.md
#
# 2. APPLY (ONLY after the owner approved the per-role decisions): a YAML file
#      <role_id>:
#        <permission>: { scope: current_shift_branch }
#        <permission>: { scope: selected_branches, branch_ids: [3, 5] }
#    Every non-valid scope of a role must be decided, or the role is skipped
#    (stays fail-closed). Saved through the audited role save in the owner's name.
#      CONFIRM=APPLY_APPROVED_BRANCH_SCOPES DECISIONS=path/to/decisions.yml \
#        bin/rails organization_access:branch_scopes:apply
namespace :organization_access do
  namespace :branch_scopes do
    ids = ->(name) { ENV[name].to_s.split(",").map(&:strip).reject(&:empty?).map(&:to_i) }

    desc "Read-only: per-role impact of the branch scope redesign (old vs new reach per holder)"
    task report: :environment do
      entries = OrganizationAccess::LegacyBranchScopeMigration.report(business_ids: ids.call("BUSINESS_IDS").presence)
      puts OrganizationAccess::LegacyBranchScopeReport.render(entries)
    end

    desc "Applies owner-approved per-role branch scope decisions. Needs CONFIRM=APPLY_APPROVED_BRANCH_SCOPES and DECISIONS=file.yml"
    task apply: :environment do
      unless ENV["CONFIRM"] == "APPLY_APPROVED_BRANCH_SCOPES"
        abort "Refusing: set CONFIRM=APPLY_APPROVED_BRANCH_SCOPES only after the owner approved the per-role report."
      end
      path = ENV["DECISIONS"].to_s
      abort "Refusing: DECISIONS=path/to/decisions.yml is required." if path.empty? || !File.exist?(path)

      decisions = YAML.safe_load_file(path) || {}
      abort "Refusing: the decisions file is empty." if decisions.empty?

      result = OrganizationAccess::LegacyBranchScopeMigration.apply!(
        decisions: decisions, actor_for: ->(role) { role.business.owner }
      )
      puts "Migrated #{result.migrated.size} role(s): #{result.migrated.join(', ')}"
      puts "Skipped #{result.skipped.size} role(s) (they stay fail-closed):"
      result.skipped.each { |role_id, why| puts "  role #{role_id}: #{why.inspect}" }
    end
  end
end
