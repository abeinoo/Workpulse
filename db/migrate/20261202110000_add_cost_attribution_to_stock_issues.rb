# Stock Issue attribution (decision 2026-12-02). A Stock Issue's SOURCE
# warehouse and its BENEFICIARY branch are separate facts:
#
#   cost_attribution  NULL             — recorded before these rules (legacy;
#                                        never back-filled or rewritten)
#                     "warehouse_owner" — branch-owned source: the beneficiary
#                                        is the warehouse's owning branch
#                     "beneficiary"     — central / non-branch source: an active
#                                        branch the user chose
#                     "unallocated"     — central / non-branch source, chosen
#                                        explicitly, with a mandatory reason
#   unallocated_reason the reason of an "unallocated" issue (only then)
#
# Database guards (defence in depth for the application rules):
#   * check constraints: known values; branch present for warehouse_owner /
#     beneficiary and absent for unallocated; the reason present exactly for
#     unallocated (legacy NULL rows stay valid);
#   * stock_issues_attribution_matches_source: warehouse_owner only from a
#     branch warehouse and only to its owner; beneficiary / unallocated never
#     from a branch warehouse;
#   * stock_issues_attribution_frozen: once an issue is issued, its branch,
#     attribution and reason never change (history is immutable);
#   * inventory_movements_branch_frozen: a movement's branch attribution never
#     changes once written.
#
# Additive only: no existing row is updated; every existing issue stays legacy
# (cost_attribution NULL). Reversible while no row uses the new columns.
class AddCostAttributionToStockIssues < ActiveRecord::Migration[8.1]
  def up
    add_column :stock_issues, :cost_attribution, :string
    add_column :stock_issues, :unallocated_reason, :text

    add_check_constraint :stock_issues,
                         "cost_attribution IS NULL OR cost_attribution IN ('warehouse_owner', 'beneficiary', 'unallocated')",
                         name: "stock_issues_cost_attribution_known"
    add_check_constraint :stock_issues,
                         "cost_attribution IS NULL " \
                         "OR (cost_attribution IN ('warehouse_owner', 'beneficiary') AND branch_id IS NOT NULL) " \
                         "OR (cost_attribution = 'unallocated' AND branch_id IS NULL)",
                         name: "stock_issues_cost_attribution_branch"
    # CASE, not AND / OR: a NULL (legacy) attribution must take the "no
    # reason" branch — a CHECK whose expression is NULL would pass.
    add_check_constraint :stock_issues,
                         "CASE WHEN cost_attribution = 'unallocated' THEN btrim(COALESCE(unallocated_reason, '')) <> '' " \
                         "ELSE unallocated_reason IS NULL END",
                         name: "stock_issues_unallocated_reason"

    execute <<~SQL
      CREATE FUNCTION public.stock_issue_attribution_matches_source() RETURNS trigger
      LANGUAGE plpgsql AS $$
      DECLARE
        source_kind   text;
        source_branch bigint;
      BEGIN
        IF NEW.cost_attribution IS NULL THEN
          RETURN NEW;
        END IF;
        SELECT kind, branch_id INTO source_kind, source_branch FROM warehouses WHERE id = NEW.warehouse_id;
        IF NEW.cost_attribution = 'warehouse_owner' THEN
          IF source_kind IS DISTINCT FROM 'branch' OR NEW.branch_id IS DISTINCT FROM source_branch THEN
            RAISE EXCEPTION 'stock issue %: warehouse_owner attribution must name the source branch warehouse''s owner', NEW.id
              USING ERRCODE = 'check_violation';
          END IF;
        ELSIF source_kind = 'branch' THEN
          RAISE EXCEPTION 'stock issue %: an issue from a branch warehouse is attributed to its owner', NEW.id
            USING ERRCODE = 'check_violation';
        END IF;
        RETURN NEW;
      END;
      $$;

      CREATE TRIGGER stock_issues_attribution_matches_source
        BEFORE INSERT OR UPDATE OF warehouse_id, branch_id, cost_attribution ON public.stock_issues
        FOR EACH ROW EXECUTE FUNCTION public.stock_issue_attribution_matches_source();

      CREATE FUNCTION public.stock_issue_attribution_frozen() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        IF OLD.status = 'issued' AND (NEW.branch_id IS DISTINCT FROM OLD.branch_id
                                      OR NEW.cost_attribution IS DISTINCT FROM OLD.cost_attribution
                                      OR NEW.unallocated_reason IS DISTINCT FROM OLD.unallocated_reason) THEN
          RAISE EXCEPTION 'stock issue %: the attribution of an issued stock issue never changes', OLD.id
            USING ERRCODE = 'check_violation';
        END IF;
        RETURN NEW;
      END;
      $$;

      CREATE TRIGGER stock_issues_attribution_frozen
        BEFORE UPDATE OF branch_id, cost_attribution, unallocated_reason ON public.stock_issues
        FOR EACH ROW EXECUTE FUNCTION public.stock_issue_attribution_frozen();

      CREATE FUNCTION public.inventory_movement_branch_frozen() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        IF NEW.branch_id IS DISTINCT FROM OLD.branch_id THEN
          RAISE EXCEPTION 'inventory movement %: its branch attribution never changes', OLD.id
            USING ERRCODE = 'check_violation';
        END IF;
        RETURN NEW;
      END;
      $$;

      CREATE TRIGGER inventory_movements_branch_frozen
        BEFORE UPDATE OF branch_id ON public.inventory_movements
        FOR EACH ROW EXECUTE FUNCTION public.inventory_movement_branch_frozen();
    SQL
  end

  def down
    execute <<~SQL
      DROP TRIGGER IF EXISTS inventory_movements_branch_frozen ON public.inventory_movements;
      DROP FUNCTION IF EXISTS public.inventory_movement_branch_frozen();
      DROP TRIGGER IF EXISTS stock_issues_attribution_frozen ON public.stock_issues;
      DROP FUNCTION IF EXISTS public.stock_issue_attribution_frozen();
      DROP TRIGGER IF EXISTS stock_issues_attribution_matches_source ON public.stock_issues;
      DROP FUNCTION IF EXISTS public.stock_issue_attribution_matches_source();
    SQL
    remove_check_constraint :stock_issues, name: "stock_issues_unallocated_reason"
    remove_check_constraint :stock_issues, name: "stock_issues_cost_attribution_branch"
    remove_check_constraint :stock_issues, name: "stock_issues_cost_attribution_known"
    remove_column :stock_issues, :unallocated_reason
    remove_column :stock_issues, :cost_attribution
  end
end
