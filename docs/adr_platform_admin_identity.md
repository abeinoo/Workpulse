# ADR: Platform Administration Identity and Support Access (D-2)

**Status:** Accepted. D-2 and all ten design decisions D2-Q1 … D2-Q10 approved by the owner on 2026-12-08 (§9).
**Design only — not implemented.** Revised 2026-12-08 after review and approval (§12).
**Date:** 2026-12-08
**Decided by:** Owner
**Scope:** Platform administration identity, authentication, authorization and consented Support Access
**Related:** D-1 (one business per account, global identifiers — `docs/security/identity_account_review_2026-12-08.md`),
`docs/architecture/tenant-ownership.md`, `docs/durable_audit_operations.md`, `CLAUDE.md` (Audit, Architecture rules)

---

## 1. Decision

Platform administrators have a **completely separate identity and authentication system** from business `User`s.

The owner approved these requirements, and they are binding:

1. A dedicated `PlatformAdmin` model, separate from `User`.
2. Separate authentication and authorization.
3. A dedicated platform administration namespace.
4. Platform Admins have **no automatic access to business data**.
5. Support Access is allowed **only after explicit consent from the relevant Business**.
6. Support Access is **time-limited, scoped, revocable, and expires automatically**.
7. **Every** support session and **every** action performed during it is fully audited.
8. Revoking consent or reaching the expiry time **terminates access immediately**.

This ADR documents the decision and the design (lifecycle, security boundaries, audit events, consent, expiry,
revocation). **Nothing is implemented by this ADR.** Implementation needs its own approved phases (§10).

### 1.1 Approved design decisions (owner, 2026-12-08)

These are final. They are not reopened by implementation work.

| # | Decision | Where it applies |
|---|---|---|
| D2-Q1 | Support Access is **read-only** in the first release | §5.4, §5.5 |
| D2-Q2 | Maximum grant lifetime **72 hours**; default requested duration **24 hours** | §5.2 |
| D2-Q3 | Consent is given by business users holding `grant_support_access`; **owners hold it by default** | §4, §5.2 |
| D2-Q4 | A **separate append-only Platform Audit table** (`platform_audit_events`) | §6.3, §6.4 |
| D2-Q5 | **TOTP** is the mandatory second factor in the first release; WebAuthn is a later phase | §3 |
| D2-Q6 | The platform is reachable only from an **IP allow-list** | §3 |
| D2-Q7 | **No emergency access** without explicit business consent | §5.2 |
| D2-Q8 | **Suspending a business revokes all its Support Grants** | §5.3 |
| D2-Q9 | The platform is served from a **separate host**, with its own cookie and origin | §3 |
| D2-Q10 | Platform code forms a **seventh modular-monolith domain, `platform`** | §4.1 |

### 1.2 What this document is — and is not

| Category | State on 2026-12-08 |
|---|---|
| Approved architecture | Everything in this ADR, including §1.1 |
| Planned implementation | Phases in §10; each needs its own approval, including every migration |
| Implemented code | **None.** No `PlatformAdmin`, no `platform/` namespace, no support tables, no `grant_support_access` permission, no platform audit table, no `platform` domain in the dependency gate |
| Verified security behaviour | None for the platform (nothing exists to verify). The code facts in §2 and the corrections in §12 were checked against `main` |
| Outstanding infrastructure prerequisites | §10.1 — platform host and TLS, IP allow-list and trusted proxies, non-superuser database role |

---

## 2. Context

Observed on `main` (2026-12-08):

- **No platform-administrator role or identity exists.** `app/controllers/admin/` is the **business** admin area,
  reached by a business owner or permission holders. It is not a platform area.
- **Business owners implicitly hold every permission within their business** (`User#can?` → `owner?`). Ownership is
  a business concept and grants nothing at platform level.
- **`User` is a Devise model** (`database_authenticatable, registerable, recoverable, rememberable`) and belongs to
  exactly one `Business` (D-1).
- **`audit_logs.actor_id` is `NOT NULL` with a foreign key to `users`**, and `audit_logs.business_id` is `NOT NULL`.
  The existing Audit Log therefore **cannot record a platform administrator as an actor** without a schema change.
  This shapes §6.
- **Business context is derived only from `current_user.business`.** No request parameter selects a business.
- **There is no `Current` attributes object, no impersonation feature, and no "login as" path.**

Why a separate identity:

- **A flag on `User` was considered and rejected.** A platform administrator would then be a row inside some
  business. It would inherit D-1's one-business rule and the global identifier uniqueness, and it could become a
  business owner. The owner bypass in `ApplicationPolicy` would also be one bug away from granting platform power.
- **A separate model and authentication scope** make it impossible for a business session to carry platform rights,
  and impossible for a platform session to reach business data without a Support Grant.

---

## 3. Identity and authentication

| Aspect | Design |
|---|---|
| Model | `PlatformAdmin`, own table `platform_admins` (global, not tenant-owned; classified `global` in `tenant-ownership.yml` with a reason). No `business_id`, no foreign key to tenant tables. |
| Authentication | Separate Devise scope (`devise_for :platform_admins`, own controllers and routes) **or** a dedicated authenticator, with its own Warden scope. **A second Devise scope on the same host does not give a separate cookie:** all Warden scopes live in the one Rails session cookie, share its CSRF token, and Devise's default `sign_out_all_scopes = true` (not overridden in `config/initializers/devise.rb`) makes a business sign-out end the platform session and vice versa. It also puts the platform session in the same browser origin as every business page, so a script injected into any business page could send requests with the admin's cookie. A **separate cookie and origin** therefore needs the platform served from its **own host** with its own session cookie name and domain — **approved (D2-Q9)**, see *Host, origin and cookie* below. |
| Host, origin and cookie (D2-Q9) | The platform is served only on its own host; platform routes are constrained to that host and business routes refuse it, so neither host serves the other's pages. The platform session cookie is host-only (no `Domain` attribute, ideally the `__Host-` prefix), `Secure`, `HttpOnly`, `SameSite=Strict`, with a name different from the business session cookie. A sibling subdomain of the business host is the same *site* even though it is a different *origin* (cookie-tossing and `SameSite` limits apply), so a separate registrable domain is preferred; the exact host is an infrastructure choice (§10.1). How one Rails process issues two differently named session cookies is settled in Phase 1. |
| Credentials | Email + password, plus a **mandatory TOTP second factor (D2-Q5)** before any platform action. WebAuthn is reserved for a later phase and does not replace TOTP until it is designed and approved. No self-registration and no password-reset email flow: admins are created and reset by another platform admin (or a console task), and every such action is audited. |
| TOTP enrolment and recovery | Enrolment is forced at first sign-in, before any other platform action; the TOTP secret is stored encrypted. There is no self-service recovery: a lost device is handled by **another** platform admin holding `manage_platform_admins`, who resets the second factor (never their own), which forces re-enrolment; the reset is audited. Recovery codes, if introduced, are single-use and stored as digests. |
| Session | Short idle timeout and absolute lifetime (implementation parameters, proposed 30 min idle / 8 h absolute — §9.1). Re-authentication (step-up, password + TOTP) before opening a Support Session. |
| Account lifecycle | `active` / `deactivated`; deactivation ends all platform sessions and all of that admin's Support Sessions immediately — enforced by an `active` check on **every** platform request (as `ApplicationController#ensure_active_user` does for `User`), not only at sign-in. No deletion (audit references must remain resolvable). |
| Brute force | Sign-in and second-factor attempts are rate-limited and lock the account after repeated failures (thresholds: §9.1); every failure is audited (§6.2). |
| Bootstrap | The very first `PlatformAdmin` is created by a console task run by an operator with server access. The task records itself in the platform audit with actor `system` and the operator-supplied reason; the new admin must enrol TOTP at first sign-in. The task refuses to run when an active platform admin already exists. |
| Network (D2-Q6) | **Every** platform request must come from an address on the IP allow-list; others are refused before authentication and the refusal is audited (`platform.request_refused_ip`). Behind a reverse proxy the client address is taken only from trusted proxies (`config.action_dispatch.trusted_proxies`), never from a client-supplied header. The list's contents and whether the proxy also enforces it are infrastructure settings (§10.1). |
| Separation guarantees | A browser may hold a `User` session and a `PlatformAdmin` session at once. Each controller uses exactly one. No code path converts one identity into the other. |

Login identifiers of `PlatformAdmin` are **not** in the `users` uniqueness space. A person who is also an employee of a
business has two unrelated accounts (consistent with D-1).

---

## 4. Authorization and namespace

- **Namespace:** `platform/`, with route prefix `platform_`, controllers `Platform::*` and a base controller
  `Platform::BaseController` that authenticates **only** `PlatformAdmin`. A `User` session is ignored there, and any
  request without a `PlatformAdmin` is refused.
- **Business namespaces refuse platform identities.** Root, `admin/`, `finance/`, `inventory/`, `performance/` and
  `api/v1/` authenticate only `User`. A `PlatformAdmin` reaches business data **only** through the Support Access
  surface (§5), never by holding a `User` session. **There is no API support access** in the first release.
- **Platform permissions** form their own catalogue, separate from `PermissionRole::PERMISSION_GROUPS`. Proposed
  initial set:
  - `view_businesses`: platform metadata only — name, status, created at, and the counts listed in the platform UI
    specification (none defined yet). No business records, and no count that discloses business data (e.g. payroll
    totals).
  - `manage_business_lifecycle`: provisioning, suspension (when decided).
  - `manage_entitlements`: when module entitlements are decided.
  - `request_support_access`
  - `manage_platform_admins`
  - `view_platform_audit`
- **Business permission `grant_support_access` (D2-Q3).** It lives in `PermissionRole` like every business
  permission. Owners hold it by default (they hold every business permission implicitly). It is not part of any other
  role archetype's defaults in `DEFAULT_PERMISSIONS_BY_ROLE_TYPE`, so another user holds it only when the business
  assigns it to a role. It is business-wide (not branch-scopable) and has no dependencies.
- **Policies:** a `Platform::ApplicationPolicy` hierarchy, separate from `ApplicationPolicy`. It has **no owner
  bypass**: `PlatformAdmin` has no `owner?`, and `User#owner?` is never consulted.
- **Platform metadata ≠ business data.** Platform screens may show business-level operational metadata (name, status,
  counts). They never show employee, payroll, attendance, financial, inventory or audit records. Those are reachable
  only inside an active Support Session.

### 4.1 The `platform` domain (D2-Q10)

Platform code is a **seventh domain**, `platform`, alongside the six of `docs/architecture/module-boundaries.md`. It
is not part of any business's organization.

**Owns:**
- `PlatformAdmin` identity, authentication (including TOTP) and the platform session;
- platform authorization (`Platform::ApplicationPolicy`, the platform permission catalogue in §4);
- Support Requests, Grants and Sessions, including the business-side consent and revocation screens (they run on the
  business host, authenticate a business `User`, and check `grant_support_access`);
- the read-only support surface under `platform/support/`;
- the platform audit (`platform_audit_events`) and its writer;
- platform administration of businesses (lifecycle, and later entitlements, each with its own decision).

**May depend on:**
- **Shared Kernel and Infrastructure**, as every domain does;
- **Organization & Access**, read-only, for `Business` (identity, name, status, timezone) and for the consenting
  `User`, their `PermissionRole` and `grant_support_access`;
- **Workforce, Attendance & Payroll, Inventory & Purchasing and Finance & Sales — read-only, and only from the support
  surface** (`platform/support/`), for the areas a grant allows (§5.4). This is the same read-only pattern Reporting
  uses, confined to one subtree.

**Must not:**
- call any `app/services` object, job or write path of another domain (read-only, D2-Q1);
- write any table owned by another domain — the one exception is revoking grants on suspension (D2-Q8), which is a
  write to platform-owned tables;
- use `AuditLoggable` / `audit_logs` for platform events (§6);
- be referenced by any of the six business domains. No business domain depends on `platform`.

**Classification (when implemented, not now):**
- **Dependency gate.** The inventory (`script/architecture/dependency_inventory.rb`) knows six domains and one
  upstream list per domain; it has no notion of a domain allowed broader reads from one subtree. Phase 1 adds the
  `platform` domain with `OA` upstream and maps platform files and tables. Phase 3 adds a rule for the
  `platform/support/` read-only subtree, with planted probes as for every gate rule. **The checker is not changed by
  this ADR.**
- **Tenant ownership registry** (`docs/architecture/tenant-ownership.yml`): `platform_admins` (and second-factor
  data) `global`; `support_requests`, `support_grants`, `support_sessions` `direct`; `platform_audit_events`
  `direct_nullable` with the reason "platform-only events (sign-in, admin management) have no business".

---

## 5. Support Access

### 5.1 Concepts

| Term | Meaning |
|---|---|
| **Support Request** | A platform admin asks a specific business for access: reason (required, free text plus optional ticket reference), requested scope, requested duration. |
| **Support Grant** | The business's explicit consent: who consented, when, the approved scope, `starts_at` and `expires_at`. |
| **Support Session** | A period during which a named platform admin actively uses a grant. It is bound to one admin, one business and one grant, and it ends no later than the grant's `expires_at`. |

### 5.2 Consent process

1. A platform admin with `request_support_access` creates a **Support Request** for one business. It states the reason,
   the requested data areas (§5.4) and the duration: **24 hours by default, at most 72 hours (D2-Q2)**. The maximum
   is enforced on the request and again on the grant.
2. The business is notified in-app (the existing per-user `notifications`, sent to holders of the consenting
   permission). Who may consent is set by a new business permission, `grant_support_access`. It is **not**
   branch-scopable (it acts on the whole business), so it is not added to `SCOPABLE_PERMISSIONS`.
   Owners hold it by default (D2-Q3), and it is added through the normal "Adding a new permission" steps in
   `CLAUDE.md`.
3. A consenting `User` sees the requester's identity, the reason, the scope and the duration. They may **approve as
   requested**, **narrow** the scope or duration (never widen it), or **reject**. Approval needs a fresh password
   confirmation.
4. Approval creates a **Support Grant** with `expires_at` = approval time + approved duration (never more than
   72 hours). Nothing is granted by default, by silence or by timeout: an unanswered request lapses (lapse period: an
   implementation parameter, §9.1) and grants nothing.
5. **No self-consent.** D-1 allows one person to hold both a `PlatformAdmin` and a business `User`. A request cannot
   be approved by a `User` whose email or phone matches the requesting admin's; the check and its result are recorded
   in the approval event.
6. The platform side cannot create, extend, widen or approve a grant. **Only the business creates or extends
   consent:** an extension is a new request that needs a new consent, again limited to 72 hours.
7. **No emergency access (D2-Q7).** There is no break-glass path, no override and no access without an approved,
   active grant — not for incidents, not for legal requests. The platform offers no path to business data without
   consent.

### 5.3 Lifecycle

```
Support Request:  requested ──► approved (creates Grant) | rejected | withdrawn (by requester) | lapsed (unanswered)

Support Grant:    active ──► expired   (expires_at reached)
                         └─► revoked   (business revokes; or platform admin deactivated; or business suspended — D2-Q8)

Support Session:  open ──► closed      (admin ends it)
                       └─► terminated  (grant expired/revoked, admin deactivated, idle/absolute timeout)
```

**Suspension (D2-Q8).** Suspending a business revokes **all** its active grants and terminates their sessions in the
same transaction as the suspension, audited as `support_grant.revoked` with reason `business_suspended`. As a direct
consequence, no grant can be approved for a business while it is suspended. Suspension itself is not implemented today (`businesses.active` is never read) and
its other effects are a separate decision; this rule applies whenever suspension is built.

All terminal states are final. A grant or session never returns to `active` or `open`. Rows are **append-only in
effect**: state changes are recorded as events (§6), and grants and requests are never deleted.

### 5.4 Scope

A grant's scope is an explicit allow-list chosen at consent time, in two dimensions:

- **Areas:** proposed values `workforce_read`, `attendance_payroll_read`, `finance_read`, `inventory_read`,
  `settings_read`, mapped to the domains / workspaces. No area is preselected; the business ticks each one.
- **Mode:** **read-only only (D2-Q1).** There is no write mode in the first release; adding one needs a new decision
  and resolves the audit-actor question in §6.3.
- **Sensitive data is excluded by default.** Fields such as salaries and payroll amounts, identity-card numbers, bank
  details and personal contact details are masked unless the grant explicitly includes the area they belong to; the
  exact field list per area is fixed in the Phase 3 specification (§9.1). Secrets are never shown (§5.5).

A request outside the grant's scope is refused (403) and audited as a refusal.

**Not grantable under any scope:**
- changing login identifiers, passwords, ownership, permission roles or support-access settings;
- granting support access;
- any CSV / XLSX / PDF export;
- unrestricted file links (§5.5);
- any write, including deleting anything.

Financial-history rules (`CLAUDE.md`) apply unchanged.

### 5.5 Enforcement and immediate termination

- **Every request in a Support Session re-checks**, from the database and with no caching:
  - the grant is `active`, `now < expires_at`, and it is not revoked;
  - the session is `open`;
  - the admin is `active`;
  - the requested area and mode are inside the scope.

  The first three are validity checks: if any fails, the session ends (`terminated`) and a terminal "access ended"
  page is returned. This makes revocation and expiry effective **on the very next request** (requirement 8), without
  relying on a background job. The time comparison uses the database clock (`expires_at > now()` in the query), not
  the application server's clock. A failed **scope** check refuses that request only (403, audited as
  `support_session.refused`, §5.4); the session stays open.
- **In-flight requests.** A request that passed the checks before a revocation committed may finish. That is the
  meaning of "next request": no new request, page, download or stream starts after revocation or expiry.
- **Background expiry job** (Solid Queue recurring): it marks grants past `expires_at` as `expired` and closes their
  sessions, so state and audit are correct even when no request arrives. It is a safety net only; the per-request
  check above is the enforcement.
- **Revocation** by the business (any holder of `grant_support_access`) is immediate. It writes the revocation and
  terminates open sessions in one transaction.
- **Long-lived channels.** No Action Cable or Turbo Stream subscription is opened for a Support Session. If one is
  added later, it must re-check the grant on each message and disconnect on termination.
- **Business context during a session** comes from the grant (`grant.business_id`) and nothing else. It is never
  taken from a request parameter, and a session cannot switch businesses.
- **Data access path.** Business controllers, Pundit policies (`ApplicationPolicy` takes a `User` and calls
  `user.can?`), `EmployeeScope` / `BranchScope` and the business views all assume a `User` with a business and a
  `PermissionRole`. They are **not** reused for support: reusing them would need a `User`-like stand-in for the
  admin, which is impersonation by another name (requirement 1). Support screens are **dedicated read-only
  controllers and views** under `platform/support/`, whose queries all start from `grant.business` (for example
  `grant.business.branches`), with their own policy that checks only the grant's area and mode. They call **no**
  `app/services` object and enqueue **no** job. There are no writes (D2-Q1).
- **Audit before data.** For every support request the audit row (§6.1) is committed **before** any protected data is
  rendered or streamed. If that write fails, the response contains no business data.
- **Methods.** Only `GET` / `HEAD` are routed under `platform/support/`, and the support base controller refuses any
  other method, so read-only does not depend on each action being written correctly.
- **Downloads and attachments.** Active Storage's default routes (`rails_blob_path`, used today in e.g.
  `finance/bank_disputes/show` and `finance/sales_imports`) are bearer URLs: anyone holding the link can fetch the file
  with no session, and the signed blob id does not expire. A URL rendered during a Support Session would keep working
  after revocation or expiry. Support views therefore **never render Active Storage URLs or variants**. If an area
  needs files, they are streamed by a platform controller that re-checks the grant and audits the download on that
  request (§6.2 `support_session.download`).
- **Exports.** CSV / XLSX / PDF exports (18 business controllers today) are not available in the support surface in
  the first release. Adding one needs a new decision.
- **Secrets are never displayed** in any scope: password digests, biometric device tokens (stored in plain text today
  — identity review F5), API or integration credentials.
- **Visible banner.** Every support page shows the business, scope, remaining time and an "end session" control.

---

## 6. Audit

### 6.1 Requirements

- **Every lifecycle transition** in §5.3 and **every request made during a Support Session** is recorded, refusals
  and failures as well as successes.
- **The existing business audit is unchanged.** `audit_logs`, `AuditLoggable`, durable audit and the DR timeline keep
  their behaviour; the platform writes only to its own table (D2-Q4).
- **Audit entries are append-only** and never deleted.
- **The business sees all support activity on its own data**: who, when, what, and under which grant.
- **Platform audit is never readable by business users**, except the support entries about their own business.
- **Fail-closed.** If the audit entry for a support action cannot be written, the action is refused. The existing
  helpers cannot provide this for a platform admin: `log_audit` / `log_audit!` take the business from
  `actor.business` and write `audit_logs` (actor FK to `users`), and `Audit::DurableEntry` is not fail-closed — when
  its write fails it keeps the entry as a pending event and the operation continues. Support auditing therefore has
  its own writer for the platform audit store (§6.3):
  - **reads / downloads:** the audit row is inserted and committed **before** any business data is rendered or
    streamed; if the insert fails, the request returns an error and shows nothing;
  - **lifecycle transitions** (§5.3): the audit row is written in the **same transaction** as the state change, so
    neither exists without the other;
  - **audit-store failure:** reported through the sanitized error reporting used by durable audit
    (`Audit::SafeReporting`), never written into the store it failed to write to, and never the reason an action
    proceeds.

### 6.2 Events

| Event | Recorded with |
|---|---|
| `platform_admin.sign_in` / `sign_in_failed` / `sign_out` / `second_factor_failed` / `locked` | admin, IP, user agent |
| `platform_admin.totp_enrolled` / `totp_reset` | admin; for a reset, the resetting admin |
| `platform.request_refused_ip` | IP, route (no admin: refused before authentication) |
| `platform_admin.bootstrapped` | actor `system`, operator-supplied reason |
| `platform_admin.created` / `deactivated` / `reactivated` / `credentials_reset` / `permissions_changed` | actor admin, target admin, before/after |
| `support_request.created` / `withdrawn` / `lapsed` | admin, business, reason, requested scope and duration |
| `support_request.approved` / `rejected` | consenting user, approved scope, `starts_at`, `expires_at`, narrowing applied |
| `support_grant.revoked` / `expired` | revoking user, or `system` for expiry; reason (`business_revoked`, `admin_deactivated`, `business_suspended`); open sessions terminated |
| `support_session.opened` / `closed` / `terminated` | admin, grant, termination cause, IP |
| `support_session.request` | grant, session, HTTP method, route name, record type and id where resolvable, request id (one entry per request, written before data is rendered — §6.1) |
| `support_session.download` | as above, plus attachment id, filename and byte size |
| `support_session.refused` | grant, session, attempted route/area/mode, reason (`out_of_scope`, `expired`, `revoked`, …) |

### 6.3 Storage — the schema constraint

The existing `audit_logs` table requires `actor_id → users`. A platform admin cannot be written there as-is. The
options considered — **A was approved (D2-Q4)**:

| Option | Consequence |
|---|---|
| **A. Separate append-only `platform_audit_events` table**, plus a business-facing view of the rows where `business_id` = the business | No change to `audit_logs`. Business-side screens read both sources for support activity. Needs the same append-only database triggers as `pending_audit_events`. Field design: §6.4. |
| B. Make the audit actor polymorphic (`actor_type` + `actor_id`) | One table, one timeline. `audit_logs` is not the only table with an actor FK to `users`: `pending_audit_events`, `user_audit_logs` and `payroll_audit_logs` have one too, and `AuditLoggable` / `Audit::DurableEntry` derive the business from `actor.business`. Touches every audit reader and writer on a critical path. |
| C. Record support actions in `audit_logs` under a per-business "Platform Support" `User` with the admin in metadata | Keeps the schema, but creates a synthetic `User` (contradicts requirement 1's separation and D-1's model). **Not recommended.** |

**Approved: A.** Writes through existing services would also have to write their normal `audit_logs` entry, whose
actor must be a `User`; under option A that actor is unresolved. Read-only Support Access (D2-Q1) avoids the problem;
any future write mode must resolve it first.

### 6.4 Platform audit record — fields

The events in §6.2 have **three kinds of actor**: a platform admin (requests, sessions, reads), a business `User`
(approve, reject, revoke) and the system (expiry, lapse). The record therefore names its actor kind explicitly rather
than assuming a platform admin.

| Field | Purpose |
|---|---|
| `id`, `occurred_at` | `occurred_at` set by the database (`now()`), not the application |
| `actor_kind` | `platform_admin` / `business_user` / `system`, with a check constraint that exactly the matching actor column below is set |
| `platform_admin_id` / `user_id` | the actor; foreign keys without cascade, so neither can be deleted while referenced |
| `business_id` | required for every Support Request / Grant / Session event (check constraint); empty only for platform-only events (sign-in, admin management) |
| `support_request_id`, `support_grant_id`, `support_session_id` | which consent and session the event belongs to |
| `action` | the §6.2 event name |
| `target_type`, `target_id` | the record read, downloaded or changed, where resolvable |
| `outcome` | `succeeded` / `refused` / `failed` |
| `reason` | required when `outcome` is `refused` or `failed` (e.g. `out_of_scope`, `expired`, `revoked`, `ip_not_allowed`, `second_factor_failed`) |
| `request_id`, `ip`, `user_agent`, `http_method`, `route` | request correlation with application logs |
| `changes` | before / after values only for administrative or state-changing events (scope narrowed, expiry set, permissions changed, second factor reset); empty for reads and refusals |
| `metadata` | anything else the event table lists |

- **No update or delete through normal application access.** The model exposes no update or destroy path, and an
  append-only trigger rejects `UPDATE` and `DELETE`, as for `pending_audit_events` today (`audit_logs` itself has no
  such trigger).
- **The trigger is not tamper-proof today.** While the application connects as a PostgreSQL superuser (the
  `DB_USERNAME` default is `postgres`), the application's own role can disable or drop the trigger and rewrite rows.
  Meaningful tamper resistance needs a **non-superuser application role** that does not own the table and cannot
  alter it (§10.1). That role model was **approved on 2026-12-08** (DB-1, `docs/adr_database_roles.md`:
  `platform_audit_events` owned by the NOLOGIN `wp_audit_owner`, runtime `SELECT` and column-limited `INSERT` only)
  but is **not implemented**, and DB-2 is still open. Until it is live, the trigger only stops accidental changes and
  ordinary application code. Even then, no protection is claimed against the migration credential, a database
  superuser or an infrastructure administrator. A hash chain over rows is an optional later addition, not required.
- **Retention.** Never deleted by the application. Business offboarding does not remove platform audit rows; any
  retention limit is part of the (undecided) offboarding and retention decision.
- **Two rows rather than one updated row.** Because rows cannot be updated, a request's final response status is not
  written back. The pre-render row (§6.1) records the authorized request; refusals and failures are their own rows.

---

## 7. Security boundaries (summary)

| Boundary | Rule |
|---|---|
| User ↔ PlatformAdmin | Separate tables, sessions, cookies, controllers and policies. No conversion and no impersonation. |
| Owner ↔ platform | `owner?` grants nothing at platform level. Platform permissions never appear in `PermissionRole`. |
| Platform ↔ business data | No access without an active Support Grant. Platform screens show metadata only. |
| Grant ↔ business | One grant = one business. Business context comes from the grant, never from a parameter. |
| Grant ↔ scope | Explicit area allow-list, read-only only. Identity, ownership and permission changes, support settings, exports, file links and any write are never grantable. Sensitive fields masked unless their area is granted. |
| Time | Every grant has `expires_at`, at most 72 hours after approval (default request 24 hours). It is checked on every request against the database clock; the job is a safety net. |
| Suspension | Suspending a business revokes all its grants in the same transaction. |
| Consent | Only the business creates or extends consent; no emergency access. |
| Network | Platform requests only from the IP allow-list, client address from trusted proxies only. |
| Domain | `platform` is a seventh domain; no business domain depends on it; its support surface reads other domains read-only. |
| Revocation | Immediate and effective on the next request. Open sessions are terminated in the same transaction. |
| Audit | Every transition and every request, fail-closed, append-only, visible to the business for its own data. |
| Tenant registry | `platform_admins` is `global`. Support requests, grants and sessions are `direct`; `platform_audit_events` is `direct_nullable` (platform-only events have no business), with that reason. |
| Origin | The platform runs on its own host with its own session cookie (D2-Q9), so no business page shares an origin or session with a platform session. |
| Files | No Active Storage URL is ever rendered in a support view; files, if any, are streamed per request after the grant check. |

---

## 8. Consequences

- **Platform admin, provisioning UI, module entitlements and suspension can now be built on a defined identity.**
  Each still needs its own decision.
- **Q-F2 option C** ("contact support") becomes possible once Support Requests exist.
- **New tables:**
  - `platform_admins` and its second-factor data;
  - `support_requests`, `support_grants`, `support_sessions`;
  - `platform_audit_events` (D2-Q4).

  These are migrations, so they need approval when implemented.
- **One new business permission, `grant_support_access`.**
- **Dependency gate.** `spec/architecture/dependency_inventory_spec.rb` fails on any `app/` file or schema table not
  mapped to a domain; platform code is mapped to the seventh domain `platform` (D2-Q10, §4.1) when implemented.
- **A second authentication scope adds configuration to maintain.** That is accepted for the isolation it buys.

---

## 9. Decisions

All ten were approved by the owner on 2026-12-08 and are final.

| # | Question | Options considered | **Approved** |
|---|---|---|---|
| D2-Q1 | May Support Access ever write? | (a) read-only; (b) read-write as separate consent | **(a) read-only in the first release**; a write mode needs a new decision |
| D2-Q2 | Grant duration | 24 h / 72 h / 7 d | **Maximum 72 h; default requested 24 h** |
| D2-Q3 | Who in a business may consent? | owners only; holders of `grant_support_access` | **Holders of `grant_support_access`; owners hold it by default** |
| D2-Q4 | Platform audit storage | A separate table / B polymorphic actor / C synthetic user (§6.3) | **A — separate append-only table** |
| D2-Q5 | Second-factor method | TOTP; WebAuthn; both | **TOTP first; WebAuthn later** |
| D2-Q6 | Network restriction | none; IP allow-list; VPN only | **IP allow-list** |
| D2-Q7 | Emergency access without consent | none; break-glass | **None** |
| D2-Q8 | Grants of a suspended business | revoke; keep | **Revoke all grants on suspension** |
| D2-Q9 | Where the platform is served | same host; own host | **Separate host, own cookie and origin** |
| D2-Q10 | Domain ownership of platform code | seventh domain; inside Organization & Access | **Seventh domain `platform`** |

### 9.1 Implementation parameters (not architectural decisions)

These are values and specifications settled in the phase that needs them, within the decisions above. They are listed
so they are not mistaken for decided values.

| Parameter | Proposal | Needed by |
|---|---|---|
| Support Request lapse period | 7 days | Phase 2 |
| Platform session idle / absolute timeout | 30 min / 8 h | Phase 1 |
| Sign-in and TOTP lockout thresholds | e.g. 5 failures → 15 min lock, escalating | Phase 1 |
| Platform metadata counts shown on business list | none until specified (§4) | Phase 1 |
| Sensitive-field list per area | specified with each support screen | Phase 3 |
| Platform host name, TLS, IP allow-list contents | infrastructure (§10.1) | Phase 1 deployment |

---

## 10. Implementation phases (planned; each needs approval)

1. `PlatformAdmin` model, authentication on its own host (D2-Q9), TOTP (D2-Q5), IP allow-list (D2-Q6), lockout,
   bootstrap task, `platform/` namespace, `Platform::ApplicationPolicy`, `platform` domain in the dependency gate and
   the tenant registry (D2-Q10).
   Platform audit table (D2-Q4). Isolation specs: a business session is refused everywhere in `platform/`, a platform
   session is refused everywhere in business namespaces, and owners get no platform rights.
2. Support Request / Grant / Session models and consent UI on the business side; `grant_support_access` permission.
   No data access yet.
3. Read-only support surface (scoped per §5.4), per-request enforcement (§5.5), expiry job, revocation, revocation on
   suspension (when suspension exists), banner, full per-request audit, gate rule for the `platform/support/`
   subtree. Specs for immediate revocation and expiry on the next request, out-of-scope refusal, cross-business
   refusal, GET-only routing, no Active Storage URLs in support views, and fail-closed audit (no data when the audit
   write fails).

Not planned: write access, exports, API support access and emergency access — each needs a new decision.
WebAuthn is approved for a later phase (D2-Q5) and needs its own implementation approval.

### 10.1 Security prerequisites

| Prerequisite | Why | Before |
|---|---|---|
| Non-superuser application database role, not owner of `platform_audit_events` | Without it the append-only trigger can be disabled by the application itself (§6.4). Design approved (DB-1 … DB-10 except DB-2, `docs/adr_database_roles.md`); not implemented | Treating platform audit as tamper-resistant; ideally Phase 1 |
| Audit table protection: append-only trigger, no update/delete path, `REVOKE UPDATE, DELETE` from the application role | Rows must not change through normal application access | Phase 1 |
| Platform host, DNS and TLS certificate; host-only `Secure` cookie | D2-Q9 | Phase 1 deployment |
| TOTP enrolment, encrypted secret storage, reset by another admin | D2-Q5 | Phase 1 |
| IP allow-list contents, trusted proxy configuration | D2-Q6; client IPs must not be spoofable | Phase 1 deployment |
| Grant revocation and expiry: per-request database check, expiry job, suspension hook | Requirement 8, D2-Q8 | Phase 3 |
| File streaming controls (if files are ever shown): per-request grant check and download audit; no Active Storage URLs | Bearer URLs outlive revocation | Before any support screen shows a file |

---

## 11. Rules that must not be violated

- **Never** grant platform rights through `User`, `owner?`, `PermissionRole` or the `admin/` namespace.
- **Never** let a `PlatformAdmin` read or write business data outside an active, in-scope, unexpired, unrevoked
  Support Grant.
- **Never** take the business of a Support Session from anything but the grant.
- **Never** create, extend or widen a grant from the platform side.
- **Never** perform a support action without writing its audit entry.
- **Never** delete Support Requests, Grants, Sessions or their audit records.
- **Never** serve platform pages on the business host, or business pages on the platform host.
- **Never** render business data when its audit row could not be written.
- **Never** render an Active Storage URL in a support view.
- **Never** give access without the business's consent — there is no emergency path.

---

## 12. Revision history

| Date | Change |
|---|---|
| 2026-12-08 | Initial ADR (PR #213). |
| 2026-12-08 | Review corrections: |
| | • §3: a second Devise scope on the same host shares the session cookie, CSRF token and sign-out, so a separate cookie needs a separate host (D2-Q9); per-request active check; brute-force limits; first-admin bootstrap. |
| | • §5.2: no self-consent; `grant_support_access` is not branch-scopable. |
| | • §5.5: dedicated read-only support controllers instead of reusing business controllers and policies; GET/HEAD only; no Active Storage URLs; no exports; secrets never shown; database clock; scope refusal vs session termination; in-flight requests. |
| | • §6.1: fail-closed writer — the existing audit helpers require a `User` actor, and durable audit is not fail-closed. |
| | • §6.2: download event. |
| | • §6.3: option B affects more tables than stated. |
| | • §6.4: field design with three actor kinds, tamper resistance and its database-roles dependency, retention. |
| | • §8: dependency gate (D2-Q10). |
| 2026-12-08 | Owner approved D2-Q1 … D2-Q10. Recorded in §1.1 and §9, applied throughout: read-only only (no write mode or write event); 24 h default / 72 h maximum; consent and default holders of `grant_support_access`; separate audit table approved; TOTP mandatory, WebAuthn later, enrolment and recovery; IP allow-list with trusted proxies; no emergency access; revocation on suspension; separate host and cookie details; the `platform` domain (§4.1). Added §1.2 status, §9.1 implementation parameters, §10.1 security prerequisites, sensitive-data default, audit-before-data, refusal reason field, honest tamper-resistance limits. |
