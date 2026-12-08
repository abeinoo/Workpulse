# Database roles — least-privilege design

**Status:** Proposed design. **Nothing is implemented.** No role, credential, configuration, migration or schema has
been changed. Every phase in §7 needs owner approval.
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
- **[recommendation]** — the proposal.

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

## 2. Target role architecture [recommendation]

```mermaid
flowchart TB
  subgraph cluster["PostgreSQL cluster"]
    admin["work_pulse (existing bootstrap superuser)<br/>LOGIN, SUPERUSER<br/>break-glass administration only"]
    owner["wp_owner<br/>NOLOGIN<br/>owns business schema objects"]
    auditowner["wp_audit_owner<br/>NOLOGIN<br/>owns platform_audit_events + guard"]
    runtime["wp_runtime<br/>NOLOGIN<br/>runtime privileges (DML)"]
    migrator["wp_migrator<br/>LOGIN<br/>deploy-time migrations only"]
    app["wp_app / wp_app_next<br/>LOGIN<br/>Puma + Solid Queue"]
    backup["wp_backup (optional)<br/>LOGIN, member of pg_read_all_data"]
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
| `work_pulse` (existing) | LOGIN | SUPERUSER (bootstrap) | Break-glass administration: role creation, ownership transfer, restores, extensions. **Removed from every application environment variable.** It cannot be dropped and `REASSIGN OWNED BY` cannot move objects off it, because it is the bootstrap superuser **[documented behaviour]**; objects are moved with explicit `ALTER … OWNER TO` instead (§7). |
| `wp_owner` | NOLOGIN | none | Owns all business tables, sequences, functions and triggers, and holds `CREATE` on schema `public`. Nobody connects as it. |
| `wp_audit_owner` | NOLOGIN | none | Owns `platform_audit_events`, its sequence and its guard function (D-2). It is deliberately **not** `wp_owner`, so the business schema owner has no implicit rights over the platform audit. |
| `wp_migrator` | LOGIN | NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS | Runs `db:migrate` in a deploy step. `GRANT wp_owner TO wp_migrator WITH INHERIT FALSE, SET TRUE` plus `ALTER ROLE wp_migrator SET role = 'wp_owner'`, so every object it creates is owned by `wp_owner`. `GRANT wp_audit_owner TO wp_migrator WITH INHERIT FALSE, SET TRUE` lets a migration that changes the platform audit table `SET LOCAL ROLE wp_audit_owner` explicitly. |
| `wp_runtime` | NOLOGIN | none | Holds every runtime privilege, so login credentials can be rotated without re-granting. |
| `wp_app`, `wp_app_next` | LOGIN | NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS; `GRANT wp_runtime TO … WITH INHERIT TRUE, SET FALSE` | Runtime credential for Puma and Solid Queue. Two login roles allow overlap-free rotation: switch `DATABASE_URL` to the other, deploy, then change the old one's password. |
| `wp_backup` (optional) | LOGIN | member of `pg_read_all_data` (PostgreSQL 14+) | Read-only `pg_dump`. It cannot write anything. Optional; see §10. |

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
  - This is a runtime-script change and needs approval (§10, decision DB-4).
- `MIGRATION_DATABASE_URL` is present only in the migration step's environment, never in the web container's.

---

## 3. Permission matrix [recommendation]

| Object | `wp_owner` | `wp_audit_owner` | `wp_migrator` (session role `wp_owner`) | `wp_runtime` (`wp_app`) | `wp_backup` |
|---|---|---|---|---|---|
| Database `work_pulse_production` | — | — | `CONNECT` | `CONNECT` (and `TEMP`, default) | `CONNECT` |
| Schema `public` | `USAGE, CREATE` | `USAGE, CREATE` | via `wp_owner` / `SET ROLE` | `USAGE` only (`CREATE` revoked from `PUBLIC` explicitly) | `USAGE` |
| Business tables (incl. `solid_*`, `active_storage_*`) | owner | — | owner (via role) | `SELECT, INSERT, UPDATE, DELETE` — **no** `TRUNCATE`, `REFERENCES`, `TRIGGER` | `SELECT` (`pg_read_all_data`) |
| Existing append-only tables (`pending_audit_events`, `durable_audit_receipts`, …) | owner | — | owner | as business tables today — the triggers still refuse; tightening is optional (§4.4) | `SELECT` |
| `audit_logs`, `payroll_audit_logs`, `user_audit_logs` | owner | — | owner | as business tables (unchanged behaviour) | `SELECT` |
| `schema_migrations`, `ar_internal_metadata` | owner | — | owner | `SELECT` | `SELECT` |
| Sequences (business) | owner | — | owner | `USAGE, SELECT` (not `UPDATE`: no `setval`) | `SELECT` |
| `platform_audit_events` (future) | — | owner | `SET ROLE` only in its own migrations | `SELECT`; `INSERT` on the **non-system columns only** (not `id`, not `occurred_at`); **no** `UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER` | `SELECT` |
| Its sequence / identity | — | owner | — | `USAGE` | `SELECT` |
| Guard functions | owner of their table's owner role | owns its own | — | none needed (triggers fire with no `EXECUTE` check on the caller); `EXECUTE` revoked from `PUBLIC` on the audit guard | — |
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

## 4. Platform audit protection model (D-2) [recommendation]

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
- **Optional further hardening (decision DB-7, not proposed for the first step):** revoke `DELETE` (and, where the
  guard allows no update, `UPDATE`) on the append-only business audit tables, and add `BEFORE TRUNCATE` triggers.
  This must first be checked against every legitimate write path (for example `pending_audit_events` resolution
  updates).

---

## 5. Row-level security — assessment

**Recommendation: defer RLS.** Do not introduce it with the role split. Revisit after the role model is live and
tenant columns are complete.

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

## 6. Environment-by-environment configuration plan [recommendation]

### 6.1 Single source of privileges

Because schema loads do not carry grants (§1.2), privileges live in **one idempotent provisioning script plus one
idempotent grants task**, both versioned in the repository:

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
| **Test (local)** | Unchanged (`postgres`): the suite needs `TRUNCATE` and owner rights for its harnesses. | `postgres` | Privilege specs (§8) skip locally only when the roles are absent and `CI` is unset, and say so in the output. |
| **CI** | Suite unchanged (`postgres`). | `db:test:prepare` as `postgres`, then `db/roles/provision.sql` + `db:privileges:apply` (`ALTER … OWNER` to `wp_owner` / `wp_audit_owner`, grants) | Privilege specs connect **as `wp_app` and `wp_migrator`** with their own CI-only passwords, and **fail** if the roles are missing. CI keeps PostgreSQL 16, matching Production. |
| **Staging** | **No staging environment is defined in the repository** **[verified: no `config/environments/staging.rb`, no staging deploy config]**. | — | Recommended: a one-off staging copy (restored backup on a disposable cluster) to rehearse §7 phases P3–P5 before Production — decision DB-6. |
| **Production** | `DATABASE_URL` → `wp_app` | One-off migration step with `DATABASE_URL` → `wp_migrator`; web boot runs no schema task | `work_pulse` removed from all app env vars; its password rotated and held by the operator only. |

**Rails configuration:** `config/database.yml` needs **no change**. Production already reads `DATABASE_URL`, and the
migration step sets a different `DATABASE_URL` for its process only. The required code change is in
`bin/docker-entrypoint`:
- stop running `db:prepare` and the solid-schema loader at web boot;
- move both to the migration step.

---

## 7. Migration and rollout phases [recommendation — none executed]

Each phase is separately approvable, reversible, and verified before the next. Production phases need a fresh,
restore-tested backup.

| Phase | What | Where | Lock / break risk |
|---|---|---|---|
| **P0 Verify** (read-only) | An operator runs the §7.1 queries: role attributes, owners, PostgreSQL version, `CREATE` on `public`, which deploy path is live, where the database runs, whether backups run and restore. | Production (operator) | None (read-only) |
| **P1 Repository** | `db/roles/provision.sql`, `db:privileges:apply`, CI provisioning, privilege specs (§8). Suite unchanged. | dev / CI | None in Production |
| **P2 Deploy split** | Migrations move to a one-off step (`pre-deploy` hook or compose `run --rm`); web boot runs no schema task. Still the old credential. | Production deploy | A deploy with pending migrations must run the step first, or the new code runs against an old schema. Order the step before the app restart. |
| **P3 Create roles** | Run `provision.sql` as `work_pulse`; set passwords for `wp_migrator`, `wp_app`, `wp_app_next` from the secret store; default privileges. | Production | `CREATE ROLE` / `GRANT ROLE` / default privileges take no table locks. |
| **P4 Ownership transfer** | `ALTER TABLE … OWNER TO wp_owner` for every business table (owned sequences follow), `ALTER FUNCTION … OWNER TO wp_owner` for the 15 functions, `GRANT CREATE ON SCHEMA public TO wp_owner`, then `db:privileges:apply`. Explicit per-object statements (bootstrap superuser: no `REASSIGN OWNED`). | Production | **`ALTER TABLE … OWNER` takes an `ACCESS EXCLUSIVE` lock on each table.** It is quick, but it waits for and blocks every query on that table, including Solid Queue polling. Recommended: a short maintenance window with web and jobs stopped (decision DB-3); alternative: per table with `SET lock_timeout = '2s'` and retry. `GRANT` statements update catalog entries; run them in the same window. |
| **P5 Switch runtime** | Set `DATABASE_URL` to `wp_app`; deploy / restart. Keep `work_pulse` working until verified. | Production | Connections are re-established on restart. Old credential is still valid, so rollback is instant (§8). Watch for `permission denied` errors in logs. |
| **P6 Lock down admin** | Rotate the `work_pulse` password; remove it from every app env and secret; restrict it in `pg_hba.conf` to local / socket access. Update backup and restore commands to `wp_backup` / admin (§7.2). | Production | **Invalidates the old credential.** Anything still using it fails: backup cron (`pg_dump $DATABASE_URL`), restore docs, `kamal dbc`, operator scripts. Inventory them in P0. |
| **P7 Platform audit** (D-2 Phase 1) | Migration creates `platform_audit_events` under `SET LOCAL ROLE wp_audit_owner` with the §4 grants and triggers. | Production | New table; no lock on existing tables. |

**Zero-downtime summary:**
- P1, P3 and P7 are online.
- P2 and P5 are ordinary deploys.
- **P4 is the only step that locks every table.** On a single server, a few minutes' maintenance window is the
  simplest safe option.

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

-- Runtime privileges on the platform audit table (expect SELECT, INSERT only)
SELECT privilege_type FROM information_schema.role_table_grants
WHERE table_name = 'platform_audit_events' AND grantee = 'wp_runtime';

-- PUBLIC must not create in public (expect f)
SELECT has_schema_privilege('public', 'public', 'CREATE');

-- Server version (expect 16.x)
SHOW server_version;
```

### 7.2 Backups and restore

- **`pg_dump` does not include roles.** After P3, a restore into a fresh cluster needs the roles first:
  `pg_dumpall --roles-only` (no passwords stored in the repository), or `db/roles/provision.sql`.
- Dumps keep ownership (no `-O`), so a restore recreates `wp_owner` / `wp_audit_owner` ownership. The restore runs as
  an administrator.
- **`pg_restore --clean … -d $DATABASE_URL`** (as in `docs/rollback_strategy.md`) **will fail after P5**, because
  `DATABASE_URL` is then `wp_app`, which cannot drop or own objects. The restore procedure must use the admin
  connection. That doc is updated in P6.
- The backup credential is either `work_pulse` (status quo) or the read-only `wp_backup` (decision DB-5). The backup
  file contains every platform audit row; its storage is part of the audit's integrity (§4.3).

---

## 8. Rollback plan

| After | Rollback | Data effect |
|---|---|---|
| P1 | Revert the PR. | None |
| P2 | Restore `db:prepare` at boot (revert the entrypoint change). | None |
| P3 | `DROP ROLE` the new roles (nothing is owned by them yet). | None |
| P4 | Usually **no rollback needed**: `work_pulse` is superuser and works regardless of ownership. If required, `ALTER … OWNER TO work_pulse` per object, in the same kind of window. | None |
| P5 | Set `DATABASE_URL` back to `work_pulse` and restart. Instant, because the old credential is kept until P6. | None |
| P6 | Re-issue an admin credential. The app no longer depends on it after P5. | None |
| P7 | Normal down-migration (by `wp_migrator` via `SET ROLE wp_audit_owner`) **only before any audit rows exist**. Once rows exist, the table is never dropped, the same rule as `docs/durable_audit_operations.md`. | Audit rows are never deleted |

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

## 10. Open decisions and required owner approvals

| # | Decision | Recommendation |
|---|---|---|
| DB-1 | Approve the role model (§2) and names | Approve as proposed |
| DB-2 | Confirm which production path is live (compose vs Kamal) and where PostgreSQL runs — needed before any Production phase (P0) | Operator verifies read-only |
| DB-3 | Ownership transfer (P4): maintenance window or online per-table with lock timeouts | Short maintenance window (single server) |
| DB-4 | Move migrations out of web boot into a deploy step (P2; changes `bin/docker-entrypoint`) | Approve; prerequisite for P5 |
| DB-5 | Backup credential: keep admin, or add read-only `wp_backup` (`pg_read_all_data`) | `wp_backup` |
| DB-6 | Rehearse P3–P5 on a disposable staging copy restored from a backup | Yes (no staging exists today) |
| DB-7 | Additional hardening of existing append-only business audit tables (revoke `DELETE`, `TRUNCATE` triggers) | Later, separately, after a write-path review |
| DB-8 | Production boot check that refuses to start when connected as a superuser (would stop the app if misconfigured) | After P5 is stable, as a warning first |
| DB-9 | Custody of the `work_pulse` admin credential and `pg_hba` restriction | Operator-held, local access only |
| DB-10 | RLS: defer (§5) | Defer |

**Approval needed for every phase P1–P7.** P1 is repository-only. P2–P7 touch Production configuration, credentials
or schema. None is authorized by this document.

### 10.1 Security test strategy

| Check | Kind | How |
|---|---|---|
| Runtime role is not superuser, has no `CREATEROLE` / `CREATEDB` / `BYPASSRLS` | PostgreSQL integration (CI, connected as `wp_app`) + P0/P5 operator query | `SELECT rolsuper, … FROM pg_roles WHERE rolname = current_user` |
| Runtime cannot `UPDATE` / `DELETE` / `TRUNCATE` `platform_audit_events` | PostgreSQL integration | Expect `ActiveRecord::StatementInvalid` wrapping `PG::InsufficientPrivilege` for each |
| Runtime cannot disable the guard or alter ownership | PostgreSQL integration | `ALTER TABLE … DISABLE TRIGGER ALL`, `DROP TRIGGER`, `ALTER TABLE … OWNER TO wp_app`, `SET session_replication_role = replica` → each refused |
| Runtime cannot set `occurred_at` or `id` | PostgreSQL integration | `INSERT … (occurred_at)` → `PG::InsufficientPrivilege` |
| Audit insertion works and returns the id | PostgreSQL integration | `INSERT … RETURNING id` as `wp_app` |
| Guard fires even for the owner role's DML | PostgreSQL integration | As `wp_audit_owner` via `SET ROLE`: `UPDATE` / `DELETE` / `TRUNCATE` → trigger exception |
| Audit failure returns no protected data | RSpec (request spec, no special roles) | Stub the writer to raise: response has no business data; writer refuses inside an open transaction |
| Migration role creates tables owned by `wp_owner`, with runtime grants via default privileges | PostgreSQL integration | As `wp_migrator`: create a scratch table in a rolled-back transaction, check `relowner` and `has_table_privilege('wp_runtime', …)` |
| No business table missing runtime DML; no object owned by an unexpected role | PostgreSQL integration (CI, after `db:privileges:apply`) | The §7.1 queries as assertions |
| Business audit behaviour unchanged | Existing RSpec (`spec/models/durable_audit_database_guards_spec.rb`, audit service specs) | Unchanged, plus one integration example writing an `audit_logs` entry as `wp_app` |

RSpec (default suite, superuser connection) covers application behaviour. The privilege checks need real roles and
run in a separate CI spec group, which fails when the roles are missing in CI.
