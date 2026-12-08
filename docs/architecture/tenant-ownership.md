# Tenant ownership registry

**Status:** enforced since 2026-12-08 by `spec/architecture/tenant_ownership_registry_spec.rb`.
**Registry:** [`tenant-ownership.yml`](tenant-ownership.yml). **Checker:** `script/architecture/tenant_ownership.rb`.

WorkPulse is a single PostgreSQL database shared by all businesses. A row's tenant is a `Business`, found either
on the row (`business_id`) or through a parent row. This registry records, for **every** table of `db/schema.rb`, how
its rows reach their tenant. The gate fails when a new table is not classified, or when a classification no longer
matches the schema.

## What this is — and what it is not

| It does | It does not |
|---|---|
| Classify every table; fail CI on a new unclassified table or a stale entry | Prove that any query is scoped to the actor's business |
| Check that direct tables have a NOT NULL `business_id` with a FK to `businesses` | Prove that a child's other references (payment method, product, user…) belong to the same business |
| Check that indirect tables name an existing NOT NULL parent column with a FK, and that the chain reaches a direct table without cycles | Provide database-level isolation: there is no RLS, and the app's database role is a superuser |
| Check that global / infrastructure tables carry no tenant column and reference no tenant data | Replace the per-path guards and the cross-business request specs |

Tenant isolation is still enforced in the application: Pundit policy scopes, services loading records through
`Model.where(business_id: actor.business_id)`, model same-business validations (BUG-025, BUG-031..034, BUG-042,
OA-S2), and the `spec/requests/security/*_business_scope_spec.rb` suites. **Database-level same-business enforcement
exists only in a few places:** the composite foreign keys `fk_pending_audit_event_attempts_same_business`,
`fk_permission_role_branch_scopes_branch_same_business` and `fk_permission_role_branch_scopes_role_same_business`, and
the triggers `permission_role_warehouse_scopes_same_business` and `warehouses_association_same_business`.

## Categories

| Category | Meaning | Required in the registry | Checked |
|---|---|---|---|
| `tenant_root` | The tenant itself (`businesses`) | — | exactly `businesses` |
| `direct` | Own `business_id` | table name | column present, NOT NULL, FK `business_id → businesses` |
| `direct_nullable` | Own `business_id`, nullable in the database | `reason` | column present and still nullable (otherwise move to `direct`), FK |
| `indirect` | No `business_id`; owned through a parent | `via:` + `parent:` — or `polymorphic:` + `reason` | no `business_id`; via column exists and is NOT NULL (or `nullable_reason`); FK via → parent; parent tenant-owned; chain acyclic. Polymorphic: `<name>_type` / `<name>_id` exist and are NOT NULL |
| `global` | Platform-owned, shared by every business | `reason` | no `business_id`; no FK to a tenant-owned table |
| `infrastructure` | Framework / system storage, not business data | `reason` | as `global` |

A table without `business_id` is **not** assumed to be global: it must be classified explicitly.

## Current classification (`main` `1a16acc2`, 152 tables)

| Category | Tables |
|---|---|
| tenant_root | 1 (`businesses`) |
| direct | 83 |
| direct_nullable | 1 (`users`) |
| indirect | 52 (50 through a FK parent, 2 polymorphic) |
| global | 0 |
| infrastructure | 15 (Solid Queue / Cache / Cable, Active Storage blobs and variants) |

Observations recorded by the classification (facts, not decisions):

1. **`users.business_id` is nullable in the database.** The model requires a business and owner decision D-1
   (2026-12-08) says every account belongs to exactly one business; a NOT NULL constraint is a separate, reviewed
   migration. Nine indirect tables (attendance records, requests, salary profiles, shift assignments, …) reach their
   tenant through `users`.
2. **Two tables are owned through a polymorphic parent** (`financial_settlements.settleable`,
   `active_storage_attachments.record`). No foreign key can express that parent, so the database does not check it.
3. **No platform-owned (`global`) table exists.** Platform administration and Support Access were decided on
   2026-12-08 (D-2, `docs/adr_platform_admin_identity.md`, PRs #213 / #215 / #216 — not implemented). When built,
   `platform_admins` will be `global`, `support_requests` / `support_grants` / `support_sessions` `direct`, and
   `platform_audit_events` `direct_nullable`. Plans and module availability have not been designed; owner decisions
   D-3 to D-7 are open.
4. **Active Storage blobs carry no tenant.** Ownership lives on the attachment's record; files must be served only
   through an authorized record.
5. Every `direct` table already has a FK to `businesses` (84 FKs including `users`).

## Adding or changing a table

1. Add the table to `tenant-ownership.yml` in the same change as its migration.
2. Prefer `direct` (a NOT NULL `business_id` with a FK) for any table that is queried on its own, imported, exported
   or reported on. Use `indirect` for lines and child rows that are only reached through their parent.
3. For `indirect`, pick a NOT NULL parent column that has a FK. A nullable link needs `nullable_reason`.
4. `global` and `infrastructure` need a one-line reason. A table that references tenant data is not infrastructure.
5. Run `bundle exec rspec spec/architecture/tenant_ownership_registry_spec.rb` (no database needed).

Changing a category for an existing table (e.g. denormalizing `business_id` onto an indirect table) is a schema
change and follows the usual migration approval.
