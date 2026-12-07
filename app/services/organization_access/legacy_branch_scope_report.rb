module OrganizationAccess
  # Renders LegacyBranchScopeMigration.report as Markdown for the owner's
  # per-role review. Read-only. One section per business; per role and per
  # group of pending permissions that behaved the same, one row PER HOLDER:
  #   * the VERIFIED old reach and how it came about
  #     (OrganizationAccess::LegacyBranchAccessRules, reproducing main 7ad028ab);
  #   * for each candidate new scope, what that holder would reach and whether
  #     that preserves, expands or reduces their access.
  # Old access and proposals are kept apart; nothing is mapped automatically.
  module LegacyBranchScopeReport
    VERDICTS = { preserves: "preserves", expands: "EXPANDS", reduces: "REDUCES", mixed: "EXPANDS+REDUCES",
                 no_effect: "no effect (scope not read)", not_offered: "no single list preserves every holder" }.freeze

    module_function

    def render(entries)
      business_ids = entries.map(&:business_id).uniq
      names     = Branch.where(business_id: business_ids).pluck(:id, :name).to_h
      business  = Business.where(id: business_ids).pluck(:id, :name).to_h
      branch    = ->(id) { "#{names[id] || '?'} (##{id})" }
      list      = ->(ids) { ids.empty? ? "— none —" : ids.map(&branch).join(", ") }

      out = []
      out << "# Branch scope migration — per-role impact report"
      out << ""
      out << "Generated #{Time.current.iso8601}. Read-only; nothing is mapped automatically. Every permission marked"
      out << "**DECISION REQUIRED** grants NO branch access after deploy until the owner approves a scope for it."
      out << ""
      out << "**Verified old access** reproduces the code in force before the redesign (main 7ad028ab): manager"
      out << "assignments, laundry shift branches, the own-shift-days reconciliation fallback (branch AND date), the"
      out << "fail-open of unset reconciliation / deposit-balance / bank-dispute scopes, and the fall-through of"
      out << "multi-permission checks. **Proposed scopes** and their impact are shown per holder, separately."
      out << ""
      entries.group_by(&:business_id).each do |business_id, roles|
        out << "# Business #{business_id} — #{business[business_id]}"
        out << ""
        roles.each { |entry| render_role(out, entry, branch, list) }
      end
      out.join("\n")
    end

    def render_role(out, e, branch, list)
      out << "## Role #{e.role_id} — #{e.role_name}#{" (type #{e.role_type})" if e.role_type.present?}"
      out << ""
      out << "Holders (#{e.holders.size}): " + (e.holders.any? ? e.holders.map { |h| holder_label(h, branch) }.join("; ") : "none")
      out << ""
      pending = e.needs_decision
      out << "Permissions needing a decision: #{pending.size} of #{e.permissions.size}"
      out << ""
      pending.group_by { |p| group_key(p) }.each_value do |perms|
        sample = perms.first
        out << "### Stored `#{sample.stored || 'unset'}` — DECISION REQUIRED (#{perms.size}): #{perms.map(&:permission).join(', ')}"
        out << ""
        scopes = sample.candidates.keys
        out << "| Holder | Verified old reach | How the old access came about | " + scopes.map { "→ #{_1}" }.join(" | ") + " |"
        out << "|---|---|---|" + scopes.map { "---" }.join("|") + "|"
        e.holders.each do |h|
          old   = sample.old_access[h.user_id]
          cells = scopes.map { |scope| candidate_cell(sample.candidates[scope][:holders][h.user_id], list) }
          out << "| ##{h.user_id}#{' (inactive)' unless h.active} | #{old_reach_text(old, branch, list)} | #{old.reason} | #{cells.join(' | ')} |"
        end
        selected = sample.candidates.dig(PermissionRole::SELECTED_BRANCHES, :selected_branch_ids)
        if sample.candidates.key?(PermissionRole::SELECTED_BRANCHES)
          out << ""
          out << (selected ? "Selected Branches list preserving every holder: #{list.call(selected)}" :
                             "Selected Branches: no single list preserves every holder — use Current Shift Branch, split the role, or accept the stated change.")
        end
        out << ""
      end
      valid = e.permissions.select { _1.status == :valid }
      out << "Already valid (unchanged): #{valid.map { "#{_1.permission}=#{_1.stored}" }.join(', ')}" if valid.any?
      out << ""
    end

    def holder_label(h, branch)
      shift = h.current_shift_branch_id ? branch.call(h.current_shift_branch_id) : "none"
      "##{h.user_id}#{' (inactive)' unless h.active} — current shift branch: #{shift}"
    end

    def old_reach_text(reach, branch, list)
      case reach.kind
      when :all            then "ALL branches + business-level records"
      when :all_fail_open  then "ALL records (fail-open)"
      when :no_effect      then "n/a — scope not read"
      when :own_shift_days
        return "— none — (no assignment ever)" if reach.own_days.empty?

        "own shift days only: " + reach.own_days.map { |d|
          "#{branch.call(d[:branch_id])} #{d[:effective_from]}–#{d[:effective_to] || 'open'}"
        }.join("; ")
      else list.call(reach.branch_ids)
      end
    end

    def candidate_cell(d, list)
      reach =
        case d[:reach]
        when :all            then "ALL branches + business-level"
        when :no_single_list then "—"
        else list.call(Array(d[:reach]))
        end
      notes = []
      notes << "+#{d[:gained].size}" if d[:gained].any?
      notes << "−#{d[:lost].size}" if d[:lost].any?
      notes << "closes fail-open" if d[:fail_open_closed]
      "#{reach} — **#{VERDICTS.fetch(d[:verdict])}**#{" (#{notes.join(', ')})" if notes.any?}"
    end

    # Permissions are grouped only when they behaved identically for every
    # holder (same stored value, same old reach and reason, same candidates).
    def group_key(perm)
      [ perm.stored, perm.candidates.keys,
        perm.old_access.transform_values { [ _1.kind, _1.branch_ids, _1.reason, _1.own_days ] },
        perm.candidates.transform_values { |c| c[:holders].transform_values { [ _1[:reach], _1[:verdict] ] } } ]
    end
  end
end
