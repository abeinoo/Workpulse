# Database roles — least-privilege design

**Status:** Architecture **approved** — DB-1 and DB-3 … DB-10 approved by the owner on 2026-12-08
(`docs/adr_database_roles.md`). **DB-2 is OPEN.** **Nothing is implemented.** No role, credential, configuration,
migration, ownership or schema has been changed. Approval of the architecture does not authorize any phase in §7;
each phase needs its own explicit approval.
**Date:** 2026-12-08
**Baseline:** `main` `63bfbe70`
**Related:**
- `docs/adr_platform_admin_identity.md` (D-2, §6.4 and §10.1 — the "non-superuser database role" prerequisite);
- `docs/durable_audit_operations.md` §5 (privilege boundary of the existing audit guards);
- `docs/architecture/tenant-ownership.md`;
- `docs/deployment_checklist.md`, `docs/rollback_strategy.md`.

Each statement below is marked:
- **[verified]** — read in the repository on the baseline commit;
- **[documented behaviour]** — behaviour of PostgreSQL or the official `postgres` image, not observed on a WorkPulse
  host;
- **[assumption]** — not verifiable without Production access, which was not used;
- **[approved DB-n]** — part of the approved architecture (still not implemented).

### Target design vs current implementation

| Aspect | Current implementation (verified in the repository) | Approved target (not implemented) |
|---|---|---|
| Runtime credential | Bootstrap superuser (`work_pulse` / `postgres`), owner of every table | `wp_app` / `wp_app_next` via `wp_runtime`: no superuser, owns nothing (DB-1) |
| Migrations | `db:prepare` at every web start, runtime credential | Separate deployment step, `wp_migrator` (DB-4) |
| Object ownership | The superuser | `wp_owner`; platform audit `wp_audit_owner` (DB-1, transfer in a window: DB-3) |
| Administration | The same credential as the app | `work_pulse` operator-held, local-only (DB-9) |
| Backups | `pg_dump $DATABASE_URL` (documented) | `wp_backup` read-only (DB-5); restores with the administrative credential only |
| Superuser detection | None | Stage 1 warning, Stage 2 refusal after stabilization (DB-8) |
| Business audit tables | Unchanged | Unchanged; further hardening deferred (DB-7) |
| RLS | None | Deferred (DB-10) |
| Production path and host | Unverified: Compose and Kamal both documented | **DB-2 OPEN** |

---

## 1. Current-state findings

### 1.1 Credentials per environment and process

| Environment | Where configured | Role used | Attributes |
|---|---|---|---|
| Development | `config/database.yml` (`DB_USERNAME`, default `postgres`); `.env.example` sets `DB_USERNAME=postgres` | `postgres` | Local superuser by default **[verified config]** |
| Test (local) | `config/database.yml` test block, same `DB_*` defaults, database `work_pulse_test` | `postgres` | Superuser by default **[verified config]** |
| CI | `.github/workflows/ci.yml`: service `postgres:16-alpine`, `POSTGRES_USER: postgres`; jobs set `DB_USERNAME: postgres` and run `bin/rails db:test:prepare` | `postgres` | Superuser (the image's bootstrap user) **[verified config + documented behaviour]** |
| Production (docker-compose path) | `docker-compose.yml`: `db` service sets `POSTGRES_USER: work_pulse`; `web` uses `DATABASE_URL=postgresql://work_pulse:…@db/work_pulse_production` | `work_pulse` | The official image creates `POSTGRES_USER` with `initdb --username`, so `work_pulse` is the cluster's **bootstrap superuser** and owns every table it creates **[verified config + documented behaviour]** |
| Production (Kamal path) | `config/deploy.yml`: `DATABASE_URL` is a secret whose documented form is `postgres://work_pulse:<password>@<host>/work_pulse_production`; no database accessory is defined | `work_pulse` (per the comment) | Unknown — the database host is outside the Kamal config **[assumption]** |

**Both production paths are documented**: `CLAUDE.md` uses `docker compose exec web …`, while
`docs/deployment_checklist.md` uses `kamal deploy`. Which one is live, and the role's real attributes, are **not
verified** (no Production access). `docs/durable_audit_operations.md` §5 records the same gap and the read-only check
an operator can run.

Every process uses the one `DATABASE_URL` / `DB_*` credential:

| Process | Credential | Evidence |
|---|---|---|
| Puma web | runtime credential | `config/database.yml` `production.primary.url` |
| Solid Queue (jobs, recurring jobs) | same — it runs **inside Puma** (`SOLID_QUEUE_IN_PUMA=true` in both compose and Kamal), with the `queue` connection inheriting `production_primary` | `docker-compose.yml`, `config/deploy.yml`, `config/environments/production.rb` (`solid_queue.connects_to`) |
| Solid Cache / Cable | same (`cache` / `cable` inherit `production_primary`, same physical database) | `config/database.yml` |
| Migrations | same — `bin/docker-entrypoint` runs `bin/rails db:prepare` (and may load the solid schemas) **every time the web server starts**; Kamal's `migrate` alias runs `bin/rails db:migrate` in the app container | `bin/docker-entrypoint`, `config/deploy.yml` |
| Console / dbconsole | same (`kamal console`, `kamal dbc --include-password`, `docker compose exec web …`) | `config/deploy.yml`, `CLAUDE.md` |
| Backups | `pg_dump $DATABASE_URL` (documented, not verified as running) | `docs/rollback_strategy.md`, `docs/deployment_checklist.md` |
| Restore | `pg_restore --clean --if-exists -d $DATABASE_URL` | `docs/rollback_strategy.md` |

### 1.2 Schema and privilege facts

- **Schema format:** `db/schema.rb` (Ruby). 152 tables; one extension, `plpgsql`. 15 PL/pgSQL functions and 31
  triggers are appended by `config/initializers/schema_dumper_database_guards.rb` **[verified]**.
- **Neither schema format records ownership or `GRANT`s.** `schema.rb` cannot express them, and Rails' `structure.sql`
  dump runs `pg_dump` with `-x -O`. Test and CI databases are built by **loading the schema, not replaying
  migrations**, so privileges written only in migrations would never reach them **[verified behaviour of the
  repository's setup]**. This is the main design constraint for §6.
- **Append-only guards already exist** on `pending_audit_events` (guard), `pending_audit_event_attempts`,
  `durable_audit_receipts`, `employee_attendance_requirements`, `inventory_average_cost_changes` and
  `inventory_packaging_entries`. They are row-level `BEFORE UPDATE OR DELETE` triggers. None has a `TRUNCATE`
  trigger. `audit_logs` has no guard trigger **[verified]**.
- **No runtime path needs superuser or owner rights** **[verified by search of `app/`, `lib/`, `config/`]**:
  - raw SQL is limited to `pg_advisory_xact_lock` / `pg_advisory_xact_lock_shared` (executable by `PUBLIC`),
    `SET LOCAL lock_timeout` and `SET TRANSACTION READ ONLY` (user-settable);
  - there is no `TRUNCATE`, DDL, `SET ROLE` or `session_replication_role` in application code;
  - Solid Queue uses `SELECT … FOR UPDATE SKIP LOCKED`, which needs `UPDATE` on its tables, not ownership.
- **The test suite does need more than a runtime role** **[verified]**:
  - `spec/support/non_transactional_database.rb` empties every table with `TRUNCATE` (concurrency harnesses);
  - `spec/support/retired_product_stock_columns.rb` writes columns in plain SQL;
  - transactional fixtures are on (`spec/rails_helper.rb`).
- **Business audit write paths** **[verified]:** `AuditLoggable#log_audit` / `#log_audit!` write `audit_logs` with
  `actor.business`. `Audit::DurableEntry` writes `audit_logs` plus `durable_audit_receipts`, falls back to
  `pending_audit_events`, and refuses inside an open transaction. Payroll and user-account audits use
  `payroll_audit_logs` and `user_audit_logs`. All of these only need `INSERT` / `SELECT` (plus the narrowly
  guard-permitted `UPDATE` on `pending_audit_events`).
- **PostgreSQL version:** `postgres:16-alpine` in compose and CI **[verified config]**. The local development
  server is 14.x (project notes). Since PostgreSQL 15, `PUBLIC` no longer has `CREATE` on schema `public` in a
  *newly initialized* database **[documented behaviour]**. Whether the Production cluster was initialized on 15+ is
  **not verified**, so the plan revokes it explicitly.

### 1.3 Consequences of the current model

- **The application can bypass every database guard.** The runtime role is (by the repository's configuration) a
  superuser and the owner of every table. It can therefore disable or drop any trigger, `TRUNCATE`, set
  `session_replication_role = replica`, alter or drop any table, and read or modify any row.
- **Every compromise is total.** A SQL injection, a compromised runtime credential, or a mistaken console command
  has full control of the database and, as superuser, of the cluster (for example `COPY … TO PROGRAM`).
- **RLS would be ineffective.** Superusers bypass RLS, and table owners bypass it unless `FORCE ROW LEVEL SECURITY`
  is set (§5).
- **The D-2 platform audit cannot be meaningfully tamper-resistant until this changes** (ADR §6.4).

---

## 2. Target role architecture [approved DB-1 — target design, not implemented]

```mermaid
flowchart TB
  subgraph cluster["PostgreSQL cluster"]
    admin["work_pulse (existing bootstrap superuser)<br/>LOGIN, SUPERUSER<br/>operator-held, local-only (DB-9)"]
    owner["wp_owner<br/>NOLOGIN<br/>owns business schema objects"]
    auditowner["wp_audit_owner<br/>NOLOGIN<br/>owns platform_audit_events + guard"]
    runtime["wp_runtime<br/>NOLOGIN<br/>runtime privileges (DML)"]
    migrator["wp_migrator<br/>LOGIN<br/>deploy-time migrations only"]
    app["wp_app / wp_app_next<br/>LOGIN<br/>Puma + Solid Queue"]
    backup["wp_backup (DB-5)<br/>LOGIN, member of pg_read_all_data"]
  end

  migrator -- "member: SET, no INHERIT<br/>(session role = wp_owner)" --> owner
  migrator -- "member: SET only<br/>(SET ROLE for audit-table migrations)" --> auditowner
  app -- "member: INHERIT" --> runtime
  owner -- "DEFAULT PRIVILEGES: SELECT, INSERT, UPDATE, DELETE<br/>on future tables; USAGE, SELECT on sequences" --> runtime
  auditowner -- "INSERT (columns), SELECT only<br/>no UPDATE / DELETE / TRUNCATE" --> runtime
  admin -. "creates roles, transfers ownership,<br/>restores backups" .-> owner
  admin -.-> auditowner
```

### 2.1 Roles

| Role | Login | Attributes | Purpose |
|---|---|---|---|
| `work_pulse` (existing) | LOGIN | SUPERUSER (bootstrap) | **Operator-held, local-only administrative credential (DB-9):** role creation, ownership transfer, restores, extensions. **Removed from every application environment variable and secret**, restricted to local / socket access in `pg_hba.conf`, password rotated after the switch. It cannot be dropped and `REASSIGN OWNED BY` cannot move objects off it, because it is the bootstrap superuser **[documented behaviour]**; objects are moved with explicit `ALTER … OWNER TO` instead (§7). |
| `wp_owner` | NOLOGIN | none | Owns all business tables, sequences, functions and triggers, and holds `CREATE` on schema `public`. Nobody connects as it. |
| `wp_audit_owner` | NOLOGIN | none | Owns `platform_audit_events`, its sequence and its guard function (D-2). It is deliberately **not** `wp_owner`, so the business schema owner has no implicit rights over the platform audit. |
| `wp_migrator` | LOGIN | NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS | Runs `db:migrate` in a deploy step. `GRANT wp_owner TO wp_migrator WITH INHERIT FALSE, SET TRUE` plus `ALTER ROLE wp_migrator SET role = 'wp_owner'`, so every object it creates is owned by `wp_owner`. `GRANT wp_audit_owner TO wp_migrator WITH INHERIT FALSE, SET TRUE` lets a migration that changes the platform audit table `SET LOCAL ROLE wp_audit_owner` explicitly. |
| `wp_runtime` | NOLOGIN | none | Holds every runtime privilege, so login credentials can be rotated without re-granting. |
| `wp_app`, `wp_app_next` | LOGIN | NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS; `GRANT wp_runtime TO … WITH INHERIT TRUE, SET FALSE` | Runtime credential for Puma and Solid Queue. Two login roles allow overlap-free rotation: switch `DATABASE_URL` to the other, deploy, then change the old one's password. |
| `wp_backup` | LOGIN | member of `pg_read_all_data` (PostgreSQL 14+) | Read-only `pg_dump` **(approved, DB-5)**. It cannot write anything. Never used for restores. |

**Not proposed: a role per domain.** The seven domains (including the approved `platform`) are enforced in code by
the dependency gate. Per-domain database roles would need per-domain connections and a role switch per request, and
cross-domain reads exist by design (Reporting, the support surface). The cost outweighs the benefit now.

### 2.2 How background jobs stay at runtime privilege

- Solid Queue runs inside Puma and uses the `queue` connection, which inherits `production_primary`, so it gets the
  same `DATABASE_URL`, i.e. `wp_app`.
- Recurring jobs (`config/recurring.yml`) and every job therefore run with `wp_runtime` privileges, and never with
  migration or admin rights.
- **Migrations leave the web container's boot.** Today `bin/docker-entrypoint` runs `db:prepare` on every server
  start, which would need DDL rights in the runtime process. Under this design:
  - migrations run in a **separate one-off step** with `DATABASE_URL` set to the `wp_migrator` URL (a Kamal
    `pre-deploy` hook or `kamal app exec`, or a compose one-off `run --rm`);
  - the web container runs **no** schema task.
  - **Approved as DB-4.** It changes `bin/docker-entrypoint` (a runtime script), so implementing it still needs its own
    approval. How the step is wired (Kamal hook or Compose one-off) depends on DB-2.
- `MIGRATION_DATABASE_URL` is present only in the migration step's environment, never in the web container's.

---

## 3. Permission matrix [approved DB-1 — target, not implemented]

| Object | `wp_owner` | `wp_audit_owner` | `wp_migrator` (session role `wp_owner`) | `wp_runtime` (`wp_app`) | `wp_backup` (DB-5) |
|---|---|---|---|---|---|
| Database `work_pulse_production` | — | — | `CONNECT` | `CONNECT` (and `TEMP`, default) | `CONNECT` |
| Schema `public` | `USAGE, CREATE` | `USAGE, CREATE` | via `wp_owner` / `SET ROLE` | `USAGE` only (`CREATE` revoked from `PUBLIC` explicitly) | `USAGE` |
| Business tables (incl. `solid_*`, `active_storage_*`) | owner | — | owner (via role) | `SELECT, INSERT, UPDATE, DELETE` — **no** `TRUNCATE`, `REFERENCES`, `TRIGGER` | `SELECT` (`pg_read_all_data`) |
| Existing append-only tables (`pending_audit_events`, `durable_audit_receipts`, …) | owner | — | owner | the same approved runtime grants as every business table (`SELECT, INSERT, UPDATE, DELETE`, no `TRUNCATE`); the triggers still refuse; no additional hardening (DB-7, §4.4) | `SELECT` |
| `audit_logs`, `payroll_audit_logs`, `user_audit_logs` | owner | — | owner | as business tables (unchanged behaviour) | `SELECT` |
| `schema_migrations`, `ar_internal_metadata` | owner | — | owner | `SELECT` | `SELECT` |
| Sequences (business) | owner | — | owner | `USAGE, SELECT` (not `UPDATE`: no `setval`) | `SELECT` |
| `platform_audit_events` (future) | — | owner | `SET ROLE` only in its own migrations | `SELECT`; `INSERT` on the **non-system columns only** (not `id`, not `occurred_at`); **no** `UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER` | `SELECT` |
| Its sequence / identity | — | owner | — | `USAGE` | `SELECT` |
| Guard functions | owner | owns its own | — | none needed (triggers fire with no `EXECUTE` check on the caller); `EXECUTE` revoked from `PUBLIC` on the audit guard | — |
| `pg_advisory_xact_lock*` | — | — | — | `EXECUTE` (default `PUBLIC`) | — |
| GUCs | — | — | — | user-settable only (`lock_timeout`, `statement_timeout`, …); **not** `session_replication_role` (superuser-only unless granted) | — |

**Default privileges** keep new tables correct without per-migration grants:

```sql
ALTER DEFAULT PRIVILEGES FOR ROLE wp_owner IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO wp_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE wp_owner IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO wp_runtime;
ALTER DEFAULT PRIVILEGES FOR ROLE wp_owner IN SCHEMA public
  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
-- No default privileges FOR ROLE wp_audit_owner: its grants are explicit (§4).
```

*(SQL in this document is design illustration. None of it has been executed.)*

---

## 4. Platform audit protection model (D-2) [approved DB-1 — target, not implemented]

### 4.1 Objects

- **`platform_audit_events`** is owned by `wp_audit_owner` and created in a migration that runs
  `SET LOCAL ROLE wp_audit_owner`. Its fields are those of ADR §6.4: `actor_kind` with a check constraint that exactly
  the matching actor column is set; `occurred_at DEFAULT now()`; `reason` required for `refused` / `failed`; and so on.
- **Guard trigger function** `platform_audit_events_append_only()` is owned by `wp_audit_owner`, with `EXECUTE`
  revoked from `PUBLIC`. Two triggers use it:
  - a row trigger, `BEFORE UPDATE OR DELETE … FOR EACH ROW`;
  - a statement trigger, `BEFORE TRUNCATE … FOR EACH STATEMENT`, which closes the gap the existing guards have.
- **Grants:**
  ```sql
  REVOKE ALL ON platform_audit_events FROM PUBLIC;
  GRANT SELECT ON platform_audit_events TO wp_runtime;
  GRANT INSERT (actor_kind, platform_admin_id, user_id, business_id, support_request_id,
                support_grant_id, support_session_id, action, target_type, target_id,
                outcome, reason, request_id, ip, user_agent, http_method, route,
                changes, metadata) ON platform_audit_events TO wp_runtime;
  GRANT USAGE ON SEQUENCE platform_audit_events_id_seq TO wp_runtime;
  ```
  Because `occurred_at` and `id` are not insertable, the runtime cannot backdate a row. `INSERT … RETURNING id`
  (ActiveRecord) is covered by `SELECT`.
- **ActiveRecord caveat [verified config]:** `config.load_defaults 8.1` keeps `partial_inserts` off, so a plain
  `create!` sends **every** column, including `occurred_at`, and would be refused by the column grant. The platform
  audit model must insert only the granted columns: `self.partial_inserts = true` on that model, or an explicit
  `insert` with the column list. An integration spec (§10.1) proves it.
- **`REFERENCES` for the audit table's foreign keys.** `platform_audit_events` is created as `wp_audit_owner`, but
  the tables its foreign keys point to are owned by `wp_owner`. PostgreSQL needs `REFERENCES` on the referenced
  column to create a foreign key, and `wp_audit_owner` has nothing on `wp_owner`'s tables by design. The migration
  that creates the table therefore grants, **as `wp_owner` (the migrator's session role) and before
  `SET LOCAL ROLE wp_audit_owner`**, exactly one column-level `REFERENCES` per foreign key it declares — on the
  referenced primary-key column only:
  ```sql
  -- One line per foreign key the migration actually declares; nothing else.
  GRANT REFERENCES (id) ON platform_admins TO wp_audit_owner;  -- platform_admin_id (ADR D-2 §6.4)
  GRANT REFERENCES (id) ON users           TO wp_audit_owner;  -- user_id           (ADR D-2 §6.4)
  -- Only if the migration also declares these foreign keys (the ADR does not require them):
  -- GRANT REFERENCES (id) ON businesses       TO wp_audit_owner;  -- business_id
  -- GRANT REFERENCES (id) ON support_requests TO wp_audit_owner;  -- support_request_id
  -- GRANT REFERENCES (id) ON support_grants   TO wp_audit_owner;  -- support_grant_id
  -- GRANT REFERENCES (id) ON support_sessions TO wp_audit_owner;  -- support_session_id
  ```
  - No table-level `REFERENCES`, and no `SELECT`, `INSERT`, `UPDATE` or `DELETE` for `wp_audit_owner` on any
    `wp_owner` table.
  - A referenced table that does not exist yet (the support tables arrive in D-2 Phase 2) gets its foreign key, and
    its single `REFERENCES (id)` grant, in the later migration that adds it.
  - The grants are part of the migration, so they are reviewed with it. The privilege specs (§10.1) assert the exact
    set.
  - **Rollback:** the down-migration drops the table as `wp_audit_owner` (§8, P7) and then, as `wp_owner`, revokes
    each of these grants (`REVOKE REFERENCES (id) ON … FROM wp_audit_owner`). `wp_audit_owner` cannot be dropped
    while it still holds them (§8, P3).
- **No `SECURITY DEFINER` function.** A definer-rights insert function was considered. Column-level grants give the
  same guarantees (fixed timestamp, no update path) without definer-rights code and its `search_path` risks.

### 4.2 Transaction behaviour (fail-closed, D-2)

- **Support reads and downloads:**
  - the platform audit writer inserts the row in **its own transaction** and commits before the controller renders or
    streams anything;
  - the writer **refuses to run inside an already open transaction** (as `Audit::DurableEntry` does), because a
    commit inside an outer transaction is not durable;
  - if the insert fails for any reason (privilege, constraint, connection), the request returns an error with no
    business data;
  - there is no pending-event fallback for platform audit.
- **Lifecycle transitions** (request, approve, revoke, expire, session open and close) write the audit row **in the
  same transaction** as the state change.
- **Failures** are reported through sanitized error reporting, and never by writing to the table that failed.

### 4.3 What is achieved

| Threat | Protection against altering or removing existing platform audit rows | Limits |
|---|---|---|
| **Application bug** (`update_all`, `delete_all`, raw SQL, `TRUNCATE`) | **Yes.** The privilege check refuses before the trigger even runs; the triggers are a second layer. | — |
| **Compromised runtime credential** (`wp_app` password stolen) | **Yes for existing rows.** No `UPDATE` / `DELETE` / `TRUNCATE`; it cannot disable triggers or alter the table (not the owner), cannot `SET ROLE` to an owner (no `SET` membership), and cannot set `session_replication_role`. | It **can insert misleading new rows** (for example with a forged `actor_kind` and actor IDs), **flood** the table and **read** it. Integrity of the history, not authenticity of new entries. |
| **SQL injection under runtime credentials** | Same as above. Also no `COPY … PROGRAM`, no file access, no role creation (non-superuser). | Same as above. Business tables remain writable through DML, as for any web application. |
| **Migration credential** (`wp_migrator`) | **No.** It can `SET ROLE wp_audit_owner` and therefore alter, disable or drop the guard and change rows. | Mitigated only operationally: the credential exists only in the deploy step, never in the runtime container, and migrations are reviewed. |
| **Database superuser / infrastructure administrator** (`work_pulse`, host root, volume or backup access) | **None.** A superuser bypasses every privilege and trigger; host access can edit data files or restore an altered backup. | Out of scope by design. Detection would need off-host copies (for example periodic export of audit rows or a hash chain to separate storage), which is an optional later control (ADR §6.4). |

### 4.4 Existing business audit — preserved

- No change to `audit_logs`, `AuditLoggable`, `Audit::DurableEntry`, `pending_audit_events` delivery, the guard
  triggers or the DR timeline. Under the new roles they keep working with the same `INSERT` / `SELECT` (and
  guard-permitted `UPDATE`) access.
- They also gain protection **without any code change**: once `wp_app` is no longer owner or superuser, it cannot
  disable their triggers or truncate them (no `TRUNCATE` grant).
- **What changes for them, and what does not.** Today the runtime is their owner and a superuser. After P5 it has the
  approved runtime grants every business table gets (`SELECT, INSERT, UPDATE, DELETE`; no `TRUNCATE`, no DDL, not
  owner). Their triggers, constraints and write paths are unchanged.
- **No additional hardening in this migration (DB-7, approved).** Revoking `DELETE` (and, where the guard allows no update,
  `UPDATE`) on the append-only business audit tables, and adding `BEFORE TRUNCATE` triggers, are **not** part of the
  role migration. They need a separate review of every legitimate write path (for example `pending_audit_events`
  resolution updates) and their own decision. The business audit log is not redesigned.

---

## 5. Row-level security — assessment

**Decision: RLS is deferred (DB-10, approved).** It is not introduced with the role split. It is revisited only after
the role model is live and these prerequisites hold (none is implemented):

- the runtime role is neither superuser nor table owner;
- indirectly tenant-owned tables have an enforceable tenant relationship (denormalized `business_id` with a matching
  constraint, or a parent-based policy);
- `users.business_id` is NOT NULL;
- cross-business jobs establish explicit tenant context;
- tenant context is transaction-scoped (never session-level);
- tests prove isolation when pooled connections are reused.

The details follow.

**What must change before RLS can be trusted:**
1. **Runtime role neither superuser nor table owner** (this document), or `FORCE ROW LEVEL SECURITY` on every
   protected table, and **no `BYPASSRLS`**.
2. **Tenant column coverage:**
   - 52 tables are `indirect` in `docs/architecture/tenant-ownership.yml`. Each needs either a denormalized
     `business_id` (backfill plus a constraint proving it matches the parent) or an `EXISTS` policy through its parent
     (query cost);
   - `users.business_id` must become `NOT NULL`.
3. **Explicit cross-tenant paths:**
   - recurring schedulers iterate all businesses (e.g. `Finance::GenerateDueRecurringExpensesJob`,
     `Payroll::AutoGenerateJob`);
   - the platform's support surface reads the granted business only;
   - `solid_*` and Active Storage blob tables are global;
   - each needs either a policy-free table or a separate, audited role.

**Connection pooling and tenant context:**
- Rails does not wrap a request in a transaction. `SET app.business_id = …` at session level stays on the pooled
  connection and **leaks into the next request or job** that checks it out.
- Only transaction-scoped context is safe: `SET LOCAL` / `set_config(…, true)`. That needs every tenant query inside a
  transaction that sets it first, or a checkout/checkin hook that sets and resets it, proven by a spec that reuses one
  connection for two businesses.
- PgBouncer in transaction-pooling mode would break session variables entirely.

**Background jobs:**
- Each job would set its business explicitly at the start of a transaction, from a job argument and never from global
  state.
- Jobs that span businesses would run per business, each in its own transaction with its own context. A job without a
  context would see **no rows** (fail closed), never all rows.

**Testing cross-business isolation:**
- Two or three similarly shaped businesses (same branch names, role names and employee codes).
- For each protected table, run as the runtime role:
  - with context A, no row of B is visible or updatable;
  - with no context, nothing is visible;
  - after a request for A, the same pooled connection used for B sees only B.
- Plus job specs for each recurring scheduler.

**Why defer:** application-level scoping (Pundit, scoped lookups, the tenant registry spec) is the enforced
mechanism today. RLS without (1)–(3) adds risk (silent empty results, leaked context) without real protection. The
role split is the prerequisite either way.

---

## 6. Environment-by-environment configuration plan [approved DB-1 / DB-4 / DB-6 — not implemented]

### 6.1 Single source of privileges

Because schema loads do not carry grants (§1.2), privileges live in **one idempotent provisioning script plus one
idempotent grants task**, both to be versioned in the repository in phase P1 (**neither exists yet**):

- `db/roles/provision.sql` — run by an administrator:
  - `CREATE ROLE … IF NOT EXISTS` (via `DO` blocks);
  - memberships;
  - `ALTER ROLE wp_migrator SET role = 'wp_owner'`;
  - `REVOKE CREATE ON SCHEMA public FROM PUBLIC`;
  - default privileges.

  Passwords are never in the file.
- `bin/rails db:privileges:apply` — run by an administrator after the first ownership transfer, and by CI after
  every schema load:
  - `ALTER … OWNER` for any object not owned by the right role;
  - grants for any object missing them, with the platform audit table's grants applied explicitly.

  Re-runnable; it reports what it changed.

Default privileges make this a safety net in Production: tables created by `wp_migrator` already get the right grants.

### 6.2 Per environment

| Environment | Runtime connection | Migrations / schema load | Notes |
|---|---|---|---|
| **Development** | Unchanged by default (`postgres`). Optional `DB_USERNAME=wp_app` to try runtime privileges locally. | `postgres` (or `wp_migrator`) | No forced change; developers keep a superuser for local resets. Local server is 14.x: `INHERIT FALSE, SET TRUE` membership options need **PostgreSQL 16** — on 14 use `NOINHERIT` roles plus `SET ROLE` instead (document both). |
| **Test (local)** | Unchanged (`postgres`): the suite needs `TRUNCATE` and owner rights for its harnesses. | `postgres` | Privilege specs (§10.1) skip locally only when the roles are absent and `CI` is unset, and say so in the output. |
| **CI** | Suite unchanged (`postgres`). | `db:test:prepare` as `postgres`, then `db/roles/provision.sql` + `db:privileges:apply` (`ALTER … OWNER` to `wp_owner` / `wp_audit_owner`, grants) | Privilege specs connect **as `wp_app` and `wp_migrator`** with their own CI-only passwords, and **fail** if the roles are missing. CI keeps PostgreSQL 16, matching Production. |
| **Staging** | **No staging environment is defined in the repository** **[verified: no `config/environments/staging.rb`, no staging deploy config]**. | — | **Rehearsal (DB-6, approved):** a disposable PostgreSQL 16 database restored from a backup, used to rehearse phases P3–P6 (§7 phase R). Not a permanent environment. |
| **Production** | `DATABASE_URL` → `wp_app` | One-off migration step with `DATABASE_URL` → `wp_migrator`; web boot runs no schema task (DB-4) | `work_pulse` removed from all app env vars, password rotated, operator-held and local-only (DB-9). Path and host: **DB-2 OPEN**. |

**Rails configuration:** `config/database.yml` needs **no change**. Production already reads `DATABASE_URL`, and the
migration step sets a different `DATABASE_URL` for its process only. The required code change is in
`bin/docker-entrypoint`:
- stop running `db:prepare` and the solid-schema loader at web boot;
- move both to the migration step.

---

## 7. Migration and rollout phases [approved sequence — none executed, none authorized]

### 7.0 Approved lifecycle

The owner approved this order (DB-1, DB-3, DB-4, DB-6, DB-8, DB-9). **It does not authorize any step.** Each phase
below needs its own explicit approval, and **every Production phase waits for DB-2**.

1. Separate migration execution from web boot (DB-4) — P2.
2. Provision roles and grants through a repeatable process — written and tested in P1 (repository and CI only); run
   in Production only in P3, **after a successful R**.
3. Rehearse on a disposable database restored from a backup (DB-6) — phase R.
4. Verify privileges and application compatibility — in R, then again in Production after P5.
5. Transfer ownership during a planned maintenance window (DB-3) — P4.
6. Switch runtime credentials — P5.
7. Keep the administrative credential operator-held and local-only (DB-9) — P6.
8. Enable superuser refusal only after stabilization (DB-8 Stage 2) — P8.

**Execution order** (each step still needs its own approval):
- **P1 first.** It is repository and CI only and has no Production dependency.
- **P0** (read-only, closes DB-2) completes before R and before any Production phase.
- **R next.** It rehearses P3–P6 with the P1 scripts and the P2 entrypoint code (written, not necessarily deployed).
- **P3 only after a successful R.**
- **P2 and S1** (DB-8 Stage 1 warning) are ordinary Production releases. They ship after DB-2 is closed and before
  P5.
- Then **P3 → P4 → P5 → P6 → P7 → P8**.

### 7.0.1 Phases

| Phase | What | Where | Lock / break risk |
|---|---|---|---|
| **P0 Verify** (read-only, **closes DB-2**) | An operator runs the §7.1 queries and records: the live deployment path (Compose or Kamal), where PostgreSQL runs, role attributes, owners, PostgreSQL version, **whether `PUBLIC` has `CREATE` on schema `public`** (needed for the P3 rollback), and whether backups run and restore. Needs an explicitly approved verification process. | Production (operator) | None (read-only) |
| **P1 Repository** | `db/roles/provision.sql`, `db:privileges:apply`, CI provisioning, privilege specs (§10.1). Suite unchanged. No runtime code. | dev / CI | None in Production. |
| **P2 Deploy split** (DB-4) | Migrations move to a one-off deployment step; web boot runs no schema task. Still the old credential. | Production deploy | A deploy with pending migrations must run the step first, or the new code runs against an old schema. Order the step before the app restart. Wiring depends on DB-2. |
| **S1 Superuser warning** (DB-8 Stage 1) | Runtime code (boot check, §7.3) in an ordinary application release. Once deployed it runs in **every** environment, including Production, where it logs a security warning on every boot until P5 (Production still connects as a superuser). It never stops the application. | Production release | No functional effect; expect the warning in Production logs and error reporting until P5. |
| **R Rehearsal** (DB-6) | On a disposable PostgreSQL 16 database restored from a backup: restore verification, P3, P4 (timed), P5 with the application booted as `wp_app` (smoke test of web and jobs), §7.1 queries, §10.1 privilege checks, P6 checks, and a restore of the rehearsed database with the administrative credential. Destroyed afterwards. | Disposable copy | None for Production. The copy holds Production data and is handled with Production controls. Obtaining the backup needs DB-2 and explicit approval. |
| **P3 Create roles** | Run `provision.sql` as `work_pulse`; set passwords for `wp_migrator`, `wp_app`, `wp_app_next`, `wp_backup` from the secret store; default privileges. | Production | `CREATE ROLE` / `GRANT ROLE` / default privileges take no table locks. |
| **P4 Ownership transfer** (DB-3) | **In a planned maintenance window with web and jobs stopped:** `ALTER TABLE … OWNER TO wp_owner` for every business table (owned sequences follow), `ALTER FUNCTION … OWNER TO wp_owner` for the 15 functions, `GRANT CREATE ON SCHEMA public TO wp_owner, wp_audit_owner` (schema `public` belongs to the database owner, so only the administrator can grant this; `wp_audit_owner` needs it for P7), then `db:privileges:apply`. Explicit per-object statements (bootstrap superuser: no `REASSIGN OWNED`). | Production | **`ALTER TABLE … OWNER` takes an `ACCESS EXCLUSIVE` lock on each table.** The window removes contention; its length comes from rehearsal R. `GRANT` statements update catalog entries in the same window. |
| **P5 Switch runtime** | Set `DATABASE_URL` to `wp_app`; deploy / restart. Keep `work_pulse` working until verified. Re-run the §7.1 queries and smoke test. | Production | Connections are re-established on restart. Old credential still valid, so rollback is instant (§8). Watch for `permission denied` in logs. |
| **P6 Lock down admin** (DB-9) | Rotate the `work_pulse` password; remove it from every app env and secret; restrict it in `pg_hba.conf` to local / socket access. Move backups to `wp_backup` (DB-5) and restores to the administrative credential (§7.2). | Production | **Invalidates the old credential.** Anything still using it fails: backup cron (`pg_dump $DATABASE_URL`), restore docs, `kamal dbc`, operator scripts. Inventory them in P0. |
| **P7 Platform audit** (D-2 Phase 1) | Migration creates `platform_audit_events` under `SET LOCAL ROLE wp_audit_owner` with the §4 grants and triggers. | Production | New table; no lock on existing tables. |
| **P8 Enforce** (DB-8 Stage 2) | After P5–P6 have been stable for an agreed period, enable the boot refusal for superuser connections in Production, with an explicit release approval. | Production | A misconfigured credential stops the app at boot. That is the intended effect, so roll out with the previous release ready. |

**Zero-downtime summary:**
- P1, P3 and P7 are online; R is off Production.
- P2, S1, P5 and P8 are ordinary deploys.
- **P4 is the only step that locks every table.** It runs in the planned maintenance window (DB-3).

### 7.1 Verification queries (read-only, for the operator — not run here)

```sql
-- Runtime connection attributes (expect after P5: f, f, f, f)
SELECT rolname, rolsuper, rolcreaterole, rolcreatedb, rolbypassrls
FROM pg_roles WHERE rolname = current_user;

-- Any business object not owned by wp_owner / wp_audit_owner (expect 0 rows after P4)
SELECT c.relname, c.relkind, pg_get_userbyid(c.relowner) AS owner
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind IN ('r','p','S','v','m')
  AND pg_get_userbyid(c.relowner) NOT IN ('wp_owner','wp_audit_owner');

-- Functions not owned by the expected roles (expect 0 rows after P4)
SELECT p.proname, pg_get_userbyid(p.proowner)
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public' AND pg_get_userbyid(p.proowner) NOT IN ('wp_owner','wp_audit_owner');

-- Platform audit privileges of the runtime (after P7).
-- INSERT is granted per column, so it does NOT appear in role_table_grants. Check both levels.
-- Never "fix" a missing table-level INSERT by granting it: that would let the runtime set id / occurred_at.

-- (a) Table-level grants: expect exactly one row, SELECT
SELECT privilege_type FROM information_schema.role_table_grants
WHERE table_schema = 'public' AND table_name = 'platform_audit_events' AND grantee = 'wp_runtime';

-- (b) Column-level INSERT: expect exactly the columns of the §4.1 grant, never id or occurred_at
SELECT column_name FROM information_schema.column_privileges
WHERE table_schema = 'public' AND table_name = 'platform_audit_events'
  AND grantee = 'wp_runtime' AND privilege_type = 'INSERT'
ORDER BY column_name;

-- (c) Explicit negatives: expect f for every column
SELECT has_column_privilege('wp_runtime', 'public.platform_audit_events', 'id',          'INSERT') AS insert_id,
       has_column_privilege('wp_runtime', 'public.platform_audit_events', 'occurred_at', 'INSERT') AS insert_occurred_at,
       has_table_privilege ('wp_runtime', 'public.platform_audit_events', 'INSERT')   AS table_wide_insert,
       has_table_privilege ('wp_runtime', 'public.platform_audit_events', 'UPDATE')   AS can_update,
       has_table_privilege ('wp_runtime', 'public.platform_audit_events', 'DELETE')   AS can_delete,
       has_table_privilege ('wp_runtime', 'public.platform_audit_events', 'TRUNCATE') AS can_truncate;

-- (d) REFERENCES held by wp_audit_owner: expect exactly one (id) row per foreign key of §4.1, nothing table-level
SELECT table_name, column_name FROM information_schema.column_privileges
WHERE grantee = 'wp_audit_owner' AND privilege_type = 'REFERENCES' ORDER BY table_name;

-- PUBLIC must not create in public (expect f)
SELECT has_schema_privilege('public', 'public', 'CREATE');

-- Server version (expect 16.x)
SHOW server_version;
```

### 7.2 Backups and restore

- **Backups use the read-only `wp_backup` role (DB-5).**
- **Restores use the administrative credential only** (`work_pulse`, operator-held and local, DB-9).
  **The runtime credential is never used for restores or any other administrative operation.**
- **Backup integrity and restore verification are part of rehearsal R (DB-6):** the rehearsal restores a real backup,
  checks it (`pg_restore --list`, row counts of key tables, application boot), and records the restore time.
- **`pg_dump` does not include roles.** After P3, a restore into a fresh cluster needs the roles first:
  `pg_dumpall --roles-only` (no passwords stored in the repository), or `db/roles/provision.sql`.
- **Every role the dump refers to must exist before the restore.** Dumps keep ownership (no `-O`), so a restore
  recreates `wp_owner` / `wp_audit_owner` ownership and fails on missing roles.
- **`pg_restore --clean … -d $DATABASE_URL`** (as in `docs/rollback_strategy.md`) **will fail after P5**, because
  `DATABASE_URL` is then `wp_app`, which cannot drop or own objects. The restore procedure must use the admin
  connection. That doc is updated in P6.
- The backup file contains every row, including platform audit rows. Its storage is part of the audit's integrity
  (§4.3) and should be encrypted at rest.
- `docs/rollback_strategy.md` and `docs/deployment_checklist.md` describe **today's** procedure and stay correct until
  P2 / P6. They are updated as part of those phases, not before.

### 7.3 Superuser detection (DB-8, approved — not implemented)

**Stage 1 — warning:**
- At boot (and optionally periodically), the application checks `rolsuper` for `current_user`.
- When it is a superuser, it emits a clear security warning in the log and error reporting.
- It does **not** stop. Development, test, CI and today's Production keep working.

**Stage 2 — enforcement:**
- In Production only, the application refuses to start when connected as a superuser.
- Activated only after the role migration (P5, P6) is verified and stable for an agreed period (P8), and only with an
  explicit release / implementation approval.

**Placement:** Stage 1 ships as its own application release (phase S1). Once deployed, it runs in Production too,
where it warns on every boot until P5. Stage 2 is phase P8. P1 contains neither.

**Neither stage is added now.** Both are runtime code, each needing its own approval.

---

## 8. Rollback plan

| After | Rollback | Data effect |
|---|---|---|
| P1 | Revert the PR. | None |
| P2 | Restore `db:prepare` at boot (revert the entrypoint change). | None |
| R | Destroy the disposable database. | None (Production untouched) |
| P3 | Only valid **before P4** (after P4, roll back P4 first). As `work_pulse`, in order: (1) revoke the default privileges P3 created — `ALTER DEFAULT PRIVILEGES FOR ROLE wp_owner IN SCHEMA public REVOKE SELECT, INSERT, UPDATE, DELETE ON TABLES FROM wp_runtime;` the same for `USAGE, SELECT ON SEQUENCES`, and `… GRANT EXECUTE ON FUNCTIONS TO PUBLIC` to remove the function entry — because `DROP ROLE` refuses while a default-privilege entry refers to the role; (2) revoke any explicit grant made to the new roles (for example `REVOKE CREATE ON SCHEMA public FROM wp_owner, wp_audit_owner`, or the `REFERENCES` grants of §4.1); (3) `DROP ROLE wp_app, wp_app_next, wp_migrator, wp_backup, wp_runtime, wp_audit_owner, wp_owner;` (memberships go with the roles); (4) if `DROP ROLE` still reports dependencies, read them from the error detail and revoke them individually. **`DROP OWNED BY` only when the role owns nothing**: it drops every object the role owns in the current database (after P4 that would be every business table) and must be run in each database separately, so it is never used once P4 has started; (5) restore `GRANT CREATE ON SCHEMA public TO PUBLIC` **only if P0 recorded that `PUBLIC` had it** before P3. | None |
| P4 | Usually **no rollback needed**: `work_pulse` is superuser and works regardless of ownership. If required, `ALTER … OWNER TO work_pulse` per object, in the same kind of window. | None |
| P5 | **Before P6 only:** set `DATABASE_URL` back to `work_pulse` and restart. Instant, because the old credential is kept until P6. For a problem with the `wp_app` login itself (not with the role model), switch to `wp_app_next` instead. | None |
| P6 | The administrative credential is operator-held and local-only from here, so **the application is never rolled back to it**: a runtime credential problem is handled by switching `DATABASE_URL` between `wp_app` and `wp_app_next` (and resetting the other's password). Undoing the lockdown itself (re-issuing an admin credential the app could use) would reverse DB-9 and needs an explicit owner decision. | None |
| S1 | Revert the release; no data or privilege effect. | None |
| P7 | Normal down-migration (by `wp_migrator` via `SET ROLE wp_audit_owner`) **only before any audit rows exist**, followed by revoking the `REFERENCES (id)` grants of §4.1 as `wp_owner`. Once rows exist, the table is never dropped, the same rule as `docs/durable_audit_operations.md`. | Audit rows are never deleted |
| P8 | Disable the enforcement (release rollback); Stage 1 warning remains. | None |

---

## 9. Security threat model (summary)

| Actor / vector | Today | After P5 (+P7) |
|---|---|---|
| Application bug writing audit rows | Triggers stop row updates/deletes; `TRUNCATE` and trigger disabling possible | Privileges **and** triggers stop it; no `TRUNCATE`, no trigger changes |
| SQL injection | Full database and cluster control (superuser: `COPY … PROGRAM`, role creation, file reads) | DML on business tables only; no DDL, no role or file access; platform audit append-only |
| Stolen runtime credential | Same as superuser | Same as SQL injection; rotate via `wp_app` ↔ `wp_app_next` |
| Mistaken console command (`kamal console`) | Anything | DML only; DDL and repairs need the migrator or admin credential deliberately |
| Stolen migration credential | (same credential as runtime today) | Full schema control including platform audit; mitigated by never shipping it in runtime containers and by review |
| Database superuser / host administrator | Full control | **Full control — no protection claimed** |
| Backup theft | All data | All data, including platform audit; encrypt backups at rest |
| Cross-tenant read through app bug | Prevented only by application scoping | Unchanged (RLS deferred, §5) |

---

## 10. Decisions and approvals

Recorded in full in `docs/adr_database_roles.md`.

| # | Decision | Status |
|---|---|---|
| DB-1 | Adopt the least-privilege role model (§2) | **Approved** |
| DB-2 | Confirm the live Production deployment path and PostgreSQL location | **OPEN** — needs an explicitly approved verification (P0); blocks every Production phase |
| DB-3 | Ownership transfer in a planned maintenance window | **Approved** |
| DB-4 | Migrations out of web boot into a deployment step | **Approved** |
| DB-5 | Read-only backup role `wp_backup` | **Approved** |
| DB-6 | Rehearse on a throwaway database restored from a backup | **Approved** |
| DB-7 | Defer additional hardening of existing business audit tables | **Approved** |
| DB-8 | Warn on superuser first; refuse only after stabilization | **Approved** |
| DB-9 | `work_pulse` operator-held, local-only | **Approved** |
| DB-10 | Defer RLS | **Approved** |

**Approval of the architecture does not authorize implementation.** Each of P0, P1, P2, S1, R, P3–P8 needs its
own explicit approval.
- P1 is repository-only.
- P0 and R involve Production data or access.
- P2, S1 and P3–P8 change Production configuration, credentials, ownership or runtime behaviour.

### 10.1 Security test strategy

| Check | Kind | How |
|---|---|---|
| Runtime role is not superuser, has no `CREATEROLE` / `CREATEDB` / `BYPASSRLS` | PostgreSQL integration (CI, connected as `wp_app`) + P0/P5 operator query | `SELECT rolsuper, … FROM pg_roles WHERE rolname = current_user` |
| Runtime cannot `UPDATE` / `DELETE` / `TRUNCATE` `platform_audit_events` | PostgreSQL integration | Expect `ActiveRecord::StatementInvalid` wrapping `PG::InsufficientPrivilege` for each |
| Runtime cannot disable the guard or alter ownership | PostgreSQL integration | `ALTER TABLE … DISABLE TRIGGER ALL`, `DROP TRIGGER`, `ALTER TABLE … OWNER TO wp_app`, `SET session_replication_role = replica` → each refused |
| Runtime cannot set `occurred_at` or `id` | PostgreSQL integration | `INSERT … (occurred_at)` and `INSERT … (id)` → `PG::InsufficientPrivilege`; §7.1 (b) and (c) as assertions |
| `wp_audit_owner` holds only the `REFERENCES (id)` grants its foreign keys need | PostgreSQL integration | §7.1 (d) as an assertion; no table-level privilege on any `wp_owner` table |
| Audit insertion works and returns the id | PostgreSQL integration | `INSERT … RETURNING id` as `wp_app` |
| Guard fires even for the owner role's DML | PostgreSQL integration | As `wp_audit_owner` via `SET ROLE`: `UPDATE` / `DELETE` / `TRUNCATE` → trigger exception |
| Audit failure returns no protected data | RSpec (request spec, no special roles) | Stub the writer to raise: response has no business data; writer refuses inside an open transaction |
| Migration role creates tables owned by `wp_owner`, with runtime grants via default privileges | PostgreSQL integration | As `wp_migrator`: create a scratch table in a rolled-back transaction, check `relowner` and `has_table_privilege('wp_runtime', …)` |
| No business table missing runtime DML; no object owned by an unexpected role | PostgreSQL integration (CI, after `db:privileges:apply`) | The §7.1 queries as assertions |
| Business audit behaviour unchanged | Existing RSpec (`spec/models/durable_audit_database_guards_spec.rb`, audit service specs) | Unchanged, plus one integration example writing an `audit_logs` entry as `wp_app` |

RSpec (default suite, superuser connection) covers application behaviour. The privilege checks need real roles and
run in a separate CI spec group, which fails when the roles are missing in CI.
