# ADR: Least-privilege PostgreSQL roles (DB-1)

**Status:** **Proposed** — not accepted, not implemented
**Date:** 2026-12-08
**Decision owner:** Owner
**Design:** `docs/architecture/database-roles-least-privilege.md`
**Related:** `docs/adr_platform_admin_identity.md` (D-2 §6.4, §10.1), `docs/durable_audit_operations.md` §5

## Context

By the repository's configuration:
- the application, its background jobs and its boot-time migrations all connect with one credential;
- that credential is the PostgreSQL bootstrap superuser (`work_pulse` in Production, `postgres` in development, test
  and CI), and it owns every table.

As a result:
- append-only triggers, including the durable audit guards, can be disabled by the application's own role;
- any SQL injection or stolen credential controls the whole cluster;
- RLS could not work;
- D-2's platform audit cannot be meaningfully tamper-resistant.

The live Production role attributes are not verified; an operator check is phase P0 of the design.

## Proposed decision

1. **Separate the roles:**
   - an administrator: the existing bootstrap superuser, break-glass only;
   - a NOLOGIN schema owner (`wp_owner`);
   - a NOLOGIN platform-audit owner (`wp_audit_owner`);
   - a deploy-only migration login (`wp_migrator`), whose session role is `wp_owner`;
   - a NOLOGIN runtime privilege role (`wp_runtime`), used through rotating runtime logins (`wp_app`, `wp_app_next`).
2. **The runtime role is never a superuser and owns nothing.** It has DML on business tables, and `SELECT` plus
   column-limited `INSERT` on `platform_audit_events`. It never has `UPDATE`, `DELETE`, `TRUNCATE` or `TRIGGER` on
   the platform audit.
3. **Migrations run in a separate deploy step** with the migration credential. The web process runs no schema task.
4. **Privileges are kept in one idempotent provisioning script and one grants task.** Schema loads do not carry
   grants, so these are the only sources.
5. **RLS is deferred** until the role split is live and tenant columns are complete.

## Consequences

- Existing business audit behaviour is unchanged, and its triggers become effective against the runtime role.
- Protection is real against application bugs, SQL injection and a stolen runtime credential. It is **not** real
  against the migration credential or a database superuser or host administrator.
- One maintenance window is recommended for the ownership transfer. Backup and restore procedures move to a
  dedicated credential.
- Open decisions DB-1 … DB-10 are listed in the design document. Each rollout phase (P1–P7) needs its own approval.
