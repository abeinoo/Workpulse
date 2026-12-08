# Identity and account security review — 2026-12-08

**Baseline:** `main` `1a16acc2`. **Scope:** the `User` ↔ `Business` relationship, login identifiers, sign-in,
self-registration, employee account creation and onboarding, the Organization & Access account interface, API
authentication and business context, and account-existence disclosure.
**Binding decision:** **D-1 (owner, 2026-12-08)** — every `User` belongs to exactly one `Business`; a person working
for several businesses has one account per business; email, phone and ID-card number stay globally unique; no
multi-business membership, no account switching; platform administrators get a separate identity system (D-2, not
decided). This review does not reopen D-1.

> **Status note (2026-12-08, later the same day):** D-2 is now **decided** — platform administrators get a separate
> `PlatformAdmin` identity, and business data is reachable only through consented, read-only, time-limited and
> audited Support Access (`docs/adr_platform_admin_identity.md`, PRs #213 / #215 / #216; not implemented). Q-F2 is
> still open; its option C depends on Support Requests, which are designed but not built. The rest of this review is
> unchanged.

**Method:** code reading on `main`, plus request specs run on a disposable test database built from `db/schema.rb`
(no Production or replica access, no shared test database touched). "Confirmed" = reproduced by a request spec or
unambiguous code; "Potential" = code-evident, not reproduced.

## Summary

| # | Finding | Status | Action |
|---|---|---|---|
| F1 | Devise self-service routes let a user delete their own account and change their password without Organization & Access rules or audit (BUG-051) | **Confirmed** | Fixed in PR #207 (not merged) |
| F2 | The employee form and onboarding review reveal whether an email, phone or ID card exists in **another** business | **Confirmed** | Owner decision (inherent to D-1's global uniqueness) |
| F3 | `users.business_id` is nullable in the database | **Confirmed** (schema) | Migration needs approval |
| F4 | Owner bypass (`User#can?`) is business-agnostic; record isolation depends on scoped lookups | Potential (none found open) | Add a guard spec later |
| F5 | Biometric device tokens are stored in plain text | Potential | Migration needs approval |
| F6 | API staff realm uses the session cookie with CSRF verification skipped | Known (documented) | API authentication decision |
| — | Sign-in, self-registration and API login do not disclose account existence | **Verified** | None |

## D-1 conformance (verified)

| Rule | Implementation | Evidence |
|---|---|---|
| One business per account | `users.business_id` + `belongs_to :business`; `validates :business, presence: true` | `app/models/user.rb:32`, `:116`; FK `add_foreign_key "users", "businesses"` |
| Global login identifiers | Unique indexes on `users.email`, `users.phone_number`, `users.identity_card_number`; matching model validations | `db/schema.rb` (`index_users_on_email` / `_phone_number` / `_identity_card_number`); `app/models/user.rb:108-113` |
| Per-business employee code | `uniqueness: { scope: :business_id }` + partial unique index | `app/models/user.rb:106`; `index_users_on_business_id_and_lower_employee_code` |
| Sign-in resolves exactly one account | Email: case-insensitive exact match; phone: exact stored match, else exactly one equivalent number — ambiguity signs in no one | `User.find_for_database_authentication`, `User.find_by_phone_login` (`app/models/user.rb:137-155`) |
| Business context from the account only | Web: `current_user.business`; API: `Api::V1::BaseController#current_business` = `current_user&.business`; no request parameter selects a business | `app/controllers/application_controller.rb`, `app/controllers/api/v1/base_controller.rb:28` |
| Account writes through Organization & Access | `OrganizationAccess::Accounts` stages login identifiers, status, role, ownership (D1), enforced by `organization_access_account_interface_boundary_spec.rb` | F1 was the remaining bypass |
| No membership / switching | No membership table, no business switcher, no per-request business parameter | Schema and routes |

## Findings

### F1 — Devise self-service account routes bypass Organization & Access (BUG-051) — Confirmed, fixed in PR #207

Reproduced on `main`: `DELETE /users` deleted a signed-in employee's own row (no `OrganizationAccess::DeleteUser`, no
`UserPolicy#destroy?`, no audit entry); `PATCH /users` with the current password changed the password with no audit
entry (the email in the same request was not applied); `GET /users/edit` 200; `GET /users/cancel` 302. PR #207
routes registrations for sign-up only and adds `spec/requests/security/devise_self_service_routes_spec.rb`. Bug
register: BUG-051.

### F2 — Cross-business existence disclosure of login identifiers — Confirmed, needs an owner decision

An administrator of business A who may create employees, entering an identifier that belongs to an account of
business B, is told it exists:

| Path | Message (EN) | Code |
|---|---|---|
| Employee form, create / update | "Email has already been taken", "Phone number has already been taken", "Identity card number has already been taken" (422); an unused value saves (302) | `validates … uniqueness` in `app/models/user.rb:108-113` (global) |
| Employee data request review | "The phone number is already registered to another employee", "The national ID is already registered to another employee" | `EmployeeDataRequests::Reviewer` (`app/services/employee_data_requests/reviewer.rb:193-195`, `User.where(...)` across all businesses) |

Reproduced 2026-12-08 with two businesses (request spec, disposable database). **This is a direct consequence of
D-1's global uniqueness:** as long as the database refuses a second account with the same identifier, *any* refusal
— whatever its wording — tells the administrator the identifier exists somewhere. Rewording the message does not
remove the signal. It cannot be fixed in code without changing D-1, so it is **not** changed here.

Exposure today: only administrators holding `manage_employees` (or the onboarding reviewer permission), one
identifier per form submission, and only with a second business in the database. It discloses existence, not which
business or any account data. Options for the owner: see *Decisions* below.

### F3 — `users.business_id` is nullable in the database — Confirmed (schema)

Every other tenant table's `business_id` is NOT NULL (`docs/architecture/tenant-ownership.md`). For `users` the
model requires a business and every creation path sets it (`OrganizationAccess::Accounts.build(business_id: …)`,
self-registration only activates pre-created accounts, seeds), but the column allows NULL. A row written outside the
model (SQL, `insert_all`, a future import) could exist without a tenant, and the code that derives the business from
`current_user.business` assumes it is present (not exercised here). Every application creation path goes through
`OrganizationAccess::Accounts.build(business_id: …)` (employee form, onboarding approval). Fix: a reviewed migration — check for NULL rows first (read-only), then
`change_column_null :users, :business_id, false`. **Not done here** (schema change without approval). Tracked by the
registry's `direct_nullable` exception, which fails once the column becomes NOT NULL so the exception is removed.

### F4 — Owner bypass is business-agnostic — Potential (no open path found)

`User#can?` returns `true` for the owner without looking at the record (`app/models/user.rb:246`), so an owner's
record-level access in business B is refused only if the record is loaded through a business-scoped relation or a
policy compares the business. 33 of 76 policy files compare the business (`same_business?` or equivalent); the rest
rely on the controller's lookup. A heuristic search of `app/controllers` for `find(params…)` / `find_by(id: params…)`
found every sampled lookup (17 chains across payroll, deposits, handovers, transfers, adjustments, products, punch
logs, imports, onboarding and the API) scoped through `policy_scope` or an explicit `business_id` filter; none was
unscoped. Cross-business request specs exist for many resources (`spec/requests/security/*business_scope*`,
`inventory_cross_business_references_spec.rb`, `performance_cross_business_spec.rb`). **Not exhaustive.**
Recommendation: an architecture spec that fails on an unscoped `Model.find(params…)` in a controller, with an
allow-list — a separate change.

### F5 — Biometric device tokens stored in plain text — Potential

`biometric_devices.token` is a plain string with a unique index, looked up with
`BiometricDevice.active.find_by(token:)` (`app/controllers/api/v1/biometric_base_controller.rb:20`). A database read
(backup, replica, SQL access) exposes every device's credential, which authorizes punches for that device's branch.
Recommendation: store a digest (e.g. SHA-256 of a high-entropy token) and compare digests — needs a migration and a
rotation plan for installed devices. **Not done here.**

### F6 — API staff realm: session cookie, CSRF not verified — Known

Documented in `docs/api/authentication.md`: `/api/v1` uses the Devise session cookie with
`skip_before_action :verify_authenticity_token`, mitigated only by the cookie's default `SameSite=Lax`. There are no
API tokens. Before more API domains or third-party / mobile clients are added this needs an API-authentication design
(token or session-bound CSRF). Not changed here.

### Verified — no account-existence disclosure in sign-in and self-registration

* **Web and API sign-in:** one failure message for a wrong password, an unknown login and an inactive user
  (`docs/api/authentication.md`, locked by `spec/requests/api/v1/characterization/authentication_spec.rb`).
* **Self-registration** (`Users::RegistrationService`): password rules are checked on a throwaway record before any
  lookup; unknown, ambiguous, inactive, already registered, invalid and audit-failure cases all return the same
  `auth.register.not_available` message; rate limited per IP + hashed phone and per IP. The phone-only proof is an
  **accepted risk** (owner decision 2026-11-15, OA-S6): anyone who knows a pending employee's mobile number can claim
  that account first.
* **Password reset:** Devise password routes are skipped app-wide; administrators reset passwords
  (`admin/user_passwords`).
* **Deactivated users** are signed out on their next request (`ApplicationController#ensure_active_user`,
  `User#active_for_authentication?`).

## Decisions needed from the owner

**Q-F2 — How to treat the cross-business identifier signal that D-1's global uniqueness creates.**

| Option | Consequence |
|---|---|
| A. Accept and document it as a known residual risk of D-1 | No change; administrators of one business can test whether an identifier exists elsewhere, one submission at a time |
| B. Accept, and limit / audit it: rate-limit uniqueness refusals per administrator and write an audit entry when an identifier is refused because it belongs to another business | Probing becomes slow and visible; the signal remains; small code change, no schema change |
| C. Route conflicts to a platform operator ("this identifier cannot be used — contact support") with the same wording for every refusal | Same signal; adds a support path; depends on D-2 (platform administration) |
| D. Per-business uniqueness | Removes the signal but **contradicts D-1** — not proposed |

Recommendation: **B** — it keeps D-1 intact, makes probing detectable, and needs no schema change. Until decided,
nothing is changed.

**F3 and F5** need migration approval (not new policy): F3 a NOT NULL constraint on `users.business_id` after a
read-only NULL check; F5 hashing device tokens with a device re-enrolment plan.
