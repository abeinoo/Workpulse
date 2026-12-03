# Locations redesign (docs/architecture/location-warehouse-association.md):
# the optional one-to-one association between a Location (branches) and a
# Warehouse. Kept apart from ownership (kind 'branch' + branch_id), which is
# unchanged: association is not ownership and grants no access.
#
#   * one location per warehouse — the single column;
#   * one warehouse per location — the partial unique index;
#   * same business — trigger (a check constraint cannot read branches);
#   * the transit warehouse is never associated;
#   * an owned (kind 'branch') warehouse may be associated only with its owner;
#   * the FK has no ON DELETE: a location with an associated warehouse cannot
#     be deleted until it is unlinked.
#
# Schema only: no row is written (existing warehouses stay unassociated until
# the separately approved rollout — docs/inventory/location_warehouse_rollout.md).
class AddAssociatedBranchToWarehouses < ActiveRecord::Migration[8.1]
  def up
    add_column :warehouses, :associated_branch_id, :bigint
    add_index :warehouses, :associated_branch_id, unique: true, where: "associated_branch_id IS NOT NULL",
                                                  name: "index_warehouses_one_per_associated_branch"
    add_foreign_key :warehouses, :branches, column: :associated_branch_id
    add_check_constraint :warehouses, "kind IS DISTINCT FROM 'transit' OR associated_branch_id IS NULL",
                         name: "warehouses_transit_never_associated"
    add_check_constraint :warehouses,
                         "kind IS DISTINCT FROM 'branch' OR associated_branch_id IS NULL OR associated_branch_id = branch_id",
                         name: "warehouses_owned_associated_only_with_owner"

    execute <<~SQL
      CREATE FUNCTION public.warehouses_association_same_business() RETURNS trigger
        LANGUAGE plpgsql
        AS $$
      BEGIN
        IF NEW.associated_branch_id IS NOT NULL AND NOT EXISTS (
          SELECT 1 FROM public.branches b WHERE b.id = NEW.associated_branch_id AND b.business_id = NEW.business_id
        ) THEN
          RAISE EXCEPTION 'warehouse % cannot be associated with a location of another business', NEW.id
            USING ERRCODE = 'check_violation';
        END IF;
        RETURN NEW;
      END;
      $$;
    SQL
    execute <<~SQL
      CREATE TRIGGER warehouses_association_same_business
        BEFORE INSERT OR UPDATE OF associated_branch_id, business_id ON public.warehouses
        FOR EACH ROW EXECUTE FUNCTION public.warehouses_association_same_business();
    SQL
  end

  def down
    execute "DROP TRIGGER warehouses_association_same_business ON public.warehouses"
    execute "DROP FUNCTION public.warehouses_association_same_business()"
    remove_check_constraint :warehouses, name: "warehouses_owned_associated_only_with_owner"
    remove_check_constraint :warehouses, name: "warehouses_transit_never_associated"
    remove_foreign_key :warehouses, column: :associated_branch_id
    remove_index :warehouses, name: "index_warehouses_one_per_associated_branch"
    remove_column :warehouses, :associated_branch_id
  end
end
