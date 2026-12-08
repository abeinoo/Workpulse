# ADR: Platform Administration Identity and Support Access (D-2)

**Status:** Accepted (decision) — design only, **not implemented**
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
| Authentication | Separate Devise scope (`devise_for :platform_admins`, own controllers and routes) **or** a dedicated authenticator. Either way it has its own Warden scope, its own session key and its own cookie. No shared session with `:user`. |
| Credentials | Email + password, **mandatory second factor** (TOTP or WebAuthn) before any platform action. No self-registration and no password-reset email flow: admins are created and reset by another platform admin (or a console task), and every such action is audited. |
| Session | Short idle timeout and absolute lifetime (proposed: 30 min idle, 8 h absolute). Re-authentication (step-up) before opening a Support Session. |
| Account lifecycle | `active` / `deactivated`; deactivation ends all platform sessions and all of that admin's Support Sessions immediately. No deletion (audit references must remain resolvable). |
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
  - `view_businesses`: platform metadata only — name, status, created at, counts. No business records.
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
2. The business is notified in-app. Who may consent is set by a new business permission, `grant_support_access`.
   Owners hold it implicitly, and it is added through the normal "Adding a new permission" steps in `CLAUDE.md`.
3. A consenting `User` sees the requester's identity, the reason, the scope and the duration. They may **approve as
   requested**, **narrow** the scope or duration (never widen it), or **reject**. Approval needs a fresh password
   confirmation.
4. Approval creates a **Support Grant**. Nothing is granted by default, by silence or by timeout: an unanswered
   request expires (proposed 7 days) and grants nothing.
5. The platform side cannot create, extend, widen or approve a grant. An **extension** is a new request that needs a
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

  Any failure ends the session (`terminated`) and returns a terminal "access ended" page. This makes revocation and
  expiry effective **on the very next request** (requirement 8), without relying on a background job.
- **Background expiry job** (Solid Queue recurring): it marks grants past `expires_at` as `expired` and closes their
  sessions, so state and audit are correct even when no request arrives. It is a safety net only; the per-request
  check above is the enforcement.
- **Revocation** by the business (any holder of `grant_support_access`) is immediate. It writes the revocation and
  terminates open sessions in one transaction.
- **Long-lived channels.** No Action Cable or Turbo Stream subscription is opened for a Support Session. If one is
  added later, it must re-check the grant on each message and disconnect on termination.
- **Business context during a session** comes from the grant (`grant.business_id`) and nothing else. It is never
  taken from a request parameter, and a session cannot switch businesses.
- **Data access path.** Support screens load data through the same business-scoped relations and services as
  business screens, with the business taken from the grant. Writes (if D2-Q1 allows them) go through the existing
  services with a support actor (§6.3), never through direct model writes.
- **Visible banner.** Every support page shows the business, scope, remaining time and an "end session" control.

---

## 6. Audit

### 6.1 Requirements

- **Every lifecycle transition** in §5.3 and **every request made during a Support Session** is recorded: reads as
  well as writes, refusals as well as successes.
- **Audit entries are append-only** and never deleted.
- **The business sees all support activity on its own data**: who, when, what, and under which grant.
- **Platform audit is never readable by business users**, except the support entries about their own business.
- **Fail-closed.** If the audit entry for a support action cannot be written, the action is refused. A support
  session is a privileged path, so the `log_audit` fail-open mode is not acceptable here; it uses the `log_audit!` /
  durable semantics (`docs/durable_audit_operations.md`).

### 6.2 Events

| Event | Recorded with |
|---|---|
| `platform_admin.sign_in` / `sign_in_failed` / `sign_out` / `second_factor_failed` | admin, IP, user agent |
| `platform_admin.created` / `deactivated` / `reactivated` / `credentials_reset` / `permissions_changed` | actor admin, target admin, before/after |
| `support_request.created` / `withdrawn` / `lapsed` | admin, business, reason, requested scope and duration |
| `support_request.approved` / `rejected` | consenting user, approved scope, `starts_at`, `expires_at`, narrowing applied |
| `support_grant.revoked` / `expired` | revoking user, or `system` for expiry; open sessions terminated |
| `support_session.opened` / `closed` / `terminated` | admin, grant, termination cause, IP |
| `support_session.request` | grant, session, HTTP method, route name, record type and id where resolvable, response status (one entry per request) |
| `support_session.refused` | grant, session, attempted route/area/mode, reason (`out_of_scope`, `expired`, `revoked`, …) |
| `support_session.write` (only if D2-Q1 allows writes) | as for the underlying business service, with the support actor (§6.3) |

### 6.3 Storage — the schema constraint

The existing `audit_logs` table requires `actor_id → users`. A platform admin cannot be written there as-is. Options
(implementation decision D2-Q4, §9):

| Option | Consequence |
|---|---|
| **A. Separate append-only `platform_audit_events` table** (actor `platform_admin_id`, nullable `business_id`, `support_grant_id`, `support_session_id`, action, metadata), plus a business-facing view of the rows where `business_id` = the business | No change to `audit_logs`. Business-side screens read both sources for support activity. Needs the same append-only database triggers as `pending_audit_events`. |
| B. Make the `audit_logs` actor polymorphic (`actor_type` + `actor_id`) | One table, one timeline. Touches every audit reader, the FK and durable audit. A larger change to a critical path. |
| C. Record support actions in `audit_logs` under a per-business "Platform Support" `User` with the admin in metadata | Keeps the schema, but creates a synthetic `User` (contradicts requirement 1's separation and D-1's model). **Not recommended.** |

**Recommendation: A.** Writes performed through existing services during a session (if allowed) also write their
normal `audit_logs` entry. The actor of that entry is unresolved under option A, which is why D2-Q1 (write access) and
D2-Q4 are linked. A read-only Support Access avoids the problem entirely.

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
| Tenant registry | `platform_admins` is `global`. Support requests, grants, sessions and platform audit rows that carry a `business_id` are classified `direct` (or `direct_nullable` with a reason). |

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

---

## 10. Implementation phases (proposed; each needs approval)

1. `PlatformAdmin` model, authentication scope, second factor, `platform/` namespace, `Platform::ApplicationPolicy`.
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
