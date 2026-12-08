# ADR: Platform Administration Identity and Support Access (D-2)

**Status:** Accepted (decision) — design only, **not implemented**. Revised 2026-12-08 after review (see §12)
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
revocation). **Nothing is implemented by this ADR.** Implementation needs its own approved phases, and §9 lists the
choices left open.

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
| Authentication | Separate Devise scope (`devise_for :platform_admins`, own controllers and routes) **or** a dedicated authenticator, with its own Warden scope. **A second Devise scope on the same host does not give a separate cookie:** all Warden scopes live in the one Rails session cookie, share its CSRF token, and Devise's default `sign_out_all_scopes = true` (not overridden in `config/initializers/devise.rb`) makes a business sign-out end the platform session and vice versa. It also puts the platform session in the same browser origin as every business page, so a script injected into any business page could send requests with the admin's cookie. A **separate cookie and origin** therefore needs the platform served from its **own host** with its own session cookie name and domain — see D2-Q9. |
| Credentials | Email + password, **mandatory second factor** (TOTP or WebAuthn) before any platform action. No self-registration and no password-reset email flow: admins are created and reset by another platform admin (or a console task), and every such action is audited. |
| Session | Short idle timeout and absolute lifetime (proposed: 30 min idle, 8 h absolute). Re-authentication (step-up) before opening a Support Session. |
| Account lifecycle | `active` / `deactivated`; deactivation ends all platform sessions and all of that admin's Support Sessions immediately — enforced by an `active` check on **every** platform request (as `ApplicationController#ensure_active_user` does for `User`), not only at sign-in. No deletion (audit references must remain resolvable). |
| Brute force | Sign-in and second-factor attempts are rate-limited and lock the account after repeated failures; every failure is audited (§6.2). The second factor is enrolled at first sign-in, before any other platform action; the very first `PlatformAdmin` is created by a console task whose run is recorded in the platform audit with actor `system`. |
| Network | Optional IP allow-list for the platform namespace (deployment decision, §9). |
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
  surface (§5), never by holding a `User` session.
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
- **Policies:** a `Platform::ApplicationPolicy` hierarchy, separate from `ApplicationPolicy`. It has **no owner
  bypass**: `PlatformAdmin` has no `owner?`, and `User#owner?` is never consulted.
- **Platform metadata ≠ business data.** Platform screens may show business-level operational metadata (name, status,
  counts). They never show employee, payroll, attendance, financial, inventory or audit records. Those are reachable
  only inside an active Support Session.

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
   the requested scope (§5.4) and the duration (bounded by a platform maximum, proposed 72 h; §9).
2. The business is notified in-app (the existing per-user `notifications`, sent to holders of the consenting
   permission). Who may consent is set by a new business permission, `grant_support_access`. It is **not**
   branch-scopable (it acts on the whole business), so it is not added to `SCOPABLE_PERMISSIONS`.
   Owners hold it implicitly, and it is added through the normal "Adding a new permission" steps in `CLAUDE.md`.
3. A consenting `User` sees the requester's identity, the reason, the scope and the duration. They may **approve as
   requested**, **narrow** the scope or duration (never widen it), or **reject**. Approval needs a fresh password
   confirmation.
4. Approval creates a **Support Grant**. Nothing is granted by default, by silence or by timeout: an unanswered
   request expires (proposed 7 days) and grants nothing.
5. **No self-consent.** D-1 allows one person to hold both a `PlatformAdmin` and a business `User`. A request cannot
   be approved by a `User` whose email or phone matches the requesting admin's; the check and its result are recorded
   in the approval event.
6. The platform side cannot create, extend, widen or approve a grant. An **extension** is a new request that needs a
   new consent.

### 5.3 Lifecycle

```
Support Request:  requested ──► approved (creates Grant) | rejected | withdrawn (by requester) | lapsed (unanswered)

Support Grant:    active ──► expired   (expires_at reached)
                         └─► revoked   (business revokes; or platform admin deactivated; or business suspended, if decided)

Support Session:  open ──► closed      (admin ends it)
                       └─► terminated  (grant expired/revoked, admin deactivated, idle/absolute timeout)
```

All terminal states are final. A grant or session never returns to `active` or `open`. Rows are **append-only in
effect**: state changes are recorded as events (§6), and grants and requests are never deleted.

### 5.4 Scope

A grant's scope is an explicit allow-list chosen at consent time, in two dimensions:

- **Areas:** proposed values `workforce_read`, `attendance_payroll_read`, `finance_read`, `inventory_read`,
  `settings_read`, mapped to the six domains / workspaces.
- **Mode:** `read_only` by default. Write access (`read_write`) is a separate, explicit consent per grant. **Whether
  write access exists at all is an open owner decision (§9, D2-Q1).**

A request outside the grant's scope is refused (403) and audited as a refusal.

**Not grantable under any scope:**
- changing login identifiers, passwords, ownership, permission roles or support-access settings;
- granting support access;
- exporting full data sets;
- deleting anything.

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
  `app/services` object and enqueue **no** job. Writes are out of scope while D2-Q1 = read-only; a write design needs
  its own decision (§6.3).
- **Methods.** Only `GET` / `HEAD` are routed under `platform/support/`, and the support base controller refuses any
  other method, so read-only does not depend on each action being written correctly.
- **Downloads and attachments.** Active Storage's default routes (`rails_blob_path`, used today in e.g.
  `finance/bank_disputes/show` and `finance/sales_imports`) are bearer URLs: anyone holding the link can fetch the file
  with no session, and the signed blob id does not expire. A URL rendered during a Support Session would keep working
  after revocation or expiry. Support views therefore **never render Active Storage URLs or variants**. If an area
  needs files, they are streamed by a platform controller that re-checks the grant and audits the download on that
  request (§6.2 `support_session.download`).
- **Exports.** CSV / XLSX / PDF exports (18 business controllers today) are not available in the support surface in
  the first release. A later export is a separately consented, separately audited action.
- **Secrets are never displayed** in any scope: password digests, biometric device tokens (stored in plain text today
  — identity review F5), API or integration credentials.
- **Visible banner.** Every support page shows the business, scope, remaining time and an "end session" control.

---

## 6. Audit

### 6.1 Requirements

- **Every lifecycle transition** in §5.3 and **every request made during a Support Session** is recorded: reads as
  well as writes, refusals as well as successes.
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
| `platform_admin.sign_in` / `sign_in_failed` / `sign_out` / `second_factor_failed` | admin, IP, user agent |
| `platform_admin.created` / `deactivated` / `reactivated` / `credentials_reset` / `permissions_changed` | actor admin, target admin, before/after |
| `support_request.created` / `withdrawn` / `lapsed` | admin, business, reason, requested scope and duration |
| `support_request.approved` / `rejected` | consenting user, approved scope, `starts_at`, `expires_at`, narrowing applied |
| `support_grant.revoked` / `expired` | revoking user, or `system` for expiry; open sessions terminated |
| `support_session.opened` / `closed` / `terminated` | admin, grant, termination cause, IP |
| `support_session.request` | grant, session, HTTP method, route name, record type and id where resolvable, request id (one entry per request, written before data is rendered — §6.1) |
| `support_session.download` | as above, plus attachment id, filename and byte size |
| `support_session.refused` | grant, session, attempted route/area/mode, reason (`out_of_scope`, `expired`, `revoked`, …) |
| `support_session.write` (only if D2-Q1 allows writes) | as for the underlying business service, with the support actor (§6.3) |

### 6.3 Storage — the schema constraint

The existing `audit_logs` table requires `actor_id → users`. A platform admin cannot be written there as-is. Options
(implementation decision D2-Q4, §9):

| Option | Consequence |
|---|---|
| **A. Separate append-only `platform_audit_events` table**, plus a business-facing view of the rows where `business_id` = the business | No change to `audit_logs`. Business-side screens read both sources for support activity. Needs the same append-only database triggers as `pending_audit_events`. Field design: §6.4. |
| B. Make the audit actor polymorphic (`actor_type` + `actor_id`) | One table, one timeline. `audit_logs` is not the only table with an actor FK to `users`: `pending_audit_events`, `user_audit_logs` and `payroll_audit_logs` have one too, and `AuditLoggable` / `Audit::DurableEntry` derive the business from `actor.business`. Touches every audit reader and writer on a critical path. |
| C. Record support actions in `audit_logs` under a per-business "Platform Support" `User` with the admin in metadata | Keeps the schema, but creates a synthetic `User` (contradicts requirement 1's separation and D-1's model). **Not recommended.** |

**Recommendation: A.** Writes performed through existing services during a session (if allowed) would also have to
write their normal `audit_logs` entry, whose actor must be a `User`; under option A that actor is unresolved, which is
why D2-Q1 (write access) and D2-Q4 are linked. A read-only Support Access avoids the problem entirely.

### 6.4 Platform audit record (option A) — fields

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
| `outcome` | `succeeded` / `refused` / `failed`, plus a reason code for refusals |
| `request_id`, `ip`, `user_agent`, `http_method`, `route` | request correlation with application logs |
| `changes` | before / after values for lifecycle and admin-management events (scope narrowed, expiry set, permissions changed); empty for reads |
| `metadata` | anything else the event table lists |

- **Tamper resistance.** An append-only trigger rejects `UPDATE` and `DELETE`, as for `pending_audit_events` today
  (`audit_logs` itself has no such trigger). While the application connects as a PostgreSQL superuser (the
  `DB_USERNAME` default is `postgres`), the application role can disable triggers, so full tamper resistance depends
  on the pending database-roles decision. A hash chain over rows is an optional later addition, not required.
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
| Grant ↔ scope | Explicit area and mode allow-list. Identity, ownership and permission changes, support settings, bulk export and deletion are never grantable. |
| Time | Every grant has `expires_at`. It is checked on every request; the job is a safety net. |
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
  - `platform_audit_events` (if D2-Q4 = A).

  These are migrations, so they need approval when implemented.
- **One new business permission, `grant_support_access`.**
- **Dependency gate.** `spec/architecture/dependency_inventory_spec.rb` fails on any `app/` file or schema table not
  mapped to one of the six domains, so platform code needs an owner in the inventory — see D2-Q10.
- **A second authentication scope adds configuration to maintain.** That is accepted for the isolation it buys.

---

## 9. Open questions (owner or implementation decisions — not decided here)

| # | Question | Options | Recommendation |
|---|---|---|---|
| D2-Q1 | May Support Access ever write? | (a) read-only only; (b) read-write as a separate explicit consent per grant | **(a) for the first release.** Add (b) later with its own decision. |
| D2-Q2 | Maximum grant duration and request lapse period | e.g. 24 h / 72 h / 7 d; lapse 7 d | 72 h maximum, 7 d lapse |
| D2-Q3 | Who in a business may consent? | owners only; or holders of `grant_support_access` | Holders of `grant_support_access` (owners implicitly) |
| D2-Q4 | Platform audit storage | A / B / C (§6.3) | **A** |
| D2-Q5 | Second-factor method | TOTP; WebAuthn; both | TOTP first, WebAuthn later |
| D2-Q6 | Network restriction of `platform/` | none; IP allow-list; VPN only | IP allow-list (deployment config) |
| D2-Q7 | Emergency access without consent (legal order, active incident) | none; break-glass with two-admin approval + after-the-fact business notice | **None** in the first release (requirement 5 has no exception) |
| D2-Q8 | Does a suspended business's grant stay valid? | revoke on suspension; keep | Depends on the suspension decision (not decided) |
| D2-Q9 *(added in review)* | Where is `platform/` served? | (a) same host, second Devise scope; (b) its own host (e.g. a platform subdomain) with its own session cookie | **(b)** — only (b) gives the separate cookie and origin §3 requires; (a) shares the session cookie, CSRF token and sign-out with business users (§3) |
| D2-Q10 *(added in review)* | Which domain owns platform code in the dependency inventory? | (a) a seventh `platform` domain allowed to read Organization & Access's `Business`; (b) inside Organization & Access | **(a)** — the platform is not part of any business's organization and must not reach business internals except through the support surface |

---

## 10. Implementation phases (proposed; each needs approval)

1. `PlatformAdmin` model, authentication scope on its own host (D2-Q9), second factor, `platform/` namespace,
   `Platform::ApplicationPolicy`, dependency-inventory mapping (D2-Q10).
   Platform audit table (D2-Q4). Isolation specs: a business session is refused everywhere in `platform/`, a platform
   session is refused everywhere in business namespaces, and owners get no platform rights.
2. Support Request / Grant / Session models and consent UI on the business side; `grant_support_access` permission.
   No data access yet.
3. Read-only support surface (scoped per §5.4), per-request enforcement (§5.5), expiry job, revocation, banner, full
   per-request audit. Specs for immediate revocation and expiry on the next request, out-of-scope refusal,
   cross-business refusal, and fail-closed audit.
4. (Only if D2-Q1 = b) write access through existing services with a support actor.

---

## 11. Rules that must not be violated

- **Never** grant platform rights through `User`, `owner?`, `PermissionRole` or the `admin/` namespace.
- **Never** let a `PlatformAdmin` read or write business data outside an active, in-scope, unexpired, unrevoked
  Support Grant.
- **Never** take the business of a Support Session from anything but the grant.
- **Never** create, extend or widen a grant from the platform side.
- **Never** perform a support action without writing its audit entry.
- **Never** delete Support Requests, Grants, Sessions or their audit records.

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
