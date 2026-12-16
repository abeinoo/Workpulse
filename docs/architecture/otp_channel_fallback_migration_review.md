# Migration review package: `20261216100000_add_delivery_tracking_for_channel_fallback`

**Status:** reviewed on a disposable test database, then **applied to `work_pulse_development`** on 2026-12-16 at 22:27 EET with explicit owner approval for Development only (§9). **NOT executed in Production**: that needs its own explicit approval (decision CP-B).

- File: `db/migrate/20261216100000_add_delivery_tracking_for_channel_fallback.rb`
- Purpose: delivery tracking for the WhatsApp → SMS channel policy ([`otp_channel_fallback.md`](otp_channel_fallback.md)).
- Kind: **additive only.** New nullable columns, one constant-default column, constraints, indexes and one new table.
  Nothing is dropped, renamed, rewritten or backfilled.
- Depends on: `20261210100000_create_messaging_tables` and `20261210110000_create_verification_challenges`.

## 1. Exact SQL (up)

Captured from the SQL log of the run on the disposable database `work_pulse_test_otp_fallback` (PostgreSQL 14.13
locally; Production runs 16.x). The migration uses `disable_ddl_transaction!`, so **each statement commits on its
own**. Before each step, a catalog query (`pg_constraint`, `pg_index`, `information_schema`) checks whether the step is
already done. Those read-only checks are omitted below.

```sql
-- Step 1: columns (catalog-only), under a lock timeout
SET lock_timeout = '5s';
ALTER TABLE "messaging_deliveries" ADD "provider_message_id" character varying;
ALTER TABLE "messaging_deliveries" ADD "idempotency_key" character varying;
ALTER TABLE "messaging_deliveries" ADD "failure_kind" character varying;
ALTER TABLE "messaging_deliveries" ADD "fallback_of_id" bigint;
ALTER TABLE "messaging_deliveries" ADD "fallback_reason" character varying;
ALTER TABLE "verification_challenges" ADD "delivery_channel" character varying;
ALTER TABLE "verification_challenges" ADD "delivery_state" character varying;
ALTER TABLE "verification_challenges" ADD "last_delivery_id" bigint;
ALTER TABLE "verification_challenges" ADD "fallback_at" timestamp(6);
ALTER TABLE "verification_challenges" ADD "fallback_reason" character varying;
ALTER TABLE "verification_challenges" ADD "deliveries_count" integer DEFAULT 0 NOT NULL;

-- Step 2: constraints NOT VALID (catalog-only, no scan)
ALTER TABLE "messaging_deliveries" ADD CONSTRAINT messaging_deliveries_failure_kind_check
  CHECK (failure_kind IS NULL OR failure_kind IN ('recipient', 'provider', 'transient')) NOT VALID;
ALTER TABLE "verification_challenges" ADD CONSTRAINT verification_challenges_delivery_channel_check
  CHECK (delivery_channel IS NULL OR delivery_channel IN ('sms', 'whatsapp', 'email')) NOT VALID;
ALTER TABLE "verification_challenges" ADD CONSTRAINT verification_challenges_delivery_state_check
  CHECK (delivery_state IS NULL OR delivery_state IN ('queued', 'submitted', 'delivered', 'failed')) NOT VALID;
ALTER TABLE "verification_challenges" ADD CONSTRAINT verification_challenges_deliveries_count_check
  CHECK (deliveries_count >= 0) NOT VALID;
ALTER TABLE "messaging_deliveries" ADD CONSTRAINT "fk_messaging_deliveries_fallback_of"
  FOREIGN KEY ("fallback_of_id") REFERENCES "messaging_deliveries" ("id") ON DELETE SET NULL NOT VALID;
ALTER TABLE "verification_challenges" ADD CONSTRAINT "fk_verification_challenges_last_delivery"
  FOREIGN KEY ("last_delivery_id") REFERENCES "messaging_deliveries" ("id") ON DELETE SET NULL NOT VALID;
RESET lock_timeout;

-- Step 3: validation (SHARE UPDATE EXCLUSIVE; every new column is NULL / 0, so nothing can fail)
ALTER TABLE "messaging_deliveries" VALIDATE CONSTRAINT "messaging_deliveries_failure_kind_check";
ALTER TABLE "verification_challenges" VALIDATE CONSTRAINT "verification_challenges_delivery_channel_check";
ALTER TABLE "verification_challenges" VALIDATE CONSTRAINT "verification_challenges_delivery_state_check";
ALTER TABLE "verification_challenges" VALIDATE CONSTRAINT "verification_challenges_deliveries_count_check";
ALTER TABLE "messaging_deliveries" VALIDATE CONSTRAINT "fk_messaging_deliveries_fallback_of";
ALTER TABLE "verification_challenges" VALIDATE CONSTRAINT "fk_verification_challenges_last_delivery";

-- Step 4: unique partial indexes, CONCURRENTLY (each followed by an indisvalid check that aborts on an INVALID index)
CREATE UNIQUE INDEX CONCURRENTLY "index_messaging_deliveries_on_provider_message_id"
  ON "messaging_deliveries" ("provider", "provider_message_id") WHERE provider_message_id IS NOT NULL;
CREATE UNIQUE INDEX CONCURRENTLY "index_messaging_deliveries_on_idempotency_key"
  ON "messaging_deliveries" ("idempotency_key") WHERE idempotency_key IS NOT NULL;
CREATE UNIQUE INDEX CONCURRENTLY "index_messaging_deliveries_on_fallback_of_id"
  ON "messaging_deliveries" ("fallback_of_id") WHERE fallback_of_id IS NOT NULL;
CREATE UNIQUE INDEX CONCURRENTLY "index_verification_challenges_on_last_delivery_id"
  ON "verification_challenges" ("last_delivery_id") WHERE last_delivery_id IS NOT NULL;

-- Step 5: new table (empty; nothing else can be using it yet)
CREATE TABLE "messaging_delivery_events" (
  "id" bigserial primary key,
  "delivery_id" bigint NOT NULL,
  "provider" character varying NOT NULL,
  "provider_event_id" character varying NOT NULL,
  "status" character varying NOT NULL,
  "failure_kind" character varying,
  "error_code" character varying,
  "occurred_at" timestamp(6) NOT NULL,
  "created_at" timestamp(6) NOT NULL);
ALTER TABLE "messaging_delivery_events" ADD CONSTRAINT "fk_messaging_delivery_events_delivery"
  FOREIGN KEY ("delivery_id") REFERENCES "messaging_deliveries" ("id") ON DELETE CASCADE;
CREATE UNIQUE INDEX "index_messaging_delivery_events_on_provider_event"
  ON "messaging_delivery_events" ("provider", "provider_event_id");
CREATE INDEX "index_messaging_delivery_events_on_delivery_id" ON "messaging_delivery_events" ("delivery_id");
ALTER TABLE "messaging_delivery_events" ADD CONSTRAINT messaging_delivery_events_status_check
  CHECK (status IN ('accepted', 'delivered', 'read', 'failed'));
ALTER TABLE "messaging_delivery_events" ADD CONSTRAINT messaging_delivery_events_failure_kind_check
  CHECK (failure_kind IS NULL OR failure_kind IN ('recipient', 'provider', 'transient'));

INSERT INTO "schema_migrations" ("version") VALUES ('20261216100000');
```

## 2. Exact SQL (down / rollback)

```sql
DROP TABLE IF EXISTS "messaging_delivery_events";
DROP INDEX CONCURRENTLY "index_messaging_deliveries_on_provider_message_id";
DROP INDEX CONCURRENTLY "index_messaging_deliveries_on_idempotency_key";
DROP INDEX CONCURRENTLY "index_messaging_deliveries_on_fallback_of_id";
DROP INDEX CONCURRENTLY "index_verification_challenges_on_last_delivery_id";
SET lock_timeout = '5s';
ALTER TABLE "messaging_deliveries" DROP CONSTRAINT "fk_messaging_deliveries_fallback_of";
ALTER TABLE "verification_challenges" DROP CONSTRAINT "fk_verification_challenges_last_delivery";
ALTER TABLE "messaging_deliveries" DROP CONSTRAINT "messaging_deliveries_failure_kind_check";
ALTER TABLE "verification_challenges" DROP CONSTRAINT "verification_challenges_delivery_channel_check";
ALTER TABLE "verification_challenges" DROP CONSTRAINT "verification_challenges_delivery_state_check";
ALTER TABLE "verification_challenges" DROP CONSTRAINT "verification_challenges_deliveries_count_check";
ALTER TABLE "verification_challenges" DROP COLUMN "delivery_channel";
ALTER TABLE "verification_challenges" DROP COLUMN "delivery_state";
ALTER TABLE "verification_challenges" DROP COLUMN "last_delivery_id";
ALTER TABLE "verification_challenges" DROP COLUMN "fallback_at";
ALTER TABLE "verification_challenges" DROP COLUMN "fallback_reason";
ALTER TABLE "verification_challenges" DROP COLUMN "deliveries_count";
ALTER TABLE "messaging_deliveries" DROP COLUMN "provider_message_id";
ALTER TABLE "messaging_deliveries" DROP COLUMN "idempotency_key";
ALTER TABLE "messaging_deliveries" DROP COLUMN "failure_kind";
ALTER TABLE "messaging_deliveries" DROP COLUMN "fallback_of_id";
ALTER TABLE "messaging_deliveries" DROP COLUMN "fallback_reason";
RESET lock_timeout;
DELETE FROM "schema_migrations" WHERE "version" = '20261216100000';
```

**A rollback deletes the delivery events and the delivery-tracking columns.** Once real deliveries exist (after a
provider is approved and enabled), that is a loss of audit data. Then roll back only the application code: old code
ignores the new columns. Keep the schema, as decided for the durable audit tables.

## 3. Data impact

| Environment | Rows affected | Notes |
|---|---|---|
| Disposable test DB | 0 | Applied, rolled back, re-applied and re-run (every step skipped); all 9 constraints `convalidated = t`, all 5 indexes `indisvalid = t` |
| Development (`work_pulse_development`, read-only check 2026-12-16) | 0 (`messaging_deliveries` 0 rows, `verification_challenges` 0 rows) Was at `20261214100000`; applied on 2026-12-16 (§9). Row counts unchanged except the new empty table and one `schema_migrations` row |
| Production | 0 | Neither table exists until the OTP migrations (`20261210100000`…) are applied. They run first, in version order, in the same `db:migrate` |

There is no backfill and no data rewrite. Existing rows keep NULL / 0. Code reads a NULL `delivery_state` as
"submitted if a code digest exists, else queued".

## 4. Lock analysis

| Step | Lock | Duration and risk |
|---|---|---|
| `ADD COLUMN` nullable / constant default | ACCESS EXCLUSIVE on the table | Milliseconds, catalog-only (a constant default needs no rewrite since PostgreSQL 11). `lock_timeout = 5s`: it never queues behind a long transaction and so never stalls traffic. On a timeout, rerun |
| `ADD CONSTRAINT … CHECK … NOT VALID` | ACCESS EXCLUSIVE | Catalog-only, no scan |
| `ADD FOREIGN KEY … NOT VALID` | SHARE ROW EXCLUSIVE on both tables | Catalog-only. The self-reference and `verification_challenges → messaging_deliveries` touch only the two OTP tables |
| `VALIDATE CONSTRAINT` | SHARE UPDATE EXCLUSIVE (blocks neither reads nor writes); a validated FK takes ROW SHARE on the referenced table | Scans the table; the tables are empty or near-empty |
| `CREATE UNIQUE INDEX CONCURRENTLY` | SHARE UPDATE EXCLUSIVE; writes continue | Waits for transactions already open. Cannot fail on duplicates (all new values are NULL; partial `WHERE … IS NOT NULL`) |
| `CREATE TABLE` + its FK, indexes and checks | New table; SHARE ROW EXCLUSIVE on `messaging_deliveries` for the FK | Milliseconds |

No lock is taken on `users`, `businesses` or any other business table.

## 5. Re-runnability and failure recovery

- Every step checks whether it is already done: column, constraint, validation (`convalidated`), index and table.
  Verified: deleting the `schema_migrations` row and running again executed **zero** DDL statements.
- **Lock timeout:** the step aborts, and steps already committed stay. Rerun the migration.
- **A failed concurrent index build** leaves an INVALID index. The migration refuses to continue:
  `DROP INDEX CONCURRENTLY IF EXISTS <name>;` then rerun.

## 6. Production impact and deployment coupling

- **App coupling.** The new code writes these columns: `delivery_state` and `delivery_channel` from
  `Verification.issue`, and `idempotency_key` from `Messaging.deliver`. `Deployment::PendingMigrationGuard` (M4) makes
  a Production web server refuse to boot while this migration is pending, so code and schema cannot be mismatched.
  **Production therefore cannot run this code until this migration is approved and applied.**
- **The OTP and Messaging flows stay off in Production** (every channel `enabled: false, live: false`; flags off), so no
  user-facing behaviour changes when the migration runs.
- **Development caveat** (recorded in project memory): once this branch is in the primary checkout (by merge or pull),
  the next dev-server start reports a pending migration. It must be declined until this migration is approved.

## 7. Proposed execution plan (for approval; nothing done)

1. **Development**, after approval:
   - take a backup: `pg_dump -Fc work_pulse_development > ~/WorkPulse-db-maintenance/work_pulse_development_pre_20261216100000_<ts>.dump`;
   - run `bin/rails db:migrate` (not `bin/migrate`, which runs `db:prepare`), from a checkout of this branch;
   - run the verification queries (§8);
   - restore the PG14 noise lines in `db/schema.rb` if it is re-dumped.
2. **Production**, a separate approval, run by the operator (no Production access from here):
   - back up the database;
   - run `bin/migrate` (explicit, confirmed) together with the pending OTP migrations, in a low-traffic window;
   - run the verification queries (§8);
   - then deploy the code.

## 8. Verification queries (read-only)

```sql
SELECT version FROM schema_migrations WHERE version = '20261216100000';
SELECT conname, convalidated FROM pg_constraint
 WHERE conname IN ('messaging_deliveries_failure_kind_check', 'verification_challenges_delivery_channel_check',
                   'verification_challenges_delivery_state_check', 'verification_challenges_deliveries_count_check',
                   'fk_messaging_deliveries_fallback_of', 'fk_verification_challenges_last_delivery',
                   'fk_messaging_delivery_events_delivery', 'messaging_delivery_events_status_check',
                   'messaging_delivery_events_failure_kind_check');            -- expect 9 rows, all t
SELECT c.relname, i.indisvalid FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
 WHERE c.relname IN ('index_messaging_deliveries_on_provider_message_id', 'index_messaging_deliveries_on_idempotency_key',
                     'index_messaging_deliveries_on_fallback_of_id', 'index_verification_challenges_on_last_delivery_id',
                     'index_messaging_delivery_events_on_provider_event'); -- expect 5 rows, all t
```

## 9. Development execution record (2026-12-16)

- **Approval:** owner, explicit, for Development and this migration only.
- **Pre-checks:**
  - The branch `feature/otp-whatsapp-sms-fallback` was at `f8d36b8babb35d012df30b413a7cefbb2e8a6af6`, which was PR #280's head.
  - The migration file's SHA-256 was `d00d5d31f2411fdf24d6672bd201389f507c3c44b7c969b9d42968bc26dbe0c6`, both locally and at the PR head.
  - It was the only pending migration. Development also holds the known inert version `1`, which has no migration file.
- **Backup:** `pg_dump -Fc`, verified readable with `pg_restore -l` (data for all 162 tables), kept in the local DB maintenance folder.
- **Run:** `bin/rails db:migrate` from the reviewed branch at 22:27 EET; exit 0. The dev server was not restarted.
- **Verification (§8):**
  - the version is recorded;
  - 9 of 9 constraints are validated;
  - 5 of 5 unique indexes are valid and ready; there is no invalid index anywhere;
  - `messaging_delivery_events` exists, owned by the application role, with 0 rows;
  - row counts are unchanged in every table except the new table and one more `schema_migrations` row.
