# Inventory Count — direct quantity entry (2026-11-30).
#
# stock_count_submissions — the append-only history of physical counts on a
# stock count. One row per quantity a person submitted for a product (the
# counting screen's auto-save, the count sheet form, or a CSV import):
#
#   counted_quantity  what was physically counted
#   system_quantity   the warehouse's ledger on-hand at the submission point
#   difference        counted − system (fixed; posted on approval)
#   ledger_position   id of the last inventory_movements row of this product in
#                     this warehouse included in system_quantity (NULL = none):
#                     system_quantity = SUM(signed quantity) over the product's
#                     movements in the warehouse with id <= ledger_position, so
#                     the baseline can be reconstructed from the ledger at any
#                     time. Valid because every ledger writer locks the product
#                     row FOR UPDATE before inserting its movements and the
#                     submission reads the baseline under FOR KEY SHARE on the
#                     same row (Inventory::StockCountSubmissionWriter).
#   submitted_at      server time of the submission (never the browser's)
#   revision          1, 2, … per stock count item: the latest is the current
#                     count; changing a counted quantity (kind "recount") adds
#                     the next revision and never changes an earlier one.
#   client_request_id the auto-save request's idempotency key: a retried or
#                     duplicated request returns the stored submission.
#
# stock_count_items keeps the CURRENT values (counted / system / difference /
# counted_at), written in the same transaction as the latest submission; it is
# what completion and approval read. No other table changes: this design has no
# counting holds and never blocks inventory movements.
#
# The guard trigger enforces in the database what the model enforces in Ruby:
# rows are never updated or deleted, and each row names the product, warehouse
# and business of its stock count item / stock count. db/schema.rb carries it
# through config/initializers/schema_dumper_database_guards.rb.
class CreateStockCountSubmissions < ActiveRecord::Migration[8.1]
  def up
    create_table :stock_count_submissions do |t|
      t.references :business,         null: false, foreign_key: true, index: false
      t.references :stock_count,      null: false, foreign_key: true
      t.references :stock_count_item, null: false, foreign_key: true, index: false
      t.references :product,          null: false, foreign_key: true
      t.references :warehouse,        null: false, foreign_key: true, index: false
      t.references :submitted_by,     null: false, foreign_key: { to_table: :users }
      t.integer    :revision,         null: false
      t.string     :kind,             null: false
      t.string     :source,           null: false
      t.decimal    :counted_quantity, precision: 12, scale: 3, null: false
      t.decimal    :system_quantity,  precision: 12, scale: 3, null: false
      t.decimal    :difference,       precision: 12, scale: 3, null: false
      t.bigint     :ledger_position
      t.datetime   :submitted_at,     null: false
      t.decimal    :previous_quantity, precision: 12, scale: 3
      t.string     :previous_source
      t.string     :client_request_id
      t.datetime   :created_at,       null: false
    end
    add_index :stock_count_submissions, %i[stock_count_item_id revision], unique: true,
              name: "index_stock_count_submissions_on_item_and_revision"
    add_index :stock_count_submissions, %i[stock_count_id client_request_id], unique: true,
              where: "client_request_id IS NOT NULL",
              name: "index_stock_count_submissions_on_count_and_request"

    add_check_constraint :stock_count_submissions, "kind IN ('count', 'recount')",
                         name: "stock_count_submissions_kind_check"
    add_check_constraint :stock_count_submissions, "source IN ('screen', 'sheet', 'import')",
                         name: "stock_count_submissions_source_check"
    add_check_constraint :stock_count_submissions, "revision > 0 AND counted_quantity >= 0",
                         name: "stock_count_submissions_values_check"
    add_check_constraint :stock_count_submissions, "difference = counted_quantity - system_quantity",
                         name: "stock_count_submissions_difference_check"

    execute <<~SQL
      CREATE FUNCTION stock_count_submissions_guard() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        IF TG_OP <> 'INSERT' THEN
          RAISE EXCEPTION 'stock_count_submissions is append-only (% refused)', TG_OP
            USING ERRCODE = 'restrict_violation';
        END IF;
        PERFORM 1
          FROM stock_count_items i
          JOIN stock_counts c ON c.id = i.stock_count_id
         WHERE i.id = NEW.stock_count_item_id
           AND i.stock_count_id = NEW.stock_count_id
           AND i.product_id = NEW.product_id
           AND c.warehouse_id = NEW.warehouse_id
           AND c.business_id = NEW.business_id;
        IF NOT FOUND THEN
          RAISE EXCEPTION 'stock_count_submissions: row does not match its stock count item'
            USING ERRCODE = 'check_violation';
        END IF;
        RETURN NEW;
      END;
      $$;
    SQL
    execute <<~SQL
      CREATE TRIGGER stock_count_submissions_guard
        BEFORE INSERT OR UPDATE OR DELETE ON stock_count_submissions
        FOR EACH ROW EXECUTE FUNCTION stock_count_submissions_guard();
    SQL
  end

  def down
    execute "DROP TRIGGER IF EXISTS stock_count_submissions_guard ON stock_count_submissions"
    execute "DROP FUNCTION IF EXISTS stock_count_submissions_guard()"
    drop_table :stock_count_submissions
  end
end
