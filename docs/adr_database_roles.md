# ADR: Least-privilege PostgreSQL roles (DB-1 … DB-10)

**Status:** **Accepted (architecture)** — DB-1 and DB-3 … DB-10 approved by the owner on 2026-12-08. **DB-2 is
OPEN.** **Nothing is implemented:** no PostgreSQL role has been created or changed, no credential, `DATABASE_URL`,
configuration, migration, ownership or backup setting has changed, and no rollout phase has started.
**Date:** 2026-12-08
**Decision owner:** Owner
**Design:** `docs/architecture/database-roles-least-privilege.md` (PR #218 and its follow-up)
**Related:** `docs/adr_platform_admin_identity.md` (D-2 §6.4, §10.1), `docs/durable_audit_operations.md` §5

> **Approval of this architecture does not authorize implementation.** Every rollout phase (design §7: P0, P1, P2, S1, R, P3–P8) and
> every operational step — role creation, credential changes, ownership transfer, deployment changes, backups,
> restores, rehearsals — needs its own explicit approval.

## Context

By the repository's configuration (verified on `main` `63bfbe70`):
- the application, its background jobs (Solid Queue inside Puma) and its boot-time migrations
  (`bin/docker-entrypoint` → `db:prepare`) all connect with one credential;
- that credential is the PostgreSQL bootstrap superuser (`work_pulse` in Production, `postgres` in development, test
  and CI), and it owns every table.

As a result:
- append-only triggers, including the durable audit guards, can be disabled by the application's own role;
- any SQL injection or stolen credential controls the whole cluster;
- RLS could not work;
- D-2's platform audit cannot be meaningfully tamper-resistant.

The live Production role attributes, the live deployment path and the PostgreSQL host are **not verified** (DB-2).

## Decision summary

| ID | Status | Outcome |
|---|---|---|
| DB-1 | **Approved** | Adopt the least-privilege role model |
| DB-2 | **OPEN** | Confirm the actual Production deployment path and PostgreSQL hosting location |
| DB-3 | **Approved** | Transfer object ownership in a planned maintenance window |
| DB-4 | **Approved** | Move migrations out of web boot into a separate deployment step |
| DB-5 | **Approved** | Create a read-only backup role |
| DB-6 | **Approved** | Rehearse the Production procedure on a throwaway database restored from a backup |
| DB-7 | **Approved** | Defer additional hardening of existing business audit tables |
| DB-8 | **Approved** | Warn first when connected as a superuser; refuse only after stabilization |
| DB-9 | **Approved** | Keep `work_pulse` as an operator-held, local-only administrative credential |
| DB-10 | **Approved** | Defer Row-Level Security |

## Decisions

### DB-1 — Adopt the least-privilege role model (Approved)

- **Outcome:** the target roles are:
  - `work_pulse`, administration only (DB-9);
  - `wp_owner` (NOLOGIN), which owns business objects;
  - `wp_audit_owner` (NOLOGIN), which owns platform audit objects;
  - `wp_migrator` (LOGIN, deploy-time migrations; session role `wp_owner`, `SET` membership in `wp_audit_owner`);
  - `wp_runtime` (NOLOGIN), which holds the runtime privileges;
  - `wp_app` / `wp_app_next` (LOGIN, runtime, rotation);
  - `wp_backup` (LOGIN, read-only; DB-5).

  Privileges live in one idempotent provisioning script and one grants task, because schema loads carry no grants
  (design §2, §3, §6.1).
- **Rationale:**
  - the runtime never needs owner or superuser rights (verified in code);
  - separating ownership from use is what makes privileges and triggers meaningful.
- **Security implications:**
  - the runtime role is never a superuser and owns nothing;
  - it cannot alter or disable triggers, `TRUNCATE`, or `SET ROLE` to an owner;
  - on `platform_audit_events` it has only `SELECT` and column-limited `INSERT`.

  Protection holds against application bugs, SQL injection and a stolen runtime credential. It does **not** hold
  against the migration credential, a database superuser or an infrastructure administrator.
- **Implementation consequences:**
  - a provisioning script and grants task in the repository;
  - CI provisioning and privilege specs;
  - the platform audit model must insert only granted columns, because `partial_inserts` is off under
    `load_defaults 8.1`.

  `config/database.yml` needs no change.
- **Dependencies:**
  - DB-4 (the runtime must not run migrations);
  - DB-2 (before any Production phase);
  - DB-6 (rehearsal before Production).

### DB-2 — Production deployment path and PostgreSQL location (OPEN)

- **Status:** **Open. Not inferred and not decided here.**
- **What is unresolved:** `CLAUDE.md` documents Docker Compose (`docker compose exec web …`), while
  `docs/deployment_checklist.md` documents `kamal deploy` (`config/deploy.yml`, which defines no database accessory).
  It is not verified:
  - which path is live;
  - where PostgreSQL runs;
  - which role the live `DATABASE_URL` uses;
  - whether that role is a superuser;
  - whether backups currently run.
- **How it can be closed:** only through an explicitly approved verification process (design §7 P0, read-only
  operator queries). Production access is not authorized by this ADR.
- **Blocks:** every Production phase (P2–P7) and the Production half of DB-6 (obtaining the backup to restore).

### DB-3 — Ownership transfer in a planned maintenance window (Approved)

- **Outcome:** ownership of business objects is moved to `wp_owner` (and of platform audit objects, once they exist,
  to `wp_audit_owner`) in a **planned maintenance window**, with web and jobs stopped. It uses explicit
  per-object `ALTER … OWNER`, because `REASSIGN OWNED` cannot move objects off the bootstrap superuser.
- **Rationale:** `ALTER TABLE … OWNER` takes an `ACCESS EXCLUSIVE` lock on each table. On a single server, a short
  window is simpler and safer than per-table retries against live traffic and Solid Queue polling.
- **Security implications:** none during the window beyond the normal administrative session. Ownership transfer
  alone does not reduce the runtime's privileges; that happens at the credential switch (P5).
- **Implementation consequences:**
  - planned downtime of the web application and background jobs;
  - the ownership query (design §7.1) must return zero unexpected owners before the window ends.
- **Dependencies:** DB-2, DB-6 (rehearsed duration), DB-4.

### DB-4 — Migrations out of web boot (Approved)

- **Outcome:** `bin/docker-entrypoint` will stop running `db:prepare` and the solid-schema loader at web start.
  Migrations run in a **separate deployment step** with the `wp_migrator` credential, whose URL exists only in that
  step's environment.
- **Rationale:** the runtime role must not hold DDL rights, and today migrations run inside the web process.
- **Security implications:** the migration credential never reaches a runtime container. Schema changes become a
  deliberate deploy action.
- **Implementation consequences:**
  - the entrypoint script changes (a runtime-script change needing its own approval);
  - the deploy procedure gains a migration step that must run before the app restart;
  - the deployment checklist and `CLAUDE.md` commands are updated when it is implemented, not before.
- **Dependencies:**
  - DB-2 (the step is defined differently for Kamal and for Compose);
  - prerequisite for the credential switch (P5).

### DB-5 — Read-only backup role (Approved)

- **Outcome:** a `wp_backup` login role, a member of PostgreSQL's predefined `pg_read_all_data`, used for `pg_dump`.
- **Rationale:** backups need to read everything, but nothing else. Today the documented backup command uses
  `$DATABASE_URL`, which will become the runtime credential.
- **Security implications:**
  - a leaked backup credential cannot write;
  - it can still read all data, including platform audit rows, so backups and their storage stay sensitive and should
    be encrypted at rest.
- **Implementation consequences:**
  - backup commands move to `wp_backup`;
  - `pg_dump` does not include roles, so roles are recreated before any restore;
  - **restores run with the administrative credential, never with the runtime or backup credential.**
- **Dependencies:** DB-2 (where backups run), DB-9 (restore credential).

### DB-6 — Rehearsal on a throwaway restored database (Approved)

- **Outcome:** the Production procedure (role provisioning, grants, ownership transfer, credential switch,
  verification queries, application smoke test, restore) is rehearsed first on a disposable database restored from a
  backup.
- **Rationale:**
  - no staging environment exists;
  - the ownership transfer and the switch can only be timed and validated against a realistic copy;
  - the rehearsal also proves the backup is restorable.
- **Security implications:**
  - the restored copy contains Production data, so it is handled with Production controls and destroyed afterwards;
  - it is never exposed publicly.
- **Implementation consequences:**
  - a disposable PostgreSQL 16 instance;
  - a recorded runbook with timings;
  - restore verification (row counts, `pg_restore --list`, application boot as `wp_app`).
- **Dependencies:**
  - DB-2 (where the backup comes from);
  - an explicit approval to obtain and restore a Production backup (Production access is not authorized now).

### DB-7 — Defer additional hardening of existing business audit tables (Approved)

- **Outcome:** `audit_logs`, `payroll_audit_logs`, `user_audit_logs`, `pending_audit_events`,
  `pending_audit_event_attempts` and `durable_audit_receipts` get **no additional hardening** in the role migration.
  - **Existing grants (today):** the runtime connects as their owner and as a superuser, so it has every right on
    them.
  - **Approved new runtime grants (after P5):** exactly what every business table gets — `SELECT, INSERT, UPDATE,
    DELETE`; no `TRUNCATE`, no DDL, not owner.
  - **Unchanged:** their triggers, constraints and write paths.
  - **Not done now:** revoking `DELETE` or `UPDATE`; adding `TRUNCATE` triggers.
- **Rationale:** each of those tables has legitimate write paths (for example `pending_audit_events` resolution
  updates). Tightening needs a separate review of every write path.
- **Security implications:**
  - their existing triggers become effective against the runtime role once it is no longer owner or superuser;
  - the runtime has no `TRUNCATE` on any table;
  - deeper hardening remains a known gap.
- **Implementation consequences:** none in the role migration. The business audit log is not redesigned.
- **Dependencies:** a later write-path review and its own decision.

### DB-8 — Superuser detection: warn first, refuse after stabilization (Approved)

- **Outcome:**
  - **Stage 1 (warning):** when the application connects as a superuser, it logs a clear security warning. It does
    not stop, so existing environments (development, test, CI, today's Production) do not break.
  - **Stage 2 (enforcement):** the application refuses to start when connected as a superuser in Production.
    Activated only after the role migration is verified and stable, and only with an explicit release approval.
- **Rationale:** a hard refusal before the switch would take Production down; a warning makes misconfiguration visible
  immediately.
- **Security implications:** Stage 1 detects but does not prevent; Stage 2 prevents an accidental return to superuser
  credentials.
- **Implementation consequences:** runtime code (an initializer or boot check). **Not added now**; Stage 1 and Stage 2
  are each separate implementation approvals. Development, test and CI keep a superuser and are excluded from Stage 2.
  - **Stage 1 ships as its own application release (design phase S1), not in the repository-only P1.** Once deployed
    it also runs in Production, where it logs a warning on every boot until the credential switch (P5).
  - **Stage 2 is design phase P8.**
- **Dependencies:** Stage 1 after DB-2 is closed; Stage 2 after P5–P6 and a stabilization period.

### DB-9 — `work_pulse` operator-held, local-only (Approved)

- **Outcome:**
  - the existing bootstrap superuser `work_pulse` is held by the operator only;
  - it is removed from every application environment variable and secret, and restricted to local / socket access
    (`pg_hba.conf`);
  - its password is rotated after the switch.
- **Rationale:** it cannot be dropped (bootstrap superuser) and is still needed for administration and restores.
- **Security implications:**
  - the most powerful credential leaves the application's blast radius;
  - anyone with it, or with host access, still has full control. No protection is claimed against them.
- **Implementation consequences:**
  - after rotation, anything still using it fails: the backup cron, the restore docs, `kamal dbc`, operator scripts;
  - inventory them first (P0).
- **Dependencies:** DB-2 (host access model), P5.

### DB-10 — Defer Row-Level Security (Approved)

- **Outcome:** no RLS now. Revisit after the role split is live and the prerequisites hold.
- **Rationale:**
  - RLS without its prerequisites adds risk (leaked tenant context, silently empty results) without real protection;
  - application-level scoping and the tenant registry remain the enforced mechanism.
- **Prerequisites (documented, not implemented):**
  - the runtime role is neither superuser nor table owner;
  - indirectly tenant-owned tables have an enforceable tenant relationship;
  - `users.business_id` is NOT NULL;
  - cross-business jobs set explicit tenant context;
  - tenant context is transaction-scoped;
  - tests prove isolation when pooled connections are reused.
- **Security implications:** cross-tenant protection stays application-level.
- **Dependencies:** DB-1 implemented; tenant-column work.

## Consequences

- Existing business audit behaviour is unchanged (DB-7); D-1 and D-2 (D2-Q1 … Q10) are unchanged.
- The platform audit remains a platform-domain table owned by `wp_audit_owner`:
  - append-only;
  - no application update or delete path;
  - fail-closed, with the audit row committed before protected support data is returned.
- Each rollout phase (P0, P1, P2, S1, R, P3–P8) needs its own approval. **Every Production phase, and the backup for
  R, waits for DB-2** (closed by P0).
