# Phone one-time-code sign-in (API only) — Phase A specification

> **PAUSED (owner, 2026-12-24).** WhatsApp OTP and phone OTP sign-in work is postponed until the 3asb company
> registration is complete. Current state, blockers and the exact resume steps:
> [`whatsapp_otp_pause_and_resume.md`](whatsapp_otp_pause_and_resume.md).

**Status:** **Phase A CLOSED** (owner, 2026-12-21, second closure; §2.11). It was first closed the same day (§2.8), reopened
by the owner review (§2.9), and closed again after D-1…D-5 were approved. **Phase B is
authorized** (owner, 2026-12-21, second authorization): implementation, writing M-P1 and rehearsing it on a disposable
database. **Not authorized:** migrating Development, shared E2E, Staging or Production; deployment; activation; merging.
What is implemented, tested and rehearsed so far is recorded only in the [plan](phone_otp_implementation_plan.md) §0.
"Not implemented" and "planned only" elsewhere in this file describe the state when Phase A closed. The backend (B1–B6) is
now written; clarifications found while implementing are in plan §0.1.
**Documents:** [security review](phone_otp_security_review.md) (SR-1…SR-35), [decision record](phone_otp_decision_package.md),
[plan](phone_otp_implementation_plan.md).
**Owner decision 2026-12-22 (§2.12): phone first, account after.** Every deliverable number gets a real code; the
account is decided only after a valid code (sign in, or join / create a workspace). It supersedes CG-011-D1 and D2 as
§2.12 lists; where an older section below disagrees, §2.12 wins and the section says so.
**Owner decisions:** 2026-12-21 — phone sign-in by one-time code only, with no password step; CG-011-D1…D5 approved
(recorded in 3asb-web `docs/backend-bugs/CG-011-no-api-for-phone-first-otp-sign-in.md` and
`docs/architecture/work-pulse-auth-backend-spec.md` §3, §7, §10); Phase A review decisions Q1–Q10 (§2.2). All are
binding.
**Baseline:** `main` @ `6f79bde6` (PR #292).
**Supersedes:** "Login stays password-only" (`otp_verification_architecture.md` §1) **for API phone sign-in only**.
WorkPulse HTML views stay password-based exactly as today, and **a phone sign-in never authenticates them** (§8).
**Migration:** M-P1, schema approved in principle; complete package in
[`phone_otp_migration_proposal.md`](phone_otp_migration_proposal.md). **Written and rehearsed on a disposable database only**;
each execution elsewhere needs separate owner approval.

## 1. Summary

| | |
|---|---|
| What | An API client signs in with a phone number and a one-time code. A correct code issues API tokens, or an **API-only** browser session that WorkPulse HTML views do not accept (§8). There is no password step before or after the code. |
| Where | New JSON endpoints under `/api/v1/auth/phone_otp`, a new `Api::V1::Auth::PhoneOtpsController` and a new `OrganizationAccess::Identity::PhoneSignIn` service; an API-only session realm in `Api::V1::BaseController` (§8). |
| Engine | The existing `Verification` engine with the existing `sign_in` purpose, `AnonymousChallenge` decoys, `ChallengeToken`, `Messaging` (WhatsApp first, automatic SMS fallback), `Captcha`, `ApiTokens` (`ApiSession`, `Issuer`, `Revoker`), `Auth::TokenResponse`, `LoginPayload`. No second OTP or token system. |
| Default | Off. A new OTP flow `phone_sign_in` whose global default is the database switch `phone_sign_in_switch` (seeded disabled; R15, §7.1) — **not** `config/otp.yml` (superseded, §2.8) — with the existing per-business override. |
| Not touched | HTML sign-in (Devise, `Users::SessionsController`, HTML routes, views, session behaviour), `/api/v1/auth/login`, `/api/v1/auth/logout`, `/api/v1/auth/tokens`, email sign-in, Google sign-in, activation, registration, password confirmation of sensitive actions. |

## 2. Binding owner decisions

### 2.1 Approved 2026-12-21 (CG-011)

| ID | Decision |
|---|---|
| Code only | Phone number → one-time code → signed in. No password before or after the code. No `next: "password"`, no `sign_in_token`, no `sign_in/complete`. Only a code of the dedicated `sign_in` purpose signs in; codes of any other purpose are refused, and a phone sign-in code is refused by every other flow. No session or token before a valid code. Single use, expiry, attempt, resend and rate limits as `Verification::Policy`. |
| **CG-011-D1** | **[Superseded 2026-12-22 by §2.12: every deliverable number gets a real code; a decoy only for an undeliverable number; the account outcome after a valid code.]** Unknown and ineligible numbers get a **decoy** challenge and a generic answer. A decoy never sends a WhatsApp or SMS message (no adapter call, no `messaging_deliveries` row). No delivery status is exposed for phone sign-in, for real and decoy challenges alike. Response content, status codes, headers, visible limits, timing and status must not tell a real challenge from a decoy. Wrong, expired and locked codes answer alike. |
| **CG-011-D2** | **[Superseded 2026-12-22 by §2.12: `unverified` is eligible and a successful sign-in makes it `verified`; since the final flow (§2.12.1) `legacy` is made `verified` too.]** `legacy` and `verified` phone contacts are eligible; `unverified` is not (it gets the D1 decoy). A successful sign-in **never** changes the trust state: `legacy` stays `legacy`, `phone_number_verified_at` is untouched. Only activation, recovery and contact verification (`ContactTrust.mark_verified!`) may change it. |
| **CG-011-D3** (amended by **D4**, owner, 2026-12-24) | A global switch, **OFF by default**, with optional per-business overrides. **The global switch is the master** (D4): while it is OFF, or its row is missing, phone sign-in is off for every business and not offered, whatever any override says; while it is ON, an override `false` keeps that business out and `true` or unset follows the switch (`Identity::Flags.phone_sign_in_on?`). *Superseded:* until D4 an override, when set, replaced the global default, so an override ON worked while the global switch was OFF. Effective only while Active Record encryption is ready and a live phone channel exists. A business with the flow off answers exactly like an unknown number. |
| **CG-011-D4** | Complete E.164 numbers only. An account is never chosen arbitrarily; shared numbers get the generic D1 answer (made stricter by Q1). Equivalent stored forms (`PhoneNumber.equivalent?`) count as the same number. No phone record is modified and no uniqueness constraint is added. |
| **CG-011-D5** | E2E runs Rails with `RAILS_ENV=test` against the synthetic E2E database, with the fake WhatsApp and SMS adapters. The test runner reads codes through a test-only mechanism outside the application-facing API. Codes never appear in application endpoints, browser responses or application logs. No development-only fake sender. |

### 2.2 Phase A review decisions (owner, 2026-12-21)

| # | Decision | Where |
|---|---|---|
| **Q1** | Shared numbers: refuse (decoy) whenever **any other active account** holds the same number, even when that account is pending activation or holds the number as `unverified`. Never select one account. The answer does not reveal the reason. | §5 |
| **Q2** | Optional user-selected channel `whatsapp` or `sms`; omitted → WhatsApp first with the existing SMS fallback. Anti-enumeration preserved. | §4.1, §10.2 |
| **Q3** | No phone OTP status endpoint. Delivery progress, delivery failure and fallback are never exposed. | §10.4 |
| **Q4** | **Pending** a separate read-only Production report by an operator (aggregate counts only). Nothing is queried in Production by this work. | §17 |
| **Q5** | **Hard requirement:** WorkPulse HTML views stay password-based exactly as today. A successful phone OTP API sign-in must **not** authenticate WorkPulse HTML views. The earlier proposal (a normal shared Devise session) is **rejected**. | §8 |
| **Q6** | The E2E outbox is approved with safeguards. | §14 |
| **Q7** | No public "activation offered" signal. | §12 |
| **Q8** | Reuse the existing email OTP sign-in rate limits. | §11 |
| **Q9** | Sign-in notification on another channel: deferred; no new notification channel in this phase. | §18 |
| **Q10** | SQL statement-count parity is mandatory in CI; timing is a separate diagnostic script with an equivalence methodology (not a p-value alone). | §15.3 |

### 2.3 Option B review decisions (owner, 2026-12-21)

| # | Decision | Where |
|---|---|---|
| Option B | Approved **in principle** (API-only cookie session), subject to the CSRF, lifecycle, compatibility, tenant and test design of §8. | §8 |
| **R1** | Independent HTML and API sessions may coexist in one browser, including different identities, and must stay completely isolated. The React app shows the API-authenticated identity and never confuses it with the HTML session's. | §8.2 AC-ISO-6, §8.4, §8.11 |
| **R4** | Propose a distinct `session.realm` value (`api_cookie`) after inspecting existing values; not implemented yet. | §8.7 |
| **R5** | `DELETE /api/v1/auth/phone_otp/session` ends only the phone API session; `/auth/logout` stays unchanged and must not imply both ended. | §8.4, §8.6 |
| **R6** | Phone API cookie sessions do not depend on the mobile token switch; they depend on the phone OTP flag, encryption readiness and a live eligible channel. | §8.10 |

### 2.8 Phase A closure (owner, 2026-12-21)

**Owner statement:** "Phase A is approved for final closure. M-P1 preparation is authorized. Phase B implementation
is NOT authorized. No application code, migrations, database operations, or production changes are authorized."

Final review corrections (technical, within approved decisions; details in the security review):

| # | Correction | Where |
|---|---|---|
| SR-1 | Validity = generations equal **and** phone sign-in effectively on for the business. Since D4 (2026-12-24) that is: the switch enabled **and** the override not `false` (an override `true` no longer reaches past a global OFF). | §8.6.3 |
| SR-2 | **[SUPERSEDED by §2.9: this design does not work]** The Warden snapshot is taken inside the first prepended callback, before `warden.set_user`, so `ensure_active_user` / Devise's activatable hook can never clear the HTML session's key. | §8.4 |
| SR-3 | Resend of a stale real challenge behaves like a decoy resend (no message). | §8.6.3 |
| SR-4 | Request-time and refresh checks use plain reads (no row locks); only verification locks. | §8.6.3 |
| SR-5 | Switch row: absent in schema-loaded databases (= off); re-insert computes a generation above every existing value. | §8.6.4 |
| SR-6, SR-7 | Event rows insertable only by the record triggers; session / challenge bindings immutable. | §8.6.4 |
| SR-8 | The schema-dump initializer already dumps all triggers (no change); `durable_audit_database_guards_spec` must be updated. | §8.6.4 |
| SR-11 | **[SUPERSEDED by D-2, §2.11: `__Host-`]** Cookie `__Secure-wp_phone_session` (production), host-only (no `Domain`). | §8.5 |
| SR-15 | Query-count claim corrected (T47). | §8.13 |

**Superseded decisions and proposals (kept for history; do not implement):**

| Superseded | Replaced by |
|---|---|
| Q5 first proposal: a normal shared Devise session for phone sign-in | Option B API-only cookie session (§8) |
| Rotating the shared Rails CSRF token at phone sign-in (`request.reset_csrf_token`) | Per-session phone CSRF token (§8.5); the Rails token is untouched |
| Global default `flows.phone_sign_in` in `config/otp.yml` | Database switch `phone_sign_in_switch` (R15, §8.6.3) |
| Phone sessions not recorded as revoked on a phone change (implicit fingerprint ending) | `contact_changed` revocation by trigger, user generation (O2, R18) |
| At-use revocation and a 5-minute sweep for business / feature endings | Generations advanced by triggers in the same transaction (R15); sweep withdrawn |
| Generations read at session creation | Generations bound at challenge issue and copied to the session (challenge-binding correction) |
| Column-restricted triggers (`BEFORE UPDATE OF …`) | Row triggers comparing `OLD` / `NEW` (§8.6.4) |
| "`schema_dumper_database_guards.rb` must be extended" | Not needed (SR-8) |
| Validity requiring `switch.enabled` | Effective-on rule (SR-1) |

Open and owner-controlled, **unchanged by closure:** R25, R26, R27, Q4, V1–V6 (and the risks of §8.12).

### 2.9 Independent owner review (2026-12-21, second pass): corrections (accepted with the closure of §2.11)

No approved decision is reversed. Evidence, scenarios and tests: security review.

| # | Correction | Replaces | Where |
|---|---|---|---|
| SR-1 | Two sentences still used "global switch on" or "missing row = off"; both now follow the effective-on rule, and a missing row refuses **everything**, override-on businesses included | wording in §7.1, §8.6.1 | §7.1, §7.2, §8.6.1 |
| **SR-2** | The phone realm no longer uses Warden or the Rails session at all: a request-local identity plus "never commit the session". The snapshot-and-restore guard is **withdrawn** | §2.8 SR-2 row | §8.4 |
| SR-3 | Resend of a stale challenge schedules no delivery; messages already queued are a stated residual | "no real message is ever sent" | §8.6.3 |
| SR-6 | The event insert guard is protection against accidents, not against a hostile database role | "only the triggers can insert" | §8.6.4 |
| SR-14, SR-18 | Verification is **two** transactions; decoys never reach the second; a failed second transaction does not undo the attempt count | single-transaction description, R24, T59 | §8.6.3, §9 |
| SR-20 | Two unreadable `settings` versions advance `B` | — | §8.6.3 |
| SR-23 | Generation and lock logic lives in the Organization & Access service; `Verification` receives opaque values | locks inside `verification.rb` | §8.6.3, §16 |
| SR-25 | Business event table gets a foreign key; all new tables enter the tenant registry | "no foreign keys" for that table | §13 |

### 2.11 D-1…D-5 approved; Phase A closed (owner, 2026-12-21)

| # | Decision [APPROVED; not implemented] | Resolves | Where |
|---|---|---|---|
| **D-1** | Request-only phone API identity; no Warden/Devise authentication calls; no HTML session-cookie writes | SR-2 | §8.4 |
| **D-2** | `__Host-` cookie prefix with `Secure`, `Path=/`, no `Domain` | SR-28, R32 | §8.5, §8.12.4 |
| **D-3** | Exact Origin validation instead of the Rails HTML session token for the phone cookie flow, with the seven conditions below | SR-35 | §8.5, §8.12.5 |
| **D-4** | Business event foreign key, `ON DELETE NO ACTION` | SR-25 | [proposal](phone_otp_migration_proposal.md) §2.7.1 |
| **D-5** | Compatibility release before the migration and the feature; never roll back below it | SR-21, SR-33, R35 | [plan](phone_otp_implementation_plan.md) §4.1 |

In these documents "D-1…D-5" with a hyphen in this table means the phone sign-in decisions. They are not CG-011-D1…D5, nor
the platform decisions D-1 (one business per account) and D-2 (platform administration).

**Mandatory acceptance requirements for D-3 (owner):**

| # | Requirement | Design | Tests |
|---|---|---|---|
| 1 | Reject a missing, `null`, malformed or untrusted `Origin` | §8.5, Origin rule | T7, T8, T36 |
| 2 | Compare with the exact approved HTTPS origin; never use the request `Host` to establish trust | §8.5, §8.5.1 | T35 |
| 3 | Apply to **every** cookie-authenticated phone API operation that needs CSRF protection | §8.5, "Where it applies" | T4, T7, T99 |
| 4 | Reject before any state change | §8.4.1 order | T7, T99 |
| 5 | CORS alone is not a CSRF defence | §8.5, "Layers" | T7 |
| 6 | Interaction with Fetch Metadata and `SameSite` documented exactly | §8.5, "Layers" | T7, T9 |
| 7 | V1–V6 completed before **any** production deployment or activation | §8.5.1, plan §4.1 | operator record |

**Unchanged and OPEN:** SR-26, R25, R26, R27. **Pending:** Q4, V1–V6. **Not authorized:** Phase B, M-P1 writing or
execution, any deployment.

### 2.12 Phone first, account after (owner, 2026-12-22) [APPROVED; implemented on PR #299, not deployed]

**Decision (owner, 2026-12-22).** The user enters a valid phone number. A one-time code is sent through the configured
channel whether or not the number belongs to an account. The user enters the code, the backend verifies it, and only then
is the next step decided:

- **Case A, an eligible existing account:** the user is signed in to it (the API-only phone session, §8, or API tokens).
  An `unverified` phone contact becomes `verified` in the same transaction. No account is created. Activation,
  deactivation, business status and authorization rules are unchanged, and the code never bypasses them.
- **Case B, no account holds the number:** two choices, **Join a Workspace** and **Create a Workspace**.
  - Joining uses the existing business-link flow: registration link, then a registration request, then administrator
    review.
  - No self-service workspace creation flow exists (`create_workspace` is announced `available: false`, as for email).
  - Phone ownership alone never grants a membership, and nothing is created by the code.

This supersedes CG-011-D1 and CG-011-D2 for phone sign-in, as the table below says. Every other rule stands.

| Rule | Before (superseded) | Now | Why | Where |
|---|---|---|---|---|
| Who gets a real code (CG-011-D1, §5, §6) | Only a number held by exactly one eligible account; every other number got a decoy | Every complete E.164 number a channel may deliver to. A decoy only for a number no channel may deliver to: a property of the number and configuration, never of an account | The code proves ownership before anything about an account is decided | §5, §6 |
| What a real code is bound to (§8.6.3) | Always an account and three generations | **Bound** when exactly one eligible account holds the number at start (account and three generations, unchanged). **Unbound** otherwise: no subject, no business, no generations. An unbound code never signs anybody in | Revocation by generation (T50–T52) stays exactly as it was for every code that can sign in | §8.6.3, M-P2 |
| `unverified` phone contact (CG-011-D2) | Not eligible (decoy); a sign-in never changed the trust state | Eligible. A successful phone sign-in makes it `verified` (`ContactTrust.mark_verified!`) inside the T2 transaction that issues the session, with the user row locked. The database moves the user generation (`phone_trust_gained`) and the session carries the new value | Proof of the number by the dedicated sign-in code | §9 |
| `legacy` phone contact | Eligible; stays `legacy` | Eligible; ~~stays `legacy` (N4)~~ **made `verified` on sign-in, as email sign-in does** (final flow point 6, §2.12.1). No generation move (`legacy` → `verified` does not advance, §2.7) | Final flow, owner 2026-12-22 | §9 |
| Answer after a valid code (§4.5, CG-011-D1) | Always `otp.invalid` when nobody was signed in | The email sign-in account outcomes (`Api::V1::Auth::AccountOutcomes`, 422 `business_rule_violation`): `auth.no_account` (next steps `join_workspace` with `requires: registration_link`, and `create_workspace` with `available: false`), `auth.account_inactive`, `auth.account_pending_activation` (`activate_account`, availability per business), `auth.account_unavailable` (several holders, business inactive, phone sign-in off for the business) | Case B needs the choice; the existing contract already carries it | §4.5, §5.1 |
| Unbound code, number eligible by the time of verify | (did not exist) | `otp.invalid`, code consumed, a new code is needed; that code will be bound | A session needs the generations of its start | §5.1 |
| Bound code whose generations moved | `otp.invalid`, proof cancelled | **Unchanged** | §8.6.3 | §8.6.3 |
| Shared numbers (Q1) | Decoy for everybody | Real unbound code; after it `auth.account_unavailable`; never an account choice | Never pick one account | §5 |
| Pending activation (Q7, §12) | Decoy; `auth.account_pending_activation` never returned | Before a code: no signal (unchanged). After a valid code: `auth.account_pending_activation` | Same as email; the caller has proven the number | §12 |
| Business with phone sign-in off (CG-011-D3) | Answered like an unknown number (decoy) | Before a code: like every number (real code). After it: `auth.account_unavailable`. Endpoint availability (§7.2) is unchanged | The flag still decides who may sign in | §7 |

**Unchanged:**
- code only, purpose isolation (§4.6), Q2, Q3, Q5, Q6, Q8 and Q10;
- expiry, attempts, resends, single use, rate limits, CAPTCHA, CSRF and the D-3 Origin rule;
- the realm and the cookie (D-1, D-2), D-4, D-5 and CG-011-D5;
- HTML password sign-in, email sign-in, Google Sign-In and `/api/v1/auth/login`.

**Impact on the open items (none is approved by this decision):**

| Item | Impact |
|---|---|
| V1–V6 | None. Still pending, and still required before any deployment or activation. |
| Q4 | Sharper. A national-form number that cannot be matched (no business country, §17) now gets a real code and then **`auth.no_account`**, which points an existing employee at Join instead of a decoy. The §17 report matters more before activation. |
| R25 | More rows. Every promotion writes one `phone_trust_gained` user generation event. Still open. |
| R26 | None. The Production switch-on restriction (`PhoneSignInDatabaseGuards`) is kept. |
| R27 | None. M-P2 adds no trigger and no function. |
| SR-26 | None. |
| CG-011 (3asb) | D1 and D2 superseded as above; D3, D4 and D5 stand. Recorded in 3asb FD-47. |
| FD-46 (3asb) | Realm lifecycle unchanged. The phone code step now handles the account outcomes (FD-47). The temporary 404 fallback (point 5) is unchanged. |
| §15.3 | Same pre-registered method and criteria, and the same classes. It now compares real bound codes with real unbound ones (and decoys for undeliverable numbers only). It still covers pre-verification behaviour only; after a valid code the account is disclosed on purpose. |
| Schema | **M-P2** (`20261222100000`, [proposal](phone_otp_migration_proposal.md) §14): one CHECK replaced to allow unbound real codes. Rehearsed on a disposable database only. |

#### 2.12.1 Final product flow (owner-approved, 2026-12-22, second message)

The owner confirmed and finalized §2.12 ("do not reopen settled product decisions"):

1. Any syntactically valid phone number can request a real code, account or not. 2. It goes through the configured
channel. 3. Before verification nothing reveals an account or the delivery status. 4. After verification: an eligible
account is signed in (phone API session); with no account the user sees Create a Business or Join a Workspace.
5. Phone ownership alone never creates a Business or grants membership. 6. A verified code proves ownership: the
contact is made `verified` where appropriate; `legacy` or `unverified` labels must not block. 7. All existing
protections stay. 8. Flags stay OFF until activation is approved; no real messages, no providers.

Effect on this document: N1 and N4 are resolved (below); CG-011-D1/D2 stay recorded as superseded. Two readings were
needed to implement it, and are recorded so the owner can correct them:

- **"configured channel" (points 1–2):** a number for which no channel is configured at all (e.g. a country that no
  channel serves) still gets a decoy, because there is nothing to send through; this depends on the number, never on
  an account. Flags off means no number gets anything (404).
- **"Create a Business" (point 4):** shown, but marked *not available yet*: Work Pulse has no business-creation flow
  (HTML sign-up only claims a pre-created employee account). Building one is N5.

**Decisions the owner still has to make (N1–N7):**

| # | Question | Implemented now | Alternative |
|---|---|---|---|
| N1 | **Resolved by the final flow (§2.12.1, point 1): any valid number gets a real code, account or not.** Was: "No real delivery to ineligible numbers": what counts as an ineligible **number**? | Numbers no channel may deliver to (country or configuration) get a decoy. Numbers held by an ineligible **account** (inactive, pending, shared, business inactive or off) get a real code, as "regardless of whether the number belongs to an account" says | A decoy for numbers held by an ineligible account. That makes delivery depend on an account again, which brings back the delivery-job timing channel (§15.3.2) |
| N2 | Cost and abuse: real messages now go to any deliverable number | Existing controls: rate limits per IP and number (Q8), silent destination caps (D17: 5 an hour, 10 a day), CAPTCHA threshold (fail-closed; no provider configured) | A provider-side budget or country allow-list before activation |
| N3 | Disclosure after the code: the holder of a reassigned (recycled) number learns that an inactive, pending or shared account exists for it (no name, no business) | Email parity: the four outcomes | One generic outcome for everything but no_account |
| N4 | **Resolved by the final flow (§2.12.1, point 6): promoted to `verified`** (implemented). Was: `legacy` number after a phone sign-in | ~~Stays `legacy`~~ | Promote to `verified`, as email sign-in does |
| N5 | Create a Workspace | `available: false`; no backend flow exists | A provisioning flow (SaaS D-3…D-7, platform administration) with its own contract |
| N6 | Join after a phone code | The registration request sends its own code (the phone proof is not reused) | A stored, single-use, short-lived onboarding capability bound to the proven number (contract plus schema) |
| N7 | Accepted risk: an `unverified` number typed wrongly by an administrator lets the real owner of that number into the account | Accepted by the decision; the sign-in promotes the number | Restrict unverified sign-in to accounts created by activation |

### 2.13 Canonical web origin `https://3asb.com` (owner, 2026-12-22) [APPROVED; implemented, not deployed]

**Decision (owner, 2026-12-22).** The official web origin of 3asb, including phone sign-in, is **`https://3asb.com`**.

**Why the old rule failed.** The production readiness audit (2026-12-22) found that the 3asb web app is served at
`https://3asb.com`, whose Nginx passes `/api/*` to Work Pulse; `https://workpulse.info` serves the Rails HTML pages
(its `/sign-in` is a Rails 404). Browsers on 3asb therefore send `Origin: https://3asb.com`. The approved production
value was `https://workpulse.info` and had to equal `https://<APP_HOST>`, so **every** cookie-flow phone request from
the real web app would have been refused with `403` (`api.phone_cookie_origin_refused`).

| | Old rule | New rule |
|---|---|---|
| Production trusted origin | `https://workpulse.info` (O9) | **`https://3asb.com`** (literal in `config/phone_sign_in.yml`, never from the environment) |
| Relation to `APP_HOST` | Must equal `https://<APP_HOST>` (O6, §8.5.1 rule 1) | **None.** `APP_HOST` stays the backend host (`workpulse.info`): Rails HTML and admin pages and the links in emails (`PublicUrls`: activation invite, registration link and QR), which open Rails pages that 3asb.com does not serve |
| Fail closed | Mismatch with `APP_HOST` → not offered | A production value that is not a plain `https` origin (lower-case DNS name, default port, no path, wildcard, IP, user part, `localhost`, `example.com`) → not offered, reported at boot |
| Comparison | Byte for byte | **Unchanged** |
| `www` | `www.workpulse.info` refused; operator `301` | `www.3asb.com` refused unless separately approved; operator `301` to `https://3asb.com` |
| CSRF, Fetch Metadata, cookie (`__Host-`, `HttpOnly`, `SameSite=Strict`, `Secure`), realm isolation | — | **Unchanged** |

**Responsibilities.** Backend: one trusted origin, exact match, fail closed; `APP_HOST` for backend links only.
Frontend: calls `/api` on its own origin (`window.location.origin`), never sets `Origin` itself, never names a backend
host. Operator: 3asb.com Nginx passes `/api/*` to Work Pulse without rewriting `Origin` or `Sec-Fetch-*`, redirects
`www` and HTTP to `https://3asb.com` ([operations note](../operations/canonical_origin_3asb.md)).

**Still open.** V1–V6 against the new origin (§8.5.1); whether email links should move to the 3asb pages (`/activate`,
`/join`) — a separate product change, not made here.

### 2.10 Decision preparation (2026-12-21, third pass) — superseded by the approval in §2.11

The owner asked for the evidence before deciding. At that time nothing in this section was approved. Recorded: exact lifecycle, cookie behaviour and proof (§8.4.1–§8.4.5); cookie prefix evaluation (§8.12.4);
foreign key review ([proposal](phone_otp_migration_proposal.md) §2.7.1); release sequence
([plan](phone_otp_implementation_plan.md) §4.1); test design (§8.14). Three points were found and added: SR-33, SR-34,
SR-35. One earlier statement was too narrow and is corrected: SR-26 concerns **every** API request outside the phone
realm, not only Bearer requests.

### 2.7 Challenge binding approved; R20 closed (owner, 2026-12-21)

| # | Decision | Where |
|---|---|---|
| Challenge binding | The challenge-generation binding correction is approved **in principle**. | §8.6.3 |
| **R20** | **Closed** by an append-only `user_phone_session_generation_events` table. It stores **no** old or new phone numbers and no other unnecessary personal data. | §8.6.3, §13 |
| Trust transitions | `legacy` ↔ `verified` is trusted → trusted and does **not** advance the user generation; `legacy`/`verified` → `unverified` and `unverified` → `legacy`/`verified` advance it; a phone number change or removal always advances it. | §8.6.3 |
| Event cardinality | Exactly one generation increment and one event per actual qualifying transition; several qualifying changes in one `UPDATE` give one increment and one event; genuinely separate transitions in one transaction give separate events. | §8.6.3 |
| All earlier decisions | Unchanged (§2.1–§2.6). M-P1 remains approved in principle only; no implementation or execution. | — |
| **Approval (owner, 2026-12-21)** | The trust-transition rules, the `user_phone_session_generation_events` table and the trigger behaviour (one increment and one event per qualifying row update; cause by precedence; event-insert failure aborts the change) are **approved**. | §8.6.3, §8.6.4, §13 |
| **R25** | Kept **open**. No retention period or deletion policy is chosen in this document; the owner decides. | §8.12 |
| Pre-closure items | Direct-write rejection vs. trigger increments, deterministic trigger ordering and interactions, exactly-one confirmation, and tests for them. | §8.6.4, §8.13 |

### 2.6 R15 approval and correction (owner, 2026-12-21)

| # | Decision | Where |
|---|---|---|
| **R15** | Generation-based invalidation approved **in principle**, subject to the correction: every OTP challenge is bound to the global, business and user generations at issue; verification locks switch → business → user, re-reads and compares all three, rejects on any change (even after re-enabling), and creates the session from those same validated values in the same transaction. | §8.6.3 |
| **M-P1** | Extended schema approved **in principle only**; no authorization to implement or execute migrations. | §13 |
| **R18** | **Closed** by `users.phone_session_generation`, advanced by database trigger, so raw-SQL phone and `phone_country` changes are covered. | §8.6.3, §13 |
| O8, O9, O10 | Unchanged as recorded in §2.5. | — |

### 2.5 Final Phase A decisions (owner, 2026-12-21)

| # | Decision | Where |
|---|---|---|
| **M-P1** | Schema design approved **in principle** (`sign_in_method`, `transport`, the three reasons, the partial index). **Not** permission to write, run or deploy it. Before implementation: the complete migration, generated SQL, locking and table-size impact, preservation of existing rows and rollback analysis, for separate approval. R15 adds schema (§13). | §13 |
| **O8** | Encryption unavailable or no live phone channel: new phone sign-in unavailable; existing valid phone sessions stay valid; every other revocation condition still applies. | §8.6.1 |
| **O9** | **[Superseded 2026-12-22 by §2.13: the canonical web origin is `https://3asb.com`.]** Preferred canonical origin `https://workpulse.info`; `www.workpulse.info` → operator-managed redirect to the apex. No Nginx, DNS, certificate or Production change by this work; V1–V6 read-only verification first. | §8.5.1 |
| **O10** | The business must be active for phone sign-in eligibility (inactive → the same decoy). Existing phone sessions are refused and revoked when their business becomes inactive. | §5, §8.6.1, §8.6.3 |
| **R15** | Blocking correction: the 5-minute sweep is insufficient. Durable invalidation that relies on neither session use nor a sweep, survives restarts and many processes, is auditable, and cannot be escaped by concurrent sign-in / disable / re-enable. | §8.6.3 |

### 2.4 Option B final decisions and corrections (owner, 2026-12-21)

| # | Decision | Where |
|---|---|---|
| **O1** | Approved: idle expiry 30 days, sliding; absolute expiry 90 days. | §8.6 |
| **O2** | Correction: a phone-originated session ended because the phone changes, is removed or becomes ineligible must carry an **auditable termination reason**; never a silent end. A migration it needs is documented separately and not run without approval. | §8.6.1, §13 (M-P1) |
| **O3** | Approved: error code `auth.api_session_ended` and session realm `api_cookie`. | §8.4, §8.7 |
| **O4** | Correction: a deactivated business must not keep using its phone API sessions: immediate rejection and termination, not relying on `users.active` alone. | §8.6.1 |
| **O5** | Correction: switching the phone OTP feature off (globally or for a business) **invalidates** existing phone sessions; they can never become valid again when it is switched back on. Auditable; schema needs kept apart from existing behaviour. | §8.6.1, §13 (M-P1) |
| **O6** | **[Superseded in part 2026-12-22 by §2.13: the trusted origin is no longer tied to `APP_HOST`; strict exact matching stays.]** Approved, conditionally: strict trusted-origin matching on `APP_HOST`, once it is verified to be the canonical public origin and the production host topology is documented. No wildcards, no implicit subdomains. | §8.5.1 |
| Browser-only | Phone cookie authentication serves the 3asb browser application only: CSRF token, strict Origin, Fetch Metadata on every cookie write; no native-client exception. Mobile clients use the existing Bearer contract (`/phone_otp/tokens`). Bearer behaviour preserved. | §8.5 |
| Token separation | The `wpc_` credential is reviewed against the access/refresh lifecycle: no cross-transport use, independent validation and revocation, no regression of refresh rotation, replay protection, session limits or token clients. | §8.6.2 |

## 3. Scope boundary: API only

| Surface | Change |
|---|---|
| WorkPulse HTML sign-in (`devise_for :users` → `Users::SessionsController`, `POST /users/sign_in`, `POST /users/sign_in/identifier`, `GET /users/sign_in/password`, `GET /users/sign_in/welcome`, their views, `SignInIdentifier`, `SignInResolution`) | **None.** Password sign-in stays exactly as it is. No redirect into an OTP flow, no new link, no changed copy. |
| HTML authentication of every HTML page (Devise / Warden `:user` scope in the Rails session) | **None.** A phone sign-in never writes it (§8). |
| HTML activation, join, registration pages | None. |
| Password confirmation of sensitive actions | None. Phone sign-in accounts always have a password (pending accounts are ineligible, §5). |
| `POST /api/v1/auth/login`, `DELETE /api/v1/auth/logout`, `POST /api/v1/auth/tokens`, `password_login` policy, Deprecation / Sunset headers | None. |
| Email sign-in (`/api/v1/auth/email_otp…`, `Identity::EmailSignIn`) | None. Its sessions stay normal Devise sessions, and its challenges keep disclosing delivery progress (§10.3). |
| Google sign-in (`/api/v1/auth/google/…`) | None. Its sessions stay normal Devise sessions. |
| API phone sign-in | New (§4), with an API-only session realm (§8). |

## 4. API contract

All endpoints: `security: []` (except the CSRF and logout endpoints, which use the phone session), `x-contract: standard` (standard
envelope), JSON only, under `Api::V1::BaseController` (no HTML format, no view, no redirect). Every response is
`Cache-Control: no-store` and `Pragma: no-cache`. No response contains a code, a full phone number, or whether the
number has an account.

| Endpoint | operationId | Purpose |
|---|---|---|
| `POST /api/v1/auth/phone_otp` | `startPhoneOtpSignIn` | E.164 number → challenge (real or decoy, same answer) |
| `POST /api/v1/auth/phone_otp/resend` | `resendPhoneOtpSignInCode` | New code on the same challenge (cooldowns) |
| `POST /api/v1/auth/phone_otp/session` | `loginWithPhoneOtpSession` | Code → API-only browser session (§8), **not** a Devise session |
| `GET /api/v1/auth/phone_otp/csrf` | `getPhoneOtpSessionCsrfToken` | The phone session's CSRF token (§8.5) |
| `DELETE /api/v1/auth/phone_otp/session` | `logoutPhoneOtpSession` | Ends only the phone API session (§8.6, R5) |
| `POST /api/v1/auth/phone_otp/tokens` | `createApiTokensWithPhoneOtp` | Code → API tokens (as `/auth/tokens`) |

There is **no status endpoint** (Q3).

### 4.1 Start — `POST /api/v1/auth/phone_otp`

Request:

```json
{ "phone": "+201012345678", "channel": "whatsapp", "captcha_token": "…" }
```

| Field | Rule |
|---|---|
| `phone` | required; a complete E.164 number: `^\+[1-9][0-9]{6,14}$` after trimming surrounding whitespace only. No spaces, dashes, brackets, `00` prefix, national form or non-ASCII digits. |
| `channel` | optional (Q2); `whatsapp` or `sms`. Omitted → WhatsApp first with the existing SMS fallback. Anything else: `422 otp.invalid_channel`. |
| `captcha_token` | optional; only when a previous answer was `429 otp.captcha_required` (no provider is configured yet, so that answer is fail-closed). |

`202 Accepted` — the existing `OtpChallenge` body, identical in shape and visible limits for every well-formed number:

```json
{ "data": {
    "challenge_token": "<signed, purpose-scoped, 30 min>",
    "channel": "whatsapp",
    "delivery_channel": "whatsapp",
    "delivery_state": "queued",
    "destination_hint": "••••••78",
    "expires_at": "<last send + 5 min>",
    "resend_available_at": "<last send + 60 s>",
    "resends_remaining": 3 } }
```

`channel` and `delivery_channel` are the channel requested or preferred at start (account-independent), never the channel
actually used. `delivery_state` is always `queued` (§10.3).

Errors, all **independent of the number's account**:

| Status | `details[0].code` | When |
|---|---|---|
| 400 | (standard `bad_request`) | `phone` missing |
| 404 | (standard `not_found`) | phone sign-in is offered nowhere (§7.2) |
| 422 | `otp.invalid_destination` | not a complete E.164 number (checked before any lookup; one answer for every such input) |
| 422 | `otp.invalid_channel` | `channel` other than `whatsapp` / `sms` |
| 422 | `otp.channel_unavailable` | the channel cannot be used right now (breaker, budget) |
| 429 | `otp.captcha_required` / `rate_limited` | CAPTCHA thresholds, rate limits (§11); `Retry-After` |

### 4.2 Resend — `POST /api/v1/auth/phone_otp/resend`

Request: `{ "challenge_token": "…", "channel": "sms" }` (`channel` optional, Q2: `whatsapp` or `sms`; switching counts as a
resend, D8). `202` with the same `OtpChallenge` body (new `challenge_token`, masked fields recomputed from the new send).
Errors: `429 otp.cooldown` + `Retry-After`; `422 otp.resend_limit` (after 3); `otp.not_found` (bad token, unknown
challenge, or one that is no longer pending: superseded, locked, consumed, cancelled, or past its 30-minute lifetime);
`otp.invalid_channel`; `otp.channel_unavailable`; `404` as §4.1. Real and decoy challenges take the same path and give
the same answers.

### 4.3 Verify and start an API-only browser session — `POST /api/v1/auth/phone_otp/session`

Request: `{ "challenge_token": "…", "otp_code": "123456" }` (Arabic-Indic digits accepted, as every flow).
`200 OK`: `{ "data": { "user": <the /api/v1/auth/login user payload>, "csrf_token": "<phone-session CSRF token>" } }`
and the `Set-Cookie` of the phone API cookie (§8.5, §8.6). The session is an `ApiSession`. **No Devise `sign_in`**, no
Warden `:user` key in the Rails session, so no HTML view accepts it, and the Rails session CSRF token is **not**
rotated (HTML forms in other tabs stay valid). A phone cookie already present in the browser is revoked first
(`replaced_by_login`). Login CSRF [D-3]: the exact trusted `Origin` is **required** and Fetch Metadata is checked (§8.5);
otherwise `403` before the code is read, so no attempt is counted. The Rails session token and `GET /auth/csrf` are not
used. A client without `Origin` (native) uses §4.4 instead.

### 4.4 Verify and issue tokens — `POST /api/v1/auth/phone_otp/tokens`

Request: `{ "challenge_token": "…", "otp_code": "123456", "device": { "name": "…", "platform": "ios|android|web|other" } }`.
`201 Created`: the existing `Auth::TokenResponse` body (`access_token`, `access_token_expires_at`, `refresh_token`,
`refresh_token_expires_at`, `session: { id }`, `user`), through `ApiTokens::Issuer`. `404` also while API tokens are off.
Bearer tokens never authenticate HTML views (§8.1, F5).

### 4.5 Verify errors (both verify endpoints)

| Status | `details[0].code` | When |
|---|---|---|
| 422 | `otp.invalid` | wrong code; the code's own validity has passed; a decoy (never verifies); a challenge that is no longer pending (consumed, superseded, cancelled); a bound code whose generations moved (§8.6.3); an unbound code whose number has an eligible account by now (§5.1) |
| 422 | `business_rule_violation`, `auth.no_account` / `auth.account_inactive` / `auth.account_pending_activation` / `auth.account_unavailable` | **after a valid code only** (§2.12, §5.1): the outcome for the proven number, with `next_steps` as email sign-in (`Api::V1::Auth::AccountOutcomes`). No session, no token, no cookie, no `data`. The code is consumed. |
| 422 | `otp.locked` | 5 wrong attempts on this challenge |
| 422 | `otp.expired` | the 30-minute challenge lifetime is over (measured from the start, number-independent) |
| 422 | `otp.not_found` | bad or expired challenge token, a token of another flow, or no such challenge |
| 400 / 404 / 403 / 429 | as §4.1, §4.3 | |

~~Phone sign-in never answers an `auth.<outcome>`~~ — superseded 2026-12-22 (§2.12): after a valid code it answers
the four outcomes above, as email sign-in. Before a valid code nothing depends on an account (§6).

### 4.6 Purpose isolation

- Verification purpose: the existing `sign_in` (no migration). Email and phone sign-in challenges differ by channel kind.
- Challenge tokens use their own namespace: `ChallengeToken.generate(id, purpose: "phone_sign_in")`
  (`otp_challenge:phone_sign_in`), while the Verification purpose stays `sign_in`. An email sign-in token is refused by
  the phone endpoints and a phone token by the email endpoints (`otp.not_found`), with no change to email code.
  Activation, recovery, contact and registration tokens carry their own purposes and are refused the same way.
- At verify the proof must be a phone (`whatsapp`/`sms`) `sign_in` proof whose destination digest equals the account's
  current canonical phone (OTP principle 5).

## 5. Eligibility (decided at start, re-checked at verify)

**Definitions.**

- **Holds the number:** a user's stored `phone_number` is one of `PhoneNumber.stored_forms(input)` (E.164, `00…`, and
  the Egyptian national and bare-country forms) and `PhoneNumber.equivalent?(stored, input)` holds; for detecting
  co-holders (Q1) also a stored national form that `Destination.canonical(stored, business:)` resolves to the input
  (the national form Phonelib derives for the input's country, looked up among businesses whose `phone_country` is
  that country). `users.phone_number` is unique, so co-holders can only exist as different, equivalent forms.
- **Active account (Q1):** a `users` row with `active = true`, in any business (identifiers are global, D-1),
  **whatever** its password state (pending activation included), its phone trust state (`unverified` included), its
  business's `phone_sign_in` flag or its business's own `active` flag. Only a deactivated account (`active = false`)
  is not active.
- **Eligible account:** an active account that is `active_for_authentication?`, not `pending_activation?`, holds the
  number as `legacy`, `verified` or (since §2.12) `unverified` (`PhoneSignInAccounts::CONTACT_STATES`), whose business is **active** (`businesses.active`, O10) and has `phone_sign_in`
  effective (`Flags.enabled?`, D3), and whose stored number canonicalizes (`Destination.canonical`) to the input.

**Rule (since §2.12, 2026-12-22).** Every number that is deliverable now (country allowed on the chosen or fallback
channel) gets a **real** code; only a number no channel may deliver to gets a decoy. The code is **bound** (account,
business and the three generations, §8.6.3) when exactly one active account holds the number **and** that account is
eligible; otherwise it is **unbound** and can never sign anybody in: unknown number, any ineligible holder, **two or
more active holders of any kind** (Q1), flow off for the holder's business. The start answer never says which.
*Superseded:* "a real code only for exactly one eligible holder; a decoy for every other case".

**Lookup.** One query for every number: the candidate forms above, with each user's business loaded in the same query;
the rule is then evaluated in memory (§6.1). `AccountLookup.find` / `User.find_by_phone_login` are **not** used: they
prefer an exact stored form when several equivalent numbers exist, which would pick one account.

### 5.1 After a valid code (§2.12) [implemented on PR #299]

`Verification.consume!` first (single use whatever follows), then:

| Proof | Condition, decided on the proven number (`PhoneSignInAccounts.outcome_for`) | Answer |
|---|---|---|
| bound | generations moved since the start (§8.6.3) | `otp.invalid`, proof cancelled (unchanged) |
| bound | the account still holds the number, still eligible, no other active holder (§9) | session or tokens; `unverified` → `verified` in the same transaction |
| bound or unbound | no account holds the number | `auth.no_account` (join / create) |
| bound or unbound | one holder, deactivated | `auth.account_inactive` |
| bound or unbound | one active holder without a password | `auth.account_pending_activation` |
| bound or unbound | several active holders, or one not eligible (business inactive, flow off, …) | `auth.account_unavailable` (no account named) |
| unbound | exactly one eligible holder by now | `otp.invalid` (a new code will be bound) |

Observation: no **other** sign-in method checks the business's own `active` flag today (unchanged). Phone sign-in does
(O10): an inactive business's numbers get the decoy. The Q1 "active account" counting is unchanged — an account of an
inactive business still counts as a holder.

## 6. Decoy and anti-enumeration

| Observable | Real and decoy |
|---|---|
| Start status, body, headers | Identical: `202`, `OtpChallenge`, `no-store`. `destination_hint` is `••••••` + the last two digits, from the typed number for a decoy and the stored number for a real challenge (the same digits, since they are the same number). |
| Visible limits | Identical: same `resend_available_at`, `resends_remaining`, attempts, lock at 5, challenge lifetime. |
| Expiry shown | Account-independent: last send + 5 min (`Verification.undisclosed_expires_at`, the shortest phone validity). |
| Delivery progress | Never shown: `delivery_state` always `queued`, `delivery_channel` always the started channel (Q3). |
| Channel choice (Q2) | Account-independent: the requested channel (or WhatsApp) is echoed for real and decoy alike; a real code that has to go by the other channel (country rules, fallback) is not disclosed. |
| Wrong / expired / locked code | `otp.invalid` / `otp.invalid` / `otp.locked`. An expired code is answered as wrong and counted, as activation does (expired-code parity, PR #292). |
| Resend | Same path, same answers, same cooldowns. A decoy resend sends nothing. |
| Supersede | Account-independent supersede key `phone:<comparison_key>` for real and decoy (as activation). |
| (since §2.12) Who is real | Every deliverable number: bound (one eligible holder) and unbound (everyone else) codes are both **real and delivered**; decoys exist only for numbers no channel may deliver to. "Real and decoy" in this table therefore also reads "bound and unbound". |
| Writes | One `verification_challenges` row and one `DeliverCodeJob` enqueue for both (the job does nothing for a decoy: no adapter call, no `messaging_deliveries` row). |
| Rate limits, CAPTCHA | Keyed by IP and the typed number only, never by account. |
| Endpoint availability | Never depends on the number (§7.2). |
| Timing | Symmetric work (§6.1), statement parity in CI, equivalence-tested diagnostics (§15.3). |

### 6.1 Symmetric work at start

- The candidate query runs for every number and loads businesses in the same query, so the query count does not depend on
  whether any account matched.
- The rule (§5) runs over the candidates (zero or more) in memory.
- `Destination.canonical` (Phonelib) runs on the input for every number.
- `Verification.issue` performs the same insert and enqueue for real and decoy challenges.
- If statement parity or the diagnostics (§15.3) show a gap (for example from `start_channel` deliverability checks that
  only real challenges perform), the decoy path performs the same computation on the typed number and discards the
  result. Decided by measurement in Phase B, not assumed.

## 7. Feature flags (D3)

### 7.1 Per business

| Item | Value |
|---|---|
| Flow name | `phone_sign_in`, added to `OrganizationAccess::Identity::Flags::FLOWS` |
| Global switch | **Not** in `config/otp.yml` (R15): the global value is the durable database switch of §8.6.3 (`phone_sign_in_switch`, seeded **off**), changed only by an audited operator task. A missing or unreadable row is **not** "global off": it refuses phone sign-in and every phone session for **every** business, including those with an override on, because no global generation exists to compare with. `Flags.global(:phone_sign_in)` reads the row from the database on each use (never memoized); every other flow keeps its YAML default. |
| Per-business override | `Business#settings["otp_flows"]["phone_sign_in"]` = `true` / `false` / absent, written only by `Flags.set!` → `FlagChange` (row lock, audited; switching it off also advances the business's phone-session generation, §8.6.3) through `bin/rails "otp:flow[<business_id>,phone_sign_in,on|off]"`. `Business#otp_flow_overrides` and the rake task pick it up through `FLOWS`. |
| Effective for a business | `switched_on?` (D4: the global switch ON **and** the override not `false`) **and** `EncryptionReadiness.ready?` **and** a live **phone** channel (`Messaging.live?("whatsapp") || Messaging.live?("sms")`). A live email channel alone does not count. |
| Encryption guard | `Deployment::EncryptionReadinessGuard` reads YAML flows at boot, so it does **not** cover the database switch. Instead the switch-on task refuses unless `EncryptionReadiness.ready?`, and offering phone sign-in requires it anyway (O8). |
| `/api/v1/me` | `features.otp.phone_sign_in` appears for signed-in users (the schema is an open boolean map, so this is additive). |

### 7.2 Endpoint availability

**Four separate things; never one boolean.**

| Concept | Source | Question it answers |
|---|---|---|
| Global default | `phone_sign_in_switch.enabled` | What applies to a business without an override? |
| Effective enablement | global default ON and override not `false` (D4; `Flags.phone_sign_in_on?`) | May this business use phone sign-in **now**? |
| Global generation `G` | `phone_sign_in_switch.generation` | Was this challenge / session issued before the last global disable? |
| Business generation `B` | `businesses.phone_session_generation` | Was it issued before the business last lost the feature, its active state or its country? |

**Truth table (D4, owner decision 2026-12-24: the global switch is the master).**

| Global | Override | Effective | Why |
|---|---|---|---|
| OFF | unset (absent or JSON `null`) | OFF | global OFF |
| OFF | ON (`true`) | **OFF** | global OFF wins (D4; was ON before D4) |
| OFF | OFF | OFF | global OFF |
| ON | unset | ON | global |
| ON | ON (`true`) | ON | global |
| ON | OFF (`false` or any value other than `true` or unset) | OFF | the override keeps this business out |
| row missing / unreadable | any, **including ON** | refused | no `G` to compare; fail closed |

**Every transition.** A session or challenge survives only if **no** generation it holds advanced.

| Transition | Effective before → after | Advances | Old phone sessions |
|---|---|---|---|
| Global ON → OFF | every business: → OFF (D4) | `G` | all ended, override-ON businesses included |
| Global OFF → ON | unset or override ON: OFF → ON; override OFF: stays OFF | nothing | not revived (they hold an older `G`) |
| Override ON → OFF | global ON: ON → OFF; global OFF: stays OFF | `B` | ended |
| Override ON → unset | no change (both follow the switch) | `B` | ended; this ends more than needed, deliberately (the database rule predates D4) |
| Override unset → OFF | global ON: ON → OFF | `B` | ended |
| Override OFF → ON, unset → ON, OFF → unset | may turn on | nothing, or `B` (OFF → unset) | never revived |
| `settings` changed while unreadable to PostgreSQL | unknown | `B` | ended (SR-20) |

Every ON → OFF path advances `G` or `B`, so no OFF → ON path can revive anything.

**Operational consequence (SR-31, resolved by D4).** Turning the global switch off **is** the emergency stop for every
business: every phone session and challenge ends (`G` advances) and nobody can sign in by phone again, override ON
included, until the switch is turned on again. *Superseded:* before D4, override-ON businesses could sign in again at
once. While the global switch is already off, turning it off again changes nothing; to end all sessions then, enable and
disable it **in one transaction** (`G` advances, two events are written, and no other connection ever sees it on). The
operator task offers both operations by name.

Effective for a business (used by sign-in **and** by session validity, SR-1): the global switch's `enabled` **and** the
override not `false` (`true` or unset follow the switch; `false` or any other value keeps the business out). This is
application code only (`Flags.phone_sign_in_on?`); the database functions of M-P1 read the override only to decide
which change **revokes** sessions (`phone_session_business_cause`), never to grant one, so D4 needed no migration.

The endpoints answer `404 not_found` unless phone sign-in is **offered**: encryption ready, a live phone channel, and
the **global switch on** (D4; before D4 an override on for one business was enough). This is a property of the
deployment, never of the number typed. The tokens endpoint is also `404` while `ApiTokens.enabled?` is false. The
logout endpoint always answers (it only ends an existing session).

| Global | Overrides | Endpoints | Real codes |
|---|---|---|---|
| off (or row missing) | any, **including on** | 404 | none (D4) |
| on | business B off | answer | every business's eligible numbers except B's; B's numbers get decoys |
| on | none, or some on | answer | every eligible number |
| any | any, but encryption not ready or no live phone channel | 404 | none |

## 8. Session isolation: HTML views never accept a phone sign-in (Q5, Option B)

**Status:** Option B approved in principle by the owner (2026-12-21), subject to this section. Labels used below:
**[EXISTING]** = behaviour at `6f79bde6`, verified in the code cited; **[PROPOSED]** = new design for Phase B, needing
owner approval; **[DECIDED]** = owner decision.

### 8.1 Facts at `6f79bde6` [EXISTING]

| # | Fact | Evidence |
|---|---|---|
| F1 | HTML and API share **one** Rails session cookie (default cookie store; no `session_store` initializer). The Rails CSRF token lives in that session. | `config/initializers`; `GET /api/v1/auth/csrf` returns `form_authenticity_token` |
| F2 | Every HTML page authenticates through Devise / Warden's `:user` scope serialized in that session. Devise stores the account's `authenticatable_salt` with it, so a password change ends other Devise sessions. No `timeoutable`; Devise sessions have no server-side idle or absolute expiry. | `devise_for :users`; `config/initializers/devise.rb` (`timeout_in` commented out) |
| F3 | `/auth/login`, `/auth/email_otp/session`, `/auth/google/session` and API activation call Devise `sign_in`; their sessions are valid on HTML pages. `/auth/login` and `/auth/email_otp/session` rotate the Rails CSRF token. | `sessions_controller.rb:38`, `email_otps_controller.rb:74`, `google_sessions_controller.rb:30`, `activations_controller.rb:68` |
| F4 | 3asb Web is served on the **same origin** as WorkPulse and links to Rails HTML pages there. | 3asb-web FD-03 |
| F5 | Bearer tokens (`Authorization: Bearer wpa_…`) authenticate only in `Api::V1::BaseController#authenticate_api_token`, per request (`warden.set_user(…, store: false)`), and only when `ApiTokens.enabled?`. HTML controllers never run it. | `base_controller.rb:97-117` |
| F6 | `DELETE /api/v1/auth/logout` calls `sign_out(current_user)`, removing only the Devise `:user` key; `401` without a signed-in user. | `sessions_controller.rb:46-49` |
| F7 | `verify_browser_cookie_write` skips the CSRF check whenever `current_api_session` is present (today that means Bearer). For a cookie write it requires the Rails session token and `valid_request_origin?` from **browsers**; a write from a **native** cookie client without a token is accepted and logged (token design T6). | `base_controller.rb:55-95` |
| F8 | **Production disables Rails' origin check** (`forgery_protection_origin_check = false`, behind Thruster / Nginx), so `valid_request_origin?` accepts any origin there; only the token is checked. | `config/environments/production.rb:30` |
| F9 | `ApiTokens::Authenticator` accepts a session only while it is live (not revoked, before `idle_expires_at` and `absolute_expires_at`), the user is `active_for_authentication?`, `session.business_id == user.business_id` (otherwise an integrity refusal is reported), and the stored `credential_fingerprint` equals `HMAC(authenticatable_salt)`, so a password change or reset ends every token session. Idle expiry slides only on refresh. | `api_tokens/authenticator.rb`, `api_tokens.rb:37`, `refresher.rb:41,54` |
| F10 | `User` revokes every API session (audited, `Revoker.revoke_all!`) on deactivation (`deactivated`) and password change (`password_changed`); `DeleteUser` with `deleted`; administrators with `admin_revoked`; `DELETE /auth/tokens/current`, `/auth/sessions/:id` with `logout`; `DELETE /auth/sessions` with `logout_all`. A phone **number** change revokes **no** session; it cancels open challenges only (D16). | `user.rb:378-384`, `delete_user.rb:35`, `admin/api_sessions_controller.rb:13`, `auth/sessions_controller.rb`, `auth/tokens_controller.rb:59` |
| F11 | `ApiTokens::Issuer` writes the `api_session_created` audit entry; it enforces `MAX_LIVE_SESSIONS = 10` per user (oldest revoked as `session_limit`) and per-install replacement (`replaced_by_login`) with `update_all`, which are **not** individually audited. `api_sessions.revoked_reason` has a database CHECK constraint listing the nine reasons. | `issuer.rb`, `db/schema.rb` (`api_sessions_revoked_reason_check`) |
| F12 | `/api/v1/me` reports `session.realm` as `"token"` when an `ApiSession` authenticated the request, else `"cookie"`; OpenAPI enum `[cookie, token]`; 3asb's generated type is `"cookie" | "token"` and no 3asb code branches on it. | `me_serializer.rb:105`; 3asb `packages/api/src/schema.d.ts` |

### 8.2 Acceptance criteria (hard)

- **AC-ISO-1** A phone OTP sign-in never writes the Warden `:user` key or any credential an HTML page accepts. After it,
  on the same origin with the same cookies, every HTML page behaves as for a signed-out visitor (or as the separate HTML
  session, if one exists — AC-ISO-6).
- **AC-ISO-2** No request authenticated by the phone API session (or by phone-issued Bearer tokens) can write, replace or
  clear the Warden `:user` key. Only the explicit sign-in endpoints with their own proof (password, email code, Google,
  activation) and `/auth/logout` touch it, exactly as today.
- **AC-ISO-3** Devise, its initializer, `Users::SessionsController`, HTML routes, views and password behaviour are not
  modified.
- **AC-ISO-4** Bearer tokens, `/auth/login`, `/auth/logout`, `/auth/tokens…`, `/auth/csrf`, email OTP and Google behave
  exactly as today; their specs pass unchanged.
- **AC-ISO-5** Every write authenticated by the phone API cookie requires a valid phone-session CSRF token and a trusted
  origin, from browsers and non-browsers alike (§8.5).
- **AC-ISO-6** [DECIDED R1] An HTML session for account A and a phone API session for account B may coexist in one browser,
  fully isolated: HTML requests act as A only, API requests carrying the phone cookie act as B only, signing in or out of
  one never changes the other, and the React app always shows the identity the API reports (`/me`) with its realm.

### 8.3 Options (summary)

Option **B** (API-only cookie session) is approved in principle. A (tokens only in the browser) is the fallback; C (mark
the Devise session) and D (second Warden scope) are rejected because they need Devise / HTML changes and C fails open.

### 8.4 Credential sources and precedence [APPROVED D-1; not implemented]

Each API request has exactly one **credential source**, decided before any action runs, and recorded on the request
(`request.env["workpulse.credential_source"]`, values `bearer`, `phone_cookie`, `devise_cookie`, `none`):

| Order | Source | When | On an invalid credential |
|---|---|---|---|
| 1 | `bearer` | `Authorization: Bearer wpa_…` [EXISTING] | `401`, no fallback [EXISTING] |
| 2 | `phone_cookie` | the phone API cookie is present **and** the action is not in the fixed list of public actions below | `401` with `details[0].code = auth.api_session_ended` (new code), the cookie is cleared, **no fallback** to the Devise session in that request |
| 3 | `devise_cookie` | the Warden `:user` key [EXISTING] | as today |

Consequences:

- **Public authentication endpoints ignore the phone cookie.** `/auth/login`, `/auth/tokens`, `/auth/email_otp…`,
  `/auth/google/…`, `/auth/activation…`, `/auth/csrf`, registration: they skip authentication, so source 2 never applies
  and a stale phone cookie can never break them (AC-ISO-4).
- **`DELETE /api/v1/auth/logout` never uses the phone cookie.** The realm is not applied to `api/v1/sessions#destroy`
  (an exclusion kept in the realm authenticator, not a change to `SessionsController`). It ends only the Devise
  session, exactly as today, and answers `401` when there is none (R5, AC-ISO-4).
- With HTML session A and phone session B in one browser, authenticated API requests act as **B** (source 2 before 3).
  After B ends, the next API request acts as A with `realm: "cookie"`; the `401 auth.api_session_ended` in between
  tells the React app that its identity ended (§8.11).

**Isolation mechanism (SR-2). The phone realm never reads, sets or clears Warden, and never writes the Rails session.**

| Element | Rule |
|---|---|
| Identity | A request-local principal held by the API realm concern. For source `phone_cookie`, `Api::V1::BaseController` answers `current_user`, `user_signed_in?` and `authenticate_user!` from it; for every other source it calls `super` (today's code). `authenticate_user!` must be included: the legacy path calls Devise's `warden.authenticate!`, which looks at the HTML session (`error_handling.rb:59-64`). |
| No Warden | `warden.set_user`, `warden.authenticate`, `warden.logout`, Devise `sign_in` / `sign_out` are never called for this source, so no Warden or Devise hook can run. If API code calls `sign_in`, `sign_out`, `bypass_sign_in` or `reset_session` under this source, the realm raises before anything happens. |
| Session never committed | At the **entry of `process_action`**, before any callback, if the request is in the phone realm (§8.4.1), valid **or** invalid: `request.session_options[:skip] = true`. The session middleware then writes no session cookie (`rack-session` `commit_session?`, `abstract/id.rb:350-353`). It is set **first** and never unset, so an exception, `throw`, early render or `rescue_from` cannot undo it: there is nothing to restore. |
| Order | Whether a request is in the phone realm is decided at the entry of `process_action` from headers and the action name only (no database). The credential itself is resolved once, on first use, by whichever comes first: the prepended callback or any call to `current_user`. A subclass's own `prepend_before_action` runs **earlier** than the base one (`otp_responses.rb:19` is an existing case), so correctness must not depend on being first. |
| Inactive user | The cookie authenticator refuses it (same `active_for_authentication?` test as `authenticator.rb:19`). `ensure_active_user` is answered for this source with `401`, never with `sign_out`. |
| Request log | `Api::RequestContext#api_log_actor` reads Warden today (`request_context.rb:27`) and would log the **HTML** user for a phone request; it must use the credential source. |

**Why save-and-restore was withdrawn.** It could not work:

1. `CookieStore` rewrites the whole session cookie after **any** request that merely read the session
   (`cookie_store.rb`, `set_cookie`; `commit_session?` returns true when the session was loaded). `set_locale` reads
   `session[:locale]` (`application_controller.rb:29-30`). A slow phone API request started before an HTML logout would
   answer after it and put the **old** session cookie back, signing A in again. Restoring a snapshot does the same thing.
2. For an inactive user Devise's hook calls `warden.logout`, whose `before_logout` hook deletes the browser's
   remember-me cookie and saves the user record (`devise/hooks/activatable.rb`, `forgetable.rb`,
   `models/rememberable.rb:58-63`). A session snapshot covers neither.
3. The hook then does `throw :warden`, leaving the callback chain.

**Fixed list of public actions** (phone cookie ignored, session handled exactly as today): `sessions#create`,
`sessions#destroy`, `auth/tokens#create`, `auth/tokens#refresh`, `auth/email_otps#*`, `auth/google_sessions#*`,
`auth/google_tokens#*`, `auth/google_nonces#create` with `purpose=sign_in`, `auth/activations#*`, `auth/csrf_tokens#show`,
`registration_links#*`, `registration_requests#*`. The list is one constant in the realm concern; the controllers are not
edited. A spec compares it with the actions that really skip `authenticate_user!` (plus `sessions#destroy`) and fails on
any difference, so a new public action must be classified. An unlisted action is treated as authenticated (fail closed).
The phone OTP endpoints form a second fixed list: they authenticate as §8.6 describes and never commit the session.
`auth/google_nonces#create` with `purpose=link` reads `current_user` although it is public; it uses the normal precedence,
so the nonce belongs to the same identity that will complete the link (SR-27). With only an HTML session, nothing changes.

**Bearer requests are not changed**, including phone-issued Bearer tokens: they keep `warden.set_user(…, store: false)`.
What remains for requests outside the phone realm is stated in §8.4.4.

**Dependency:** "never commit" protects a **cookie** session store (F1). Moving to a server-side store requires repeating
this review.

### 8.4.1 Request lifecycle [APPROVED D-1, D-3; not implemented]

A request is in the **phone realm** when it goes to a phone OTP endpoint, or when it has no `Bearer wpa_…` header, carries
the phone cookie name and its action is not in the public list. Everything else is outside and runs today's code.

| # | Step | Phone realm | Outside |
|---|---|---|---|
| 1 | `Cookies`, session, `Flash`, `Warden::Manager` middleware on the way in | Create lazy objects only; nothing is read or decrypted. Devise registers no `on_request` hook. | same |
| 2 | Router | `/api/v1/…`; an unknown route never reaches a controller and never loads the session | same |
| 3 | `process_action` entry (realm concern, outside Rails' instrumentation, rescue and callbacks) | Decide realm; set `session_options[:skip] = true` | nothing |
| 4 | Prepended callbacks, in any order | Any use of `current_user` runs steps 5–6 first | today |
| 5 | **Origin and Fetch Metadata** (§8.5) from request headers only, before any database access | `403`, nothing read or written, phone cookie **not** cleared; or continue | — |
| 6 | Phone credential, **read only** | Name present twice → refused. Otherwise prefix, digest lookup, `transport = 'cookie'`, live, active user, same business, three generations, effectively on, fingerprint (§8.6.1). Refused → `401 auth.api_session_ended`, phone cookie cleared, chain halted | — |
| 7 | Phone CSRF token on writes (§8.5). Only then `last_used_at` and the sliding idle expiry are updated | `403` or continue | `verify_browser_cookie_write` |
| 8 | `ApplicationController` callbacks | `allow_browser`; `set_locale` and time zone from user B; `ensure_active_user` answered by the realm | today |
| 9 | Action, Pundit | `current_user` = B | today |
| 10 | Log entry | Actor from the credential source | Warden |
| 11 | Session middleware on the way out | `commit_csrf_token` may change the in-memory hash; `commit_session?` returns false: **no session `Set-Cookie`** | commits if the session was loaded |
| 12 | `Cookies` middleware on the way out | Writes only the phone cookie, if step 6, sign-in or phone logout set or cleared it | today |

`set_locale` may still read `session[:locale]` of A when B has no language preference. It affects language only.

### 8.4.2 Cookie reads and writes [APPROVED D-1; not implemented]

Names: `_work_pulse_session` (Rails session, default name), `remember_user_token` (Devise), phone cookie (§8.12.4).

| Request | Rails session read | Rails session written | Remember cookie | Phone cookie |
|---|---|---|---|---|
| Phone realm, authenticated | Possibly `locale` | **Never** | Never read or written | Read; not rewritten (sliding expiry is in the database) |
| Phone realm, refused | Possibly `locale` | **Never** | Never | Cleared |
| `POST /phone_otp`, `/resend`, `/tokens` | No (at most `locale`) | **Never** | Never | Ignored |
| `POST /phone_otp/session` | as above | **Never** | Never | Set; an earlier phone session in the browser is revoked |
| `DELETE /phone_otp/session` | No | **Never** | Never | Read, then cleared |
| Public list, Bearer, Devise-cookie API requests | Today | Today | Today | Ignored |
| HTML requests | Today | Today | Today | Received, never read |

### 8.4.3 Middleware and callbacks [EXISTING, by reading the installed gems]

| Component | Could it write the HTML session or sign in? | In the phone realm |
|---|---|---|
| `ActionDispatch::Session::CookieStore` | Yes: rewrites the cookie when the session was loaded | Stopped by `skip` (`rack-session` `abstract/id.rb:350-353`) |
| `ActionDispatch::Cookies` | Writes explicit cookies, and re-encodes old-format cookies it read | Re-encoding is also stopped by `skip` (`cookies.rb:437`); no app code writes the session cookie name |
| `Flash`, `commit_csrf_token` | Change the in-memory session | Never leaves the process |
| `Warden::Manager` | Catches `throw :warden`, calls Devise's failure app | Nothing in the realm throws it. If other code did, the failure app runs inside the session middleware in the same request, so `skip` still applies |
| `ShowExceptions` | Outside the session middleware | On an unrescued exception the session commit is never reached |
| Devise hooks | `activatable`, `forgetable`, `rememberable`, `csrf_cleaner` can log out, delete cookies or write the user | Only run from `set_user`, `authenticate` or `logout`, none of which is called. `timeoutable`, `trackable` and `lockable` are not enabled on `User` (`user.rb:4`) |
| Devise `rememberable` strategy | Can sign A in from the remember cookie | Runs only from `warden.authenticate` |
| Devise helpers `current_user`, `user_signed_in?`, `authenticate_user!`, `user_session` | Reach Warden | First three overridden; `user_session` is unused in `app/` and is forbidden by T89 |
| `ApplicationController#ensure_active_user` | `sign_out` | Overridden |

The concern must be included **after** `Api::ErrorHandling`, so that its `authenticate_user!` is found first.

### 8.4.4 Proof: a phone-realm response cannot restore an HTML session [by reading; not yet by test]

**Claim.** If a browser has signed out of HTML, no response to a phone-realm request changes that, whenever it was sent
and however late it arrives.

1. A browser changes a cookie only through `Set-Cookie` or page script. Both HTML credentials are `HttpOnly`, so script
   cannot set them. Only `Set-Cookie` for `_work_pulse_session` or `remember_user_token` matters.
2. `Set-Cookie` for the session comes only from the session commit (no code in `app/`, `lib/` or `config/` writes that
   name). The commit requires `skip` to be unset.
3. `skip` is set at step 3, before any code of the request can load the session. Nothing unsets it. Every exit after step 3
   (return, halt, rescue, `throw`, exception) passes the commit with `skip` set, or does not reach the commit.
4. Exits before step 3 have not loaded the session, so there is nothing to commit.
5. `Set-Cookie` for `remember_user_token` comes only from Devise's `rememberable`, reached only through Warden or
   `sign_in`. Neither is called.
6. So the response contains no `Set-Cookie` for either name, and the browser stays signed out. ∎

**What the proof does not cover (existing behaviour, SR-26).** A request **outside** the phone realm that is answered
after the logout can still restore the session, as today, because `set_locale` loads the session on almost every request:

- an API request using the HTML session (no phone cookie yet, or `realm: cookie`);
- an action of the public list, including `GET /auth/csrf`. The phone sign-in no longer uses it (D-3, SR-35);
- a Bearer request from a browser that also holds the HTML cookie;
- another HTML page request.

Phone sign-in does not create this weakness. Closing it for existing requests would change existing API behaviour and is a
separate owner decision.

### 8.4.5 Sequence [APPROVED D-1, D-3; not implemented]

```mermaid
sequenceDiagram
    autonumber
    participant B as Browser (HTML: A, phone: B)
    participant M as Cookies, Session, Warden middleware
    participant R as Phone realm (API only)
    participant D as Database
    participant H as HTML controllers (Devise)
    B->>M: API request (session cookie A + phone cookie B)
    M->>R: process_action
    R->>R: phone realm, so session skip = true
    R->>R: exact Origin (writes) and Fetch Metadata, else 403
    R->>D: digest, session, user, business, switch (plain reads)
    alt credential valid
        R->>R: phone CSRF token (writes), else 403
        R->>R: action runs with current_user = B
    else refused
        R->>R: 401, clear phone cookie, no fallback to A
    end
    Note over B,H: Meanwhile A signs out of HTML
    B->>H: DELETE /users/sign_out
    H-->>B: Set-Cookie session (signed out), remember cookie deleted
    R-->>M: response
    M->>M: commit_session? is false (skip)
    M-->>B: API response, no session or remember Set-Cookie
    Note over B: A stays signed out, B stays signed in
```

### 8.5 CSRF design (R2, blocking) [Origin rule APPROVED D-3; cookie APPROVED D-2; not implemented]

**Principle:** the CSRF requirement follows the credential source, never the presence of an `ApiSession`.

| Source | Reads (GET / HEAD) | Writes (anything else, by `request.method` as sent) |
|---|---|---|
| `bearer` | no CSRF [EXISTING] | **exempt** [EXISTING]: the `Authorization` header cannot be attached by another site (no CORS). The exemption applies **only** when source = `bearer`. |
| `phone_cookie` | Fetch Metadata check (below) | **always** a valid phone-session CSRF token **and** a trusted origin, for browsers and non-browser clients alike (no T6 native exemption: the phone cookie is for browsers; native clients use `/phone_otp/tokens`) |
| `devise_cookie` | unchanged [EXISTING] | unchanged [EXISTING] (F7: Rails session token + origin from browsers; native clients logged) |

`verify_browser_cookie_write`'s condition `current_api_session.nil? && user_signed_in?` is replaced by a decision on
the credential source, so a phone-cookie write can never inherit the Bearer exemption. For `devise_cookie` the
resulting behaviour is identical to today (spec-proved).

**Phone-session CSRF token.**

| Step | Design |
|---|---|
| Issuance | `csrf_token = HMAC-SHA256(key("phone-api-csrf/v1"), <phone cookie credential>)`, Base64url. Returned in the `POST /phone_otp/session` response body and by `GET /api/v1/auth/phone_otp/csrf` (phone cookie required, `no-store`). The key is derived from the application's secret like the other API token keys; nothing is stored. |
| Binding | It is valid only together with the phone cookie it was derived from: a new phone session has a new token; it does not depend on, and never changes, the Rails session CSRF token used by HTML forms (so a phone sign-in does not invalidate HTML forms open in other tabs; **no** `reset_csrf_token` at phone sign-in). |
| Transmission | Request header `X-CSRF-Token` (the header 3asb already sends); for a `phone_cookie` request it is validated against the phone token only. |
| Validation | Constant-time comparison (`secure_compare`) with the token derived from the cookie on this request. |
| Rotation | Per phone session: every phone sign-in (including one replacing an earlier phone session in the browser) yields a new cookie and a new token. |
| Revocation | Ending the phone session (logout, revocation, expiry, fingerprint change) invalidates the cookie, so its CSRF token is meaningless: the request answers `401 auth.api_session_ended` before CSRF matters. |
| Login CSRF [D-3] | `POST /phone_otp/session` (no phone session yet, so no phone token exists): the required exact `Origin` and Fetch Metadata below. **No** Rails session token, **no** `GET /auth/csrf`. The phone-session token stays mandatory on every write **after** sign-in. |

**Origin rule [APPROVED D-3].**

| Check | Rule |
|---|---|
| Trusted value | One configured string. In production exactly `https://3asb.com` (§2.13, §8.5.1; ~~`https://workpulse.info`~~, O9 superseded). In development and test one explicit configured value (HTTP is allowed only there). **Never** derived from `Host`, `X-Forwarded-Host`, `base_url` or any other part of the request, in any environment. |
| Comparison | Byte for byte with the `Origin` header. No parsing, lower-casing, trimming, list, wildcard or subdomain match. |
| Refused | Missing or empty; `null`; more than one value; a path, trailing slash, port or user part; another scheme, host or port, including `http://3asb.com`, `https://www.3asb.com` and the backend host `https://workpulse.info`. `Referer` is never a substitute. |
| Order | First check of the request, from headers only (§8.4.1 step 5): before the credential lookup, attempt count, session creation or revocation, `last_used_at`, audit entry or any cookie change. |
| Independence | Written explicitly; does not rely on Rails' origin check, which production disables (F8). |

**Where it applies.**

| Operation | `Origin` | Fetch Metadata | Phone CSRF token |
|---|---|---|---|
| `POST /phone_otp/session` (creates the cookie) | **Required** | Checked | None exists yet |
| `DELETE /phone_otp/session` | **Required** | Checked | Required when a phone cookie is present |
| Every other write (not `GET` / `HEAD`, by the method as sent) authenticated by the phone cookie, on every API controller | **Required** | Checked | Required |
| Reads authenticated by the phone cookie, `GET /phone_otp/csrf` | Checked if present; browsers normally omit it on same-origin reads | Checked | — |
| `POST /phone_otp`, `/resend`, `/tokens` | If present, must be the trusted value; may be **absent** | Checked if present | — |

The last row is not an exception to D-3: these endpoints neither read nor set the phone cookie. Mobile applications use them
and send no `Origin` (§2.4, "Browser-only"). A web page of another site always sends its own `Origin` on such a request and
is refused. `GET` / `HEAD` actions must stay free of state changes; `last_used_at` is not a business change and is updated
only after step 7.

**Layers and what each one does.**

| Layer | What it does | What it does **not** do |
|---|---|---|
| **`Origin`** (primary) | Browsers set it on every `POST`, `PUT`, `PATCH`, `DELETE`; page script cannot change it. Refuses other sites **and** subdomains | Stop script on `3asb.com` itself (R29) |
| **Fetch Metadata** (second) | Writes: `Sec-Fetch-Site`, when present, must be `same-origin`; `Sec-Fetch-Mode` must not be `navigate`. Reads: `cross-site` and `same-site` refused; `same-origin`, `none` or absent allowed | It can only **refuse**. A good value never replaces a missing or wrong `Origin` |
| **`SameSite=Strict`** (third) | The browser does not send the phone cookie with requests from other sites | Protect against subdomains: `www.3asb.com` is the *same site*, so the cookie rules alone would not stop it. Protect sign-in: no cookie exists yet |
| **Phone CSRF token** (fourth) | Proves that the caller could read a response of this origin for this session | Exist before sign-in |
| **CORS** | **Not a CSRF defence.** It decides whether another site may *read* a response. A simple cross-site `POST` is still delivered and executed | Must never be counted as protection. Adding CORS headers later must not change any rule above |

The layers are combined with AND. If two disagree (for example `Sec-Fetch-Site: same-origin` with a foreign `Origin`), the
request is refused.

**Phone cookie [APPROVED D-2].** Production name `__Host-wp_phone_session`; `Secure`, `Path=/`, **no `Domain`**,
`HttpOnly`, `SameSite=Strict`, no `Expires` / `Max-Age` (server limits of §8.6 apply). Development and test over plain HTTP:
`wp_phone_session`, never accepted in production. Requirements and why HTML ignores it: §8.12.4. The earlier
`__Secure-` / `Path=/api/` proposal is superseded.

**Failure behaviour (safe by default).**

| Case | Answer | Effect |
|---|---|---|
| Missing or invalid CSRF token on a `phone_cookie` write | the existing CSRF refusal (`render_csrf_refused`: `403 forbidden`, message `api.errors.csrf_refused`) | Before the action; nothing written; the session stays valid (the request was not proven to come from the user); log `api.phone_cookie_csrf_refused` with request id, controller, action, user id — no token, cookie or header values |
| Missing / untrusted `Origin`, or a refused Fetch Metadata value | `403` as above | Refused first, before any lookup or change; the phone cookie is not cleared; log `api.phone_cookie_origin_refused` without the header value |
| Phone cookie name present more than once in the `Cookie` header (SR-28) | `401 auth.api_session_ended` | cookie cleared; neither value is used |
| Phone cookie unknown, revoked, expired or fingerprint mismatch | `401 auth.api_session_ended` | cookie cleared; no fallback in that request |
| Bearer present and valid | Bearer wins; the phone cookie is ignored for that request | as today |

### 8.5.1 Canonical public origin (O6; §2.13)

**Owner decision 2026-12-22 (§2.13): the canonical web origin is `https://3asb.com`.** The earlier text below the line
is kept as history.

**Production as found by the readiness audit (2026-12-22, read-only):**

| Name | Serves | Role for phone sign-in |
|---|---|---|
| `https://3asb.com` | The 3asb web app (SPA) for every path; `/api/*` passed to Work Pulse | **The trusted origin** |
| `https://www.3asb.com` | `301` to `http://3asb.com/` (plain HTTP; to be fixed by the operator) | Refused |
| `https://workpulse.info` | Rails HTML and admin pages; `APP_HOST` (email links) | Refused for phone sign-in (backend host) |
| `https://www.workpulse.info` | The Rails app as well (`200`, no redirect) | Refused |

Stack (P0 operator evidence 2026-12-10): Docker Compose (`workpulse` project, web on loopback `:3000`) behind host Nginx
1.24 with Certbot; no Kamal proxy. The 3asb.com server block is managed on the host and is in neither repository.

**Rule [APPROVED D-3 and §2.13; implemented in `PhoneSignInOrigin`].**

0. **Production has one approved value: `https://3asb.com`**, written literally in `config/phone_sign_in.yml` (never read
   from the environment). Changing it needs an owner decision.
1. In production the value must be a plain `https` origin: lower-case DNS name with at least one dot, default port,
   nothing after the host; no wildcard, IP literal, user part, `localhost` or `example.com`. Otherwise phone sign-in is
   **not offered** (`404`) and an error is reported once at boot. Fail closed. ~~The canonical origin is exactly
   `https://<APP_HOST>`~~ (superseded by §2.13: `APP_HOST` is the backend host and is not used here).
2. The request's own `Host` / `base_url` is **never** used, in any environment.
3. Exactly one origin. `https://www.3asb.com`, `http://3asb.com` and `https://workpulse.info` are refused. `www` is to be
   redirected by the operator to `https://3asb.com` (no second trusted origin).

**Verification before any production deployment or activation (D-3 condition 7; operator, read-only):**

| # | Check | Expected | 2026-12-22 audit |
|---|---|---|---|
| V1 | `APP_HOST` inside the running web container (`printenv APP_HOST`) | `workpulse.info` (backend host; it no longer decides the phone origin) | not run |
| V2 | Which stack is live (`docker ps`, `systemctl status nginx`) | Compose behind host Nginx | Compose + host Nginx (2026-12-10) |
| V3 | Host Nginx effective config (`nginx -T`): the 3asb.com block passes `/api/` to Work Pulse and does not set or strip `Origin` / `Sec-Fetch-*`; `www` and HTTP redirects | as in the [operations note](../operations/canonical_origin_3asb.md) | not run |
| V4 | `curl -sI https://3asb.com/`, `https://www.3asb.com/`, `http://3asb.com/` | apex `200`; `www` and HTTP `301` to `https://3asb.com/…` | apex 200; `www` → **http**://3asb.com/ (fix) |
| V5 | TLS certificate names for 3asb.com and www.3asb.com (`openssl s_client -servername …`) | both names covered | not run for 3asb.com |
| V6 | `https://3asb.com/api/v1/me` is answered by Work Pulse (JSON `401` with `request_id` when signed out) | confirmed | confirmed |

V1–V6 status: partly recorded above; **not complete**. Production deployment and enablement stay blocked until done.

---

*History (superseded by §2.13; kept as written).*


**What the repository says [EXISTING, read-only inspection; not verified against the live servers]:**

| Source | Value |
|---|---|
| `config/deploy.yml` (Kamal) | `APP_HOST: workpulse.info`; `proxy: { ssl: true, host: workpulse.info }`; server `135.181.46.35` |
| `config/nginx/workpulse.conf` | `server_name workpulse.info www.workpulse.info;` proxies **both** names to the app on `127.0.0.1:3000` (Thruster); no `www` → apex redirect in the file (certbot adds the HTTPS server blocks on the host) |
| `docker-compose.yml` | `APP_HOST: ${APP_HOST:-example.com}` (from the server's `.env`; value not in the repository) |
| `config/environments/production.rb` | `assume_ssl`, `force_ssl`; `config.hosts` **commented out** (any `Host` header is accepted); `forgery_protection_origin_check = false` |
| `APP_HOST` today | feeds `action_mailer.default_url_options` → `PublicUrls` (activation and registration links) |

Two deployment descriptions exist (Kamal and Docker Compose + Nginx), and the Nginx file serves `www.workpulse.info`
as well, so the repository alone **does not establish** that `APP_HOST` is the one public origin browsers use.

**Rule [superseded by §2.13 on 2026-12-22].**

0. ~~**Production has one approved value: `https://workpulse.info`.**~~ Configuration that yields any other origin keeps phone
   sign-in switched off (fail closed). Changing the value needs an owner decision.
1. The canonical origin is exactly `https://<APP_HOST>` (default port). `APP_HOST` must be a lowercase host name:
   no scheme, port, path, wildcard (`*`), leading dot, IP literal, `localhost` or `example.com`. Otherwise phone
   sign-in is **not offered** in production (its endpoints answer `404`, existing behaviour of a disabled flow) and
   an error is reported once at boot. Fail closed.
2. The request's own `Host` / `base_url` is **never** used, in any environment (production has no `config.hosts` restriction, so
   it is attacker-controlled).
3. Exactly one origin. [DECIDED O9] The canonical origin is `https://workpulse.info`; `www.workpulse.info` is never
   trusted and is to be handled by an **operator-managed** `301` to the apex (Nginx is not changed by this work). No
   second trusted origin.

**Verification as first written (superseded by the table above):**

| # | Check | Expected |
|---|---|---|
| V1 | `APP_HOST` inside the running web container (`printenv APP_HOST`) | `workpulse.info` (or the decided name) |
| V2 | Which stack is live: Kamal proxy or Docker Compose behind host Nginx (`docker ps`, `systemctl status nginx`) | recorded |
| V3 | Host Nginx effective config (`nginx -T`, `server_name`, `return 301`) | the names served and redirected |
| V4 | `curl -sI https://workpulse.info/up` and `curl -sI https://www.workpulse.info/up` | apex `200`; `www` either `301` to the apex or recorded as serving the app |
| V5 | TLS certificate names (`openssl s_client -servername …`) | recorded |
| V6 | 3asb Web is served from the same canonical origin (FD-03) | confirmed |

The results are recorded in this document (§8.5.1 table) before **any** release of the plan's §4.1 sequence, including the
compatibility release, is deployed to Production. Until V1–V6 are done and `APP_HOST = workpulse.info` is confirmed, O6 stays
conditional and production deployment and enablement are blocked. V1–V6 status at the time: not run.

### 8.6 Session lifecycle [PROPOSED unless marked]

The phone API session **is an `ApiSession`** (F9–F11), so it inherits every existing control. The browser credential is
an `ApiAccessToken` row with its own prefix `wpc_`, `expires_at` = the session's absolute expiry, digest-only at rest
like every token. Transport separation and the effect on the token lifecycle: §8.6.2. Endings caused by the phone,
the business or the feature: §8.6.1 (they need migration M-P1, §13).

| Event | Behaviour |
|---|---|
| **Idle expiry** | [DECIDED O1] 30 days (T-1 value), **sliding on authenticated use** (the session's `idle_expires_at` is extended at most once a minute, together with the existing `last_used_at` touch), never beyond the absolute expiry. Today idle expiry slides only on refresh (F9); a cookie session has no refresh step, hence the sliding rule. |
| **Absolute expiry** | [DECIDED O1] 90 days from sign-in (T-1 value). |
| **Browser closed** | The cookie has no `Expires`, so it normally ends with the browser session (browsers restoring sessions may keep it; the server limits still apply). |
| **Logout** | [DECIDED R5] `DELETE /api/v1/auth/phone_otp/session` ends **only** the phone API session: `ApiTokens::Revoker.revoke!` (reason `logout`, audited), cookie cleared, `200 { "data": { "ended": "phone_api_session" } }` (explicit about what ended). Requires the phone cookie and CSRF (it is a write). Without a valid phone cookie: `200 { "data": { "ended": null } }` and the cookie is cleared. It never touches the Devise session. `/auth/logout` is unchanged and never ends the phone session (§8.4); the React app must not present it as ending both. |
| **Logout everywhere / other sessions** | [EXISTING] `GET /api/v1/auth/sessions` lists phone sessions (platform `web`); `DELETE /api/v1/auth/sessions/:id` and `DELETE /api/v1/auth/sessions` revoke them (audited). |
| **Administrator revocation** | [EXISTING] `admin/api_sessions#destroy` (`admin_revoked`, audited). |
| **Employee deactivation** | [EXISTING] all API sessions revoked (`deactivated`, audited); the authenticator also refuses inactive users. |
| **Password change or administrative password reset** | [EXISTING] all API sessions revoked (`password_changed`, audited), and the fingerprint (F9) no longer matches. Phone sessions end too, although no password was used to create them — consistent with every API session. |
| **Account deletion** | [EXISTING] `deleted`, audited. |
| **Phone number change, removal, or loss of eligibility** | [PROPOSED, O2] Revoked with reason `contact_changed`, audited — §8.6.1. |
| **Business access / tenant membership** | [EXISTING] An account belongs to one business (D-1). If `user.business_id` ever differs from the session's, the authenticator refuses it as an integrity failure (F9). Permission and branch-scope changes take effect on the next request (§8.8). |
| **Business deactivated** | [DECIDED O4/O10] Invalid at the moment the deactivation commits, by business generation (§8.6.3); recorded `business_deactivated`; permanent. |
| **Phone sign-in feature switched off** | [PROPOSED, O5, R15] Invalid **at the moment the switch commits**, by generation (§8.6.3); rows recorded `feature_disabled` in the same transaction; permanent. |
| **Encryption unavailable / no live phone channel** | [DECIDED O8] New sign-in unavailable; existing valid phone sessions stay valid; every other condition still applies. |
| **Multiple browsers / devices** | [EXISTING] Each phone sign-in creates its own `ApiSession`; at most 10 live API sessions per user of any kind (oldest revoked, `session_limit`, unaudited `update_all`). [PROPOSED] A new phone sign-in in a browser that already holds a phone cookie revokes that earlier session first with `replaced_by_login` through `Revoker.revoke!` (audited). |
| **Audit** | [EXISTING] `api_session_created` on creation (Issuer); `api_session_revoked` / `api_sessions_revoked_all` for explicit revocations; `session_limit` / per-install replacements and expiry are not individually audited. [PROPOSED] `api_session_created` metadata gains `method: "phone_otp"` and `realm: "api_cookie"` (no schema change). Sign-ins themselves stay unaudited (D-E). Expiry stays unaudited (existing; `ended_at` is derived from the row). Every **eligibility** ending (phone, business, feature) is an explicit revocation with its own reason on the session row **and** an audit entry (§8.6.1). |

### 8.6.1 Eligibility endings: phone, business, feature (O2, O4, O5) [PROPOSED]

**Which sessions.** "Phone-originated" = created by phone sign-in: the cookie session **and** sessions issued by
`/phone_otp/tokens`. Recognised by a column `api_sessions.sign_in_method = 'phone_otp'` (M-P1, §13); sessions of the
other methods keep `NULL` and are **not** affected by anything in this section (existing behaviour preserved).

**Triggers and reasons.**

| Trigger | Detected | Reason (new, M-P1) | Audit actor |
|---|---|---|---|
| `phone_number` changed or removed; trust state crosses trusted ↔ not trusted (§8.6.3 transition table; `legacy` ↔ `verified` is **not** a trigger) | user generation advanced by the `users` trigger (§8.6.3), any writer; sessions revoked by the same trigger | `contact_changed` | trigger: `revoked_by_id NULL`; the model path also writes the existing contact-change audit |
| The business's `phone_country` changes | business generation advanced by the `businesses` trigger; sessions revoked by it | `contact_changed` | business generation event `phone_country_changed` |
| Business deactivated (`businesses.active` true → false, by any writer) | **validity**: the business generation advances in the same statement (database trigger, §8.6.3), so the session is invalid when that commits; **record**: the rows are revoked by the same trigger | `business_deactivated` | no user actor in a trigger: `revoked_by_id NULL`; the audit record is the business-generation event (§8.6.3) |
| Feature switched off for a business (`FlagChange`, or any write that turns the override off) | validity: business generation advances (same trigger); record: `FlagChange` revokes the rows in its transaction | `feature_disabled` | the owner performing the change (`otp_flow_changed`, as today) |
| Feature switched off globally (`phone_sign_in_switch`, §8.6.3) | validity: global generation advances in the switch transaction; record: rows revoked in that transaction | `feature_disabled` | the switch event (operator, reason) |
| User deactivated, password changed or reset, deleted | [EXISTING] `deactivated`, `password_changed`, `deleted` | existing | existing |

**Revocation is permanent.** Every ending sets `revoked_at` / `revoked_reason` / `revoked_by_id`; the authenticator
requires `revoked_at IS NULL` (F9) and no code path clears it. Switching the feature back on, re-verifying the phone,
or reactivating the business therefore **never** revives a session: the employee signs in again.

**At-use check (both transports, phone-originated sessions only).** After the existing checks (F9), in this order:
switch row present → all three generations equal → business active → phone sign-in effectively on for the business
(§7.2; **not** "global switch on") → phone fingerprint. The generation check alone already refuses every session ended by
the business or the feature; the later checks are defence in depth. The first failure revokes the session with its reason (one guarded `UPDATE … WHERE revoked_at IS NULL`,
so concurrent requests write and audit it once) and answers `401 auth.api_session_ended`. Revocation and audit entry
are written in one transaction with `log_audit!`: if the audit entry cannot be written, nothing is committed, the
request is still refused, and the next use retries. Refusal never depends on the write succeeding.

**Phone-bound fingerprint (defence in depth only; validity rests on the user generation).** Phone-originated sessions store
`HMAC(key("api-token-fingerprint/phone-v1"), authenticatable_salt ‖ digest(canonical phone) ‖ trusted?)` instead of
the password fingerprint; the authenticator and refresher compare the variant matching `sign_in_method`. It still ends the
session on a password change (the salt is included).

**No sweep job.** With the `users` and `businesses` triggers every ending is recorded in the transaction that
causes it; the earlier sweep proposal is withdrawn.

**Encryption not ready or no live phone channel [DECIDED O8]:** new sign-in unavailable (§7.2); existing valid phone
sessions stay valid; every other condition of this section still applies.

### 8.6.3 Durable invalidation by generation (R15) [APPROVED IN PRINCIPLE, with the challenge-binding correction]

**Principle.** Three monotonically increasing counters ("generations") describe everything that can end phone
sign-in. A **challenge** records the three values that existed when it was issued; a **session** is created only
from a challenge whose three values are still current at verification, and records the same values; a request is
accepted only while the session's three values are still current. Ending is one committed write that advances a
counter. Nothing depends on a session being used, a challenge being touched, or a job running.

| Generation | Stored in | Advanced when (database trigger, any writer: application, console, raw SQL) |
|---|---|---|
| **global** `G` | `phone_sign_in_switch.generation` (one row) | the switch goes `enabled` true → false |
| **business** `B` | `businesses.phone_session_generation` | `active` true → false; the stored `otp_flows.phone_sign_in` override changes to anything other than `true` (true → false, true → absent, absent → false), or `settings` changes and PostgreSQL cannot read the new value (SR-20); `phone_country` changes |
| **user** `U` | `users.phone_session_generation` | `phone_number` changes (including removal); the phone trust state crosses between trusted and not trusted (table below) |

**User trust transitions** (trusted = `legacy`, `verified`; not trusted = `unverified`, `NULL`). Compared on
`OLD` → `NEW` of one row update:

| Phone number | Status before → after | Advances `U` | Event `cause` |
|---|---|---|---|
| unchanged | `legacy` → `verified` | **no** (trusted → trusted) | — |
| unchanged | `verified` → `legacy` | **no** (trusted → trusted) | — |
| unchanged | `legacy` / `verified` → `unverified` (or `NULL`) | yes | `phone_trust_lost` |
| unchanged | `unverified` (or `NULL`) → `legacy` / `verified` | yes | `phone_trust_gained` |
| unchanged | `unverified` ↔ `NULL` | no (not trusted → not trusted) | — |
| unchanged | unchanged | no | — |
| changed to another number (`IS DISTINCT FROM`, including `NULL` → a number) | any | yes | `phone_number_changed` |
| removed (a number → `NULL`) | any | yes | `phone_number_removed` |

When one update meets several rows of this table (typically a number change together with the model's trust reset to
`unverified` in the same `save`), `U` advances **once** and **one** event is written, with the cause chosen by
precedence `phone_number_removed` > `phone_number_changed` > `phone_trust_lost` > `phone_trust_gained`.

Values only ever increase. Re-enabling the feature, reactivating the business, restoring the old `phone_country` or
setting the old phone number back **never** restores an old value, so nothing issued before can match again.

**Binding.**

| Record | Fields | Rule |
|---|---|---|
| phone `sign_in` challenge (real, not decoy) | `feature_generation`, `business_generation`, `user_generation` | read in **one** statement at issue (switch row joined to the user and business rows), so the three values are a consistent snapshot; stored with the challenge |
| decoy challenge | all three `NULL` | a decoy can never verify (existing rule); wrong codes on decoys and real challenges run the same statements, T1 only (§15.3 parity) |
| phone-originated `api_sessions` row | `feature_generation`, `business_generation`, `user_generation` | **copied from the challenge**, never re-read separately |

Issuing a challenge takes no generation lock: a value that goes stale between the read and the insert can only make
the challenge fail later (fail closed).

**Where the logic lives (SR-23).** `Verification` is infrastructure and may not name `User`, `Business` or
`OrganizationAccess` (`spec/architecture/verification_boundary_spec.rb`). The phone sign-in service (Organization &
Access) therefore reads generations, takes the switch / business / user locks and compares. `Verification` only gains
neutral features: store three opaque integers at issue, return them in the `Proof`, cancel one verified proof with a
reason, and resend without scheduling a delivery.

**Same rows for the decision and the binding.** Eligibility (§5) and the three generations come from **one** statement.
Reading them separately could bind a newer generation to an older eligibility decision.

**Resend (SR-3).** Phone `sign_in` resend runs the same generation reads for real and decoy challenges (a decoy with
`NULL` ids). If a generation differs or the business is no longer effectively on, the row is updated exactly like a
normal resend, but its delivery state is stored as already failed, so the job sends nothing (`deliverable?` in
`deliver_code_job.rb` requires `queued`). Same answer, counters and cooldown; the stored state is never disclosed.

*Residual (SR-24):* a message already queued, being retried (10 s, 30 s) or falling back to SMS when the feature is
switched off can still arrive, because the job does not know generations. Its code cannot sign in.

**Verification: two transactions (SR-14, SR-18).** This is how the engine works today (`verification.rb:98-106`,
`email_sign_in.rb:42-58`); the earlier single-transaction text was wrong.

*T1 — the existing `Verification.verify`, unchanged:* locks the challenge only, counts the attempt, locks out at 5,
checks expiry, marks a correct code `verified`, **commits**. Wrong codes and decoys end here, so they run the same
statements; a decoy can never pass T1.

*T2 — only after a correct code; READ COMMITTED; lock order **switch → business → user → challenge**:*

1. Switch row `FOR SHARE`; missing → refuse.
2. Business (id from the proof) `FOR SHARE`.
3. User (id from the proof) `FOR UPDATE` — the lock `Issuer` takes again in the same transaction.
4. Challenge `FOR UPDATE` (inside `consume!` or the cancel); still `verified`, same subject and business as the proof.
5. Compare: effectively on (§7.2) and the three generations equal, using **only the rows just locked**, never earlier
   copies such as `user.business`.
6. Mismatch or any `NULL` → challenge `cancelled`, `cancel_reason = 'generation_changed'`, commit, `otp.invalid`.
7. Equal → `consume!`, then the remaining eligibility re-check (§9). Not eligible → proof stays consumed, `otp.invalid`.
8. Eligible → create the session with **the challenge's** generations, audit, COMMIT.

If T2 fails or the process stops between T1 and T2, no session exists, the attempt stays counted, and the code cannot be
used again (T1 requires `pending`); the person asks for a new code. T2 and the operator's disable set a short
`lock_timeout` (SR-32): a T2 waiting for a busy user row holds the switch `FOR SHARE` and would otherwise delay an
emergency disable without limit. On timeout nothing is issued. Locks must be taken with `Model.lock(…)`: Rails' query
cache is skipped for locked relations, but not for a hand-written `FOR SHARE` string (`query_cache.rb:266-268`).

**Disable and change operations.**

| Operation | Statement(s) | Lock taken | Trigger effect, same transaction |
|---|---|---|---|
| Global disable (operator task, `SET LOCAL workpulse.operator`, `workpulse.change_reason`) | `UPDATE phone_sign_in_switch SET enabled = false WHERE id = 1` | row `FOR UPDATE` (implicit) | `G := G + 1`; switch event row; live phone sessions revoked `feature_disabled` |
| Global re-enable | `UPDATE … SET enabled = true` | same | `G` unchanged (any attempt to change it is rejected); switch event row |
| Business deactivated | `UPDATE businesses SET active = false …` | business row | `B := B + 1`; business event `business_deactivated`; sessions revoked `business_deactivated` |
| Business override off (`FlagChange` or raw write to `settings`) | `UPDATE businesses SET settings = …` | business row | `B := B + 1` when the parsed override changes to anything other than `true` (unparseable JSON → treated as off); event `feature_disabled`; sessions revoked `feature_disabled`. `FlagChange` additionally writes `otp_flow_changed` with `log_audit!` (existing) |
| Business `phone_country` changed | `UPDATE businesses SET phone_country = …` | business row | `B := B + 1`; event `phone_country_changed`; sessions revoked `contact_changed` |
| User phone changed / removed / trust lost or gained | `UPDATE users SET phone_number = …` / `phone_number_status = …` | user row | `U := U + 1`; sessions of that user revoked `contact_changed`. Existing model callbacks (challenge cancellation, audit of the contact change) still run on the model path |

**Concurrency (separate database connections).**

| Race | Why no session escapes |
|---|---|
| Verification holds the switch `FOR SHARE`; global disable arrives | The disable's `UPDATE` waits. Verification commits a session with `G`; the disable then advances to `G+1` and its trigger revokes that session row. At request time `G ≠ G+1` → refused. |
| Global disable committed; verification starts | Step 1 waits for the disable, then reads `enabled = false` / `G+1` ≠ the challenge's `G` → challenge cancelled, no session. |
| Disable, then re-enable, then the old challenge is verified | (T2) Switch is enabled but at `G+1`; the challenge holds `G` → rejected (the core correction). |
| Business deactivated / override off / `phone_country` changed during verification | The business `UPDATE` conflicts with step 2's `FOR SHARE` → waits; outcomes as the two global rows above. |
| Phone changed during verification | The user `UPDATE` waits for step 3's lock; verification commits with `U`; the change then advances to `U+1` and revokes the new session. |
| Phone changed and changed back before verification | Two advances: `U+2` ≠ the challenge's `U` → rejected. |
| A code path that skips the locks | Stale generations are copied from the challenge into the session; the request-time comparison refuses it. Locks only make the answer honest at commit time; **correctness rests on the comparisons**. |
| Deadlocks | Phone sign-in always locks switch → business → user → challenge. Disable operations lock a single row and then (in their trigger) session rows, ordered by `id`. Other `api_sessions` writers (`Issuer` session limit for other methods, `Refresher`) can lock overlapping session rows in another order; PostgreSQL detects it and aborts one transaction, which then rolls back completely (an operator retries a disable; a sign-in answers an error). No partial state. |
| Many processes, restarts | All state is in the database and read under locks or in the authentication query. No process caches a generation. |

**Request-time validity (every phone-originated request, both transports; corrected by SR-1, SR-4).** Plain reads
(**no** `FOR SHARE` / `FOR UPDATE`: a refresh holding a session row lock must never wait for the switch, or it would
deadlock with a disable): `effectively_on(business, switch) AND session.feature_generation = switch.generation AND
session.business_generation = business.phone_session_generation AND session.user_generation =
user.phone_session_generation`. A refresh that commits under the old generation while a disable waits for its row is
revoked by that disable (the `revoked_at IS NULL` condition is re-evaluated on the new row version under READ
COMMITTED) and refused at the next request in any case.

**Isolation level.** Rails' default READ COMMITTED is assumed. Locking reads return the newest committed row
version, so step 6 compares against the latest generations. The services must not raise the isolation level (under
REPEATABLE READ those locking reads raise serialization failures). Any `NULL` on a phone session, a missing switch row or a query error → refused
(`401 auth.api_session_ended`; a database error → 5xx, never acceptance).

**Failure handling.**

| Failure | Result |
|---|---|
| Any statement of a disable / change transaction fails (trigger, event insert, session revocation) | The whole transaction rolls back: no generation advance, no event, no revocation. The change itself did not happen either, so state stays consistent; the operator or caller sees the error. |
| T2 fails after the code check | T2 rolls back: no session. T1 is already committed, so the attempt stays counted and the challenge stays `verified`; it cannot be verified again and expires. |
| Generation state missing (switch row absent) or unreadable | Phone sign-in not offered; every verification and every phone session refused, for override-ON businesses too. |
| A real phone challenge or session with a `NULL` generation | Impossible by CHECK; if met anyway, refused. |
| Settings JSON unparseable in the trigger | Treated as override off: `B` advances (can only end sessions). |

**Duplicate increments.** The triggers are `BEFORE UPDATE … FOR EACH ROW` and fire only on a **transition** (old
value ≠ new value, or enabled true → false), so one logical update — one Rails `save`, which is one `UPDATE`
statement — advances a generation at most once, even when it changes several watched columns (e.g. phone number and
its status together; the trust reset happens in the same `save`). An additional `UPDATE` in the same transaction that
does not transition again (the `Business` `after_save` settings write, a second save with the same values) does not
advance it. A transaction that really transitions twice (off → on → off, or phone A → B → A) advances twice and writes
two events. **This is acceptable and intended:** generations are compared only for equality; extra advances can only
invalidate more (fail closed), never revive; a `bigint` cannot be exhausted in practice. Every advance writes its own
event row, so the audit trail matches the advances one-to-one.

**Audit.** Global: `phone_sign_in_switch_events` (append-only), with operator and reason from `SET LOCAL`
settings, or `direct_sql` / `not given` when absent — a raw-SQL change is still recorded. Business:
`phone_session_generation_events` (append-only, one row per advance). User: `user_phone_session_generation_events`
(append-only, one row per advance, no phone values; R20 closed), in addition to the revoked session rows
(`contact_changed`) and the existing contact-change audit on the model path.

**Increment / event reconciliation (users and businesses).** The `BEFORE UPDATE … FOR EACH ROW` trigger computes the
transition from `OLD` and `NEW` once and sets `NEW.phone_session_generation := OLD.phone_session_generation + 1` at
most once, however many qualifying changes the update contains. The `AFTER UPDATE … FOR EACH ROW` trigger writes the
event **only when** `NEW.phone_session_generation = OLD.phone_session_generation + 1`, with `generation_before =
OLD`, `generation_after = NEW`, so increments and events are one-to-one by construction. Because the event is keyed on
the before/after pair, a second `UPDATE` in the same transaction that does not transition again sees no advance and
writes nothing; a second `UPDATE` that genuinely transitions again advances again and writes its own event (e.g. phone
A → B → A in one transaction: two increments, two events). Statement-level triggers are not used (they would lose the
per-row pairing).

**Event insert failure.** The event insert runs inside the triggering statement. If it fails (constraint, permission,
lock timeout), the statement raises, the generation advance and the session revocations of that statement are undone
with it, and the surrounding transaction is rolled back by the caller (Rails re-raises; a raw SQL session must
`ROLLBACK`). The triggering change itself is therefore never committed without its event.

**Removed from earlier proposals:** `flows.phone_sign_in` in `config/otp.yml`; the sweep as a validity mechanism; the
phone fingerprint as the primary contact-change mechanism (kept only as defence in depth); sessions recording
generations read at session creation instead of those bound to the challenge.

### 8.6.4 Trigger contract: direct writes, ordering, exactly one [PROPOSED]

**Existing triggers at `6f79bde6` [EXISTING].** `db/schema.rb` defines 31 triggers, all `BEFORE … FOR EACH ROW` on
inventory, audit and warehouse tables. **None** exists on `users`, `businesses`, `api_sessions` or
`verification_challenges`, and no foreign key references `users.phone_number`, `users.phone_number_status`,
`businesses.active`, `businesses.settings` or `businesses.phone_country` with `ON UPDATE` actions. The phone triggers
are therefore the only triggers on these tables today; the rules below keep them correct when others are added.

**1. Direct generation writes are rejected; trigger increments are allowed.** One `BEFORE UPDATE … FOR EACH ROW`
function per table both guards and increments, in this order inside the function:

1. **Guard first, on the incoming row:** `IF NEW.phone_session_generation IS DISTINCT FROM
   OLD.phone_session_generation THEN RAISE EXCEPTION … USING ERRCODE = 'check_violation'`. At this point `NEW` holds
   only what the statement (or an earlier trigger) wrote, so any attempt to set the column — raising it, lowering it,
   or setting it to `NULL` — is refused, alone or combined with other changes (the whole statement fails).
2. **Then increment:** if the row update qualifies (§8.6.3 tables), `NEW.phone_session_generation :=
   OLD.phone_session_generation + 1`.

The increment is the trigger's own assignment **after** its guard, so it cannot trip the guard, and no other session,
role or statement can produce that assignment. Writing the **same** value (`SET phone_session_generation =
phone_session_generation`) is not a change and is a no-op.

| Path | Rule |
|---|---|
| `INSERT` (users, businesses) | `BEFORE INSERT` guard: `NEW.phone_session_generation` must be `1` (the default Rails also sends); otherwise `RAISE`. |
| Switch row | `BEFORE UPDATE` guard: `NEW.generation` (and `changed_at`) must equal the old values, then `+1` on enabled true → false. `INSERT`: generation must **not** be supplied; the trigger sets it one above the highest generation in `api_sessions`, `verification_challenges` and the switch events (SR-5), and the row must start disabled. `DELETE` refused. Absent row (schema-loaded databases) = off. |
| Event tables | `BEFORE UPDATE OR DELETE` → existing `audit_append_only_guard()` (append-only). `BEFORE INSERT` → refused unless `pg_trigger_depth() >= 2`. This stops direct and accidental inserts; it is **not** proof against a hostile role with `INSERT` and `TEMP` (SR-6, R26). CHECK `generation_after = generation_before + 1`. `TRUNCATE` is not trigger-guarded, like every existing append-only table (R26). |
| Sessions and challenges | `sign_in_method`, `transport` and the three generations immutable after insert (trigger, SR-7). |
| Application | `attr_readonly :phone_session_generation` on `User` and `Business` (defence in depth; Rails only writes dirty attributes, so a stale in-memory value is never written back). After a save that advanced it, the in-memory value is stale and must be re-read if needed. |

**Out of reach of triggers (stated, not hidden):** a role that owns the table or is a superuser can `ALTER TABLE …
DISABLE TRIGGER` or `SET session_replication_role = replica` (which skips ordinary triggers). The guarantee is
therefore "against every writer **without** table-owner or superuser rights". The application role separation of the
database-roles design (DB-1…DB-10, P0 pack not yet run) is what removes those rights from the application; until it is
deployed, Production's application role may hold them (risk R26).

**2. Deterministic ordering.** PostgreSQL fires triggers of the same timing and event on a table in **alphabetical
order of trigger name**; each `BEFORE ROW` trigger sees `NEW` as left by the previous one; `AFTER ROW` triggers see the
final row.

| Table | Trigger (name) | Timing | Position |
|---|---|---|---|
| `users` | `zz_users_phone_session_before` | `BEFORE INSERT OR UPDATE`, row | **last** `BEFORE` trigger (prefix `zz_`) |
| `users` | `zz_users_phone_session_after` | `AFTER UPDATE`, row, `WHEN (NEW.phone_session_generation <> OLD.phone_session_generation)` | last `AFTER` trigger |
| `businesses` | `zz_businesses_phone_session_before` | `BEFORE INSERT OR UPDATE`, row | last `BEFORE` |
| `businesses` | `zz_businesses_phone_session_after` | `AFTER UPDATE`, row, same `WHEN` | last `AFTER` |
| `phone_sign_in_switch` | `zz_phone_sign_in_switch_before` / `zz_phone_sign_in_switch_after` | `BEFORE INSERT OR UPDATE OR DELETE` / `AFTER INSERT OR UPDATE` | only triggers on the table |
| `api_sessions`, `verification_challenges` | `zz_api_sessions_phone_binding_immutable`, `zz_verification_challenges_phone_binding_immutable` | `BEFORE UPDATE`, row | only triggers on the tables |
| event tables | `*_append_only`, `*_insert_guard` | `BEFORE UPDATE OR DELETE` / `BEFORE INSERT` | only triggers on the tables |

Exact SQL: [`phone_otp_migration_proposal.md`](phone_otp_migration_proposal.md) §3. Dumping: the existing
`config/initializers/schema_dumper_database_guards.rb` already appends every user-defined function and trigger to
`db/schema.rb` (SR-8); `spec/models/durable_audit_database_guards_spec.rb`, which pins the exact trigger list, is
updated in Phase B.

Consequences and contract:

- Running **last** among `BEFORE` triggers, the generation trigger evaluates the **final** values of the watched
  columns, including changes another `BEFORE` trigger may make in future (e.g. a normalization trigger on
  `phone_number`). It still guards the generation column against a value written by an earlier trigger (an earlier
  trigger writing it is refused like any direct write).
- The triggers are **not** column-restricted (`UPDATE OF …` is not used): a column-specific trigger fires only when the
  column is named in the statement's `SET` list, not when another trigger changes it. Every row update therefore runs
  the comparison; updates that change no watched column do nothing further (cost: a few comparisons; `settings` JSON is
  parsed only when `settings` changed).
- Contract for future work: no trigger on `users`, `businesses` or `phone_sign_in_switch` may be named to sort after
  the `zz_` phone triggers, and no `BEFORE` trigger may write `phone_session_generation`. A catalog spec (T66) reads
  `pg_trigger` and fails otherwise.
- The `AFTER` record trigger recomputes the cause from `OLD` and `NEW` with **the same** SQL function the `BEFORE`
  trigger used (`phone_session_user_transition(OLD, NEW)` / `phone_session_business_transition(OLD, NEW)`), so the
  cause written always matches the increment.
- **No re-entry:** the record triggers write only `api_sessions` and the event tables, which have no triggers that
  update `users`, `businesses` or the switch, and no `ON UPDATE CASCADE` reaches them. A trigger never fires itself.

**Interactions with existing application behaviour [EXISTING callbacks, unchanged].**

| Existing behaviour | Interaction |
|---|---|
| `User#reset_changed_contact_trust` (`before_save`) sets `phone_number_status` / `phone_number_verified_at` when the number changes | Same `UPDATE` as the number change → one increment, one event (`phone_number_changed` by precedence). |
| `User` contact-change callbacks cancel open challenges (`invalidate_verification_challenges`) | Independent; a cancelled challenge cannot verify anyway; the generation comparison covers writers that skip the model. |
| `User#revoke_api_sessions_on_account_change` (`after_save`, `deactivated` / `password_changed`, `revoke_all!` on `revoked_at IS NULL`) | Runs **after** the `UPDATE`: in a save that changes the phone **and** deactivates, the trigger has already revoked the phone sessions (`contact_changed`); the callback then revokes the remaining sessions (`deactivated`). No row is revoked twice; reasons are deterministic. |
| `DeleteUser` (revokes, then `destroy`) | `DELETE` fires no update trigger; events of the user stay (no foreign key, R25 open). |
| `Business#merge_settings_onto_stored` (`before_update`) and `#finish_workflow_settings_write` (`after_save`) | The merged `settings` are what the `UPDATE` writes, so the trigger sees the final override. A follow-up `UPDATE` that leaves the override unchanged does not transition → no second increment or event. |
| `FlagChange` (`Business.lock`, save, `log_audit!` `otp_flow_changed`) | The trigger advances and records inside the same transaction; `otp_flow_changed` stays the owner-attributed audit entry. |

**3. Exactly one increment and one event per qualifying row update — confirmation.**

| Property | Why it holds |
|---|---|
| One trigger invocation per row per statement | PostgreSQL fires a `FOR EACH ROW` trigger once for each row the statement updates; a row is updated at most once per statement (also with `UPDATE … FROM` joins matching it several times, and with `INSERT … ON CONFLICT DO UPDATE`). |
| One increment per invocation | The function assigns `OLD + 1` at most once, after evaluating **all** watched columns together (number, status; or active, override, `phone_country`). Several qualifying changes → still one assignment. |
| One event per increment | The `AFTER` trigger runs only `WHEN (NEW.gen <> OLD.gen)` and inserts exactly one row; the CHECK `generation_after = generation_before + 1` makes a second or skipped value impossible. |
| No hidden second update | No re-entry (above); later application `UPDATE`s in the same transaction count only if they transition again (genuine separate transitions → separate events, as decided). |
| Multi-row statements | `UPDATE users SET phone_number_status = 'unverified' WHERE business_id = …` → one increment and one event **per qualifying row**. |

### 8.6.2 Credential separation and the token lifecycle

| Guarantee | How |
|---|---|
| A `wpc_` cookie value cannot authenticate as a Bearer token | (1) the Bearer authenticator accepts only `wpa_` [EXISTING]; (2) cookie credentials are digested with a **separate key** (`api-cookie-digest/v1`), so even a `wpc_` string sent to the Bearer lookup computes a digest no row has; (3) [M-P1] `api_sessions.transport = 'cookie'` is refused by the Bearer authenticator. |
| A Bearer token cannot authenticate as the phone cookie | The cookie authenticator accepts only `wpc_`, digests with the cookie key and requires `transport = 'cookie'`; a `wpa_` value in the cookie finds nothing. |
| Independent validation | Two authenticators sharing only the session checks (live, active user, business integrity, fingerprint, §8.6.1); different prefix, digest key, transport and expiry handling. |
| Independent revocation | Each phone sign-in is its own `ApiSession`; `revoke!` ends exactly one. Existing user-wide revocations (`logout_all`, `deactivated`, `password_changed`, `deleted`, `admin_revoked` per session) apply to both transports, as for every API session today. |
| Refresh rotation and replay protection unchanged | A cookie session has **no** refresh token (no `wpr_` row; issued by a separate cookie issuer, not `TokenPair`), so the `Refresher`, its 10-second grace payload and the reuse detection never see it. `wpr_` handling is not changed. Phone-issued Bearer sessions use the existing `TokenPair` / `Refresher` unchanged, plus the fingerprint variant (§8.6.1). |
| Idle expiry | Slides on use for cookie sessions only; Bearer sessions keep sliding on refresh only [EXISTING]. |
| Session limit | [EXISTING] `MAX_LIVE_SESSIONS = 10` counts every live session of the user, cookie sessions included; an 11th sign-in of any kind revokes the oldest (`session_limit`). Kept: the limit bounds a user's sessions regardless of transport (risk R14). |
| Per-install replacement | Cookie sessions have no install id, so they never replace, and are never replaced by, a mobile install session. |
| Retention | [EXISTING] `ApiTokenRetentionJob` deletes access-token rows one day after `expires_at` (for `wpc_`: the absolute expiry) and sessions one year after they ended; audit entries are kept. |
| Existing token clients | `wpa_` / `wpr_` formats, TTLs, responses and the `/auth/tokens…` endpoints are unchanged. With M-P1, existing rows default to `transport = 'bearer'`, `sign_in_method = NULL`, so they validate exactly as today. |

### 8.7 `session.realm` (R4) [PROPOSED]

| Value | When | Status |
|---|---|---|
| `cookie` | Devise session (HTML login, `/auth/login`, email, Google, activation) | [EXISTING] unchanged |
| `token` | Bearer access token (any `/…/tokens` sign-in) | [EXISTING] unchanged |
| `api_cookie` | the phone API cookie session; `api_session_id` is set | [PROPOSED] new enum value |

Compatibility: the value is decided by the credential source, not by `@api_session` alone, so Bearer requests keep
`token`. Adding an enum value is a contract change: OpenAPI `enum: [cookie, token, api_cookie]` and the generated
3asb type. 3asb has no code branching on `realm` today; any other client (the existing mobile app) that validates the
enum strictly must accept the new value. The value is only ever returned once phone sign-in is offered (§7.2), so the
backend can ship first and clients update before the flag is enabled.

### 8.8 Tenant and authorization isolation

| Concern | How |
|---|---|
| Employee and business context | The phone cookie resolves to one `ApiSession` → its `user`; `current_user` is that user and `current_business` is `current_user.business` [EXISTING `BaseController#current_business`]. The session's `business_id` must equal the user's (F9). Nothing in the request (parameters, headers, subdomain) can select another user or business. |
| Authorization | Unchanged: every action goes through Pundit and the existing policies with `current_user` [EXISTING `Api::AuthorizationEnforcement` fails closed when an action skips it]. Permission Roles, data scope (`EmployeeScope`, `BranchScope`) and owner rules apply exactly as for Bearer and Devise sessions. |
| Another employee's or business's data | Records are loaded through policy scopes and `business_id`-scoped queries as today; the phone session adds no path that bypasses them. A forged or swapped cookie value resolves to nothing (digest lookup) or to its own owner only. |
| Permission or membership change | Policies read the current roles on every request, so a removed permission or branch scope applies on the next request without ending the session. Deactivation and deletion end it (§8.6). |
| HTML session in the same browser | Never consulted when the source is `phone_cookie` (§8.4), so A's permissions never leak into B's API requests and vice versa. |

### 8.9 Authentication compatibility matrix

| Method | Credential | CSRF on writes | Logout | Authenticates HTML views |
|---|---|---|---|---|
| WorkPulse HTML password sign-in (`/users/sign_in`) | Devise session (Warden `:user` key in the Rails session cookie, `Path=/`) | Rails session token (Rails' own check on HTML forms) | HTML sign-out; `/auth/logout` | **Yes** [EXISTING] |
| Password API login (`POST /auth/login`, deprecated) | Devise session | Rails session token + origin from browsers; native clients logged (F7) | `DELETE /auth/logout` | **Yes** [EXISTING] |
| Email OTP (`/auth/email_otp/session`) | Devise session | as password API login | `DELETE /auth/logout` | **Yes** [EXISTING, unchanged by instruction] |
| Google Sign-In (`/auth/google/session`) | Devise session | as password API login | `DELETE /auth/logout` | **Yes** [EXISTING, unchanged by instruction] |
| Bearer tokens (`/auth/tokens`, `/auth/email_otp/tokens`, `/auth/google/tokens`, `/auth/phone_otp/tokens`) | `Authorization: Bearer wpa_…` (`ApiSession`) | Exempt (header-borne) | `DELETE /auth/tokens/current`, `/auth/sessions…` | **No** [EXISTING]; phone-issued tokens are additionally phone-bound [PROPOSED] |
| **Phone OTP cookie session** (`/auth/phone_otp/session`) [PROPOSED] | `ApiSession` via the `wpc_` cookie (`__Host-`, `Secure`, `HttpOnly`, `SameSite=Strict`, `Path=/`) | **Always** phone-session token + trusted origin + Fetch Metadata | `DELETE /auth/phone_otp/session` only (`/auth/logout` does not end it) | **No** (AC-ISO-1) |

### 8.10 Switch dependency (R6) [DECIDED]

The phone cookie session depends on phone sign-in being offered (the `phone_sign_in` flag globally or for at least one
business, encryption ready, a live phone channel; §7.2) — **not** on `ApiTokens.enabled?`. `/phone_otp/tokens` still
also needs `ApiTokens.enabled?`. When the feature is switched off, existing phone sessions are revoked (O5, §8.6.1).

### 8.11 React (3asb) obligations (R1)

Documented for the 3asb team; nothing changes in React in this phase.

- Show the identity `/me` reports, with its realm (`api_cookie` → "signed in with phone"); never infer identity from
  the HTML session or from earlier state.
- On `401 auth.api_session_ended`, drop all cached data of that identity and read `/me` again; if `/me` now answers a
  `cookie` session (an HTML session in the same browser), present it as a **different** sign-in, never as a continuation.
- Phone sign-out calls `DELETE /api/v1/auth/phone_otp/session` and reports only the phone session as ended; it never
  calls `/auth/logout` on the user's behalf.
- Send `X-CSRF-Token` with the phone-session token (from the sign-in response or `GET /auth/phone_otp/csrf`) on every
  write while the realm is `api_cookie`.
- For phone sign-in itself, send no Rails session token and do not call `/auth/csrf` (D-3); the browser adds `Origin`.
- Links to Rails HTML pages open the HTML session's own state (often the password sign-in page) — R7.

**Update 2026-12-22 (realm header; 3asb implementation).** Since the realm header follow-up (plan §0, "Behaviour of the
compatibility release"), a client that sends `X-WorkPulse-Auth-Realm` is never answered as the HTML user, so the
second half of the `api_session_ended` rule ("if `/me` now answers a `cookie` session …") cannot happen for it. The rule
becomes: keep the realm, drop the cached data, show sign-in. 3asb Web (`feature/phone-otp-sign-in`, FD-46) implements:

| Moment | Client action |
|---|---|
| Phone start, resend, session | No `X-CSRF-Token`, no `/auth/csrf`, no realm header |
| `POST phone_otp/session` → 200 | Then `enterPhone()` (stored as `api_cookie`; held in memory if storage refuses the write), adopt the `csrf_token` of the answer, read `/me` with the header |
| Any later request | Header on every request; writes carry the phone token (`GET phone_otp/csrf` when none is held) |
| `401 auth.api_session_ended` | Realm **kept**; cached data dropped; sign-in screen |
| Phone sign-out | `DELETE phone_otp/session` with the phone token, never `/auth/logout`; then `leave()` |
| Password, email-code, Google or activation sign-in | `leave()` before reading `/me` |
| Wrong code, decoy, `403`, `404` | Realm not entered |
| `404` on start (not offered) | The password step, same for every number |

### 8.12 Remaining risks

| # | Risk | Status / mitigation |
|---|---|---|
| R2 | CSRF exemption inherited by cookie writes | **Resolved in design** (§8.5): source-based decision; spec-proved. |
| R3 | `Api::V1::BaseController` changes affect every API request | Credential-source refactor must leave `bearer` and `devise_cookie` behaviour byte-identical; full API request-spec regression (focused first; full suite with approval). |
| R7 | 3asb links to Rails HTML pages show HTML state | Intended (Q5); 3asb UX decision. |
| R8 | Email and Google sessions remain HTML-valid; phone sessions do not | Documented asymmetry; aligning is a separate decision. |
| R9 | `Path=/api/` relies on the API being under `/api/` on the shared origin | **Closed:** `Path=/` (D-2); isolation never relied on the path. |
| R10 | The repository serves `www.workpulse.info` as well as the apex and has two deployment descriptions | Phone writes from `www` are refused (fail closed). Verification V1–V6 (§8.5.1) before any production deployment (D-3); recommended `www` → apex redirect (operator, separate approval). |
| R11 | Origin required on writes: very old browsers that omit `Origin` on same-origin fetch writes would be refused | `allow_browser versions: :modern` already refuses outdated browsers [EXISTING]. |
| R12 | O2/O4/O5 need migration M-P1 | Phase B cannot ship eligibility endings without it; M-P1 needs its own approval and a production migration (never run by this work). |
| R14 | Cookie sessions count toward the 10-session limit | A browser sign-in can end the oldest mobile session (audited only as `session_limit`, existing behaviour). |
| R15 | Global switch off/on within one sweep interval | **Resolved in design** (§8.6.3): generation-based validity; no reliance on use or sweep. |
| R17 | Database triggers on `businesses`, `users` (central tables) and the switch | Trigger logic minimal and fail-closed; dumped automatically by the existing initializer (SR-8); trigger-level specs; locking analysed in the M-P1 proposal §7. |
| R18 | Phone changed and changed back by direct SQL | **Closed** (owner decision): `users.phone_session_generation` advanced by trigger; tests T52, T54. |
| R20 | User generation advances had no event table | **Closed**: `user_phone_session_generation_events`, append-only, no phone values. |
| R25 | Append-only user events vs. account deletion and retention | **Open — owner decision; nothing selected.** Options in §8.12.1. |
| R26 | Table owners and superusers can disable triggers (`DISABLE TRIGGER`, `session_replication_role = replica`, `TRUNCATE`, `DROP`) | **Open.** Required privileges in §8.12.2; depends on the database-roles design (DB-1…DB-10, P0 pack not run). Until then the guarantee holds only against writers without owner/superuser rights. |
| R27 | Future triggers on `users` / `businesses` / the switch / sessions / challenges could sort after the `zz_` phone triggers or write the generation | **Open.** Rule and enforcement in §8.12.3. |
| R28 | "My devices" endpoints answer `404` while API tokens are off; a cookie user then cannot list or revoke other sessions (SR-13) | Documented; phone logout always works; unchanged per AC-ISO-4. |
| R29 | Script injected into any same-origin WorkPulse page can use the phone cookie and read the phone CSRF token (SR-12) | Inherent to same-origin; same exposure as the Devise session today; mitigated by existing output encoding / CSP practice. |
| R30 | Real verifications can wait on business / user row locks that decoys never wait for (SR-14) | **Closed in design:** those locks are taken only after a correct code, which reveals the account anyway. Wrong codes and decoys run T1 only. |
| R21 | Triggers on `users` and `businesses` run on every update of those tables | Transition checks are cheap comparisons; JSON parse only when `settings` changes; measured in the M-P1 package. |
| R22 | Deadlock between a global disable's bulk revocation and other `api_sessions` writers | Detected by PostgreSQL; full rollback; operator retries. Revocations ordered by `id` to reduce it. |
| R23 | Phone T2 locks user then challenge; email T2 locks challenge then user | Different challenge rows (one per flow), so no shared pair and no cycle; T1 and resend lock only the challenge; covered by concurrency specs. |
| R24 | A failed verification transaction also rolls back that request's attempt count | **Withdrawn: not true.** Attempts commit in T1 before the generation check (SR-18). |
| R19 | The global switch moves from YAML to the database (differs from the other flows) | Deliberate (R15); documented in §7.1; the operator task is the only writer. |
| R31 | A code rollback can delete a business's explicit OFF from `otp_flows` (SR-21) | **Closed in design** (D-5): no rollback below the compatibility release; global switch off before any rollback; compare overrides before enabling again; proposal §8. |
| R32 | A subdomain could plant its own phone cookie (SR-28) | **Closed in design** (D-2, `__Host-`), §8.12.4. |
| R34 | API and HTML requests outside the phone realm can restore an HTML session after logout (SR-26) | Existing behaviour; not created by phone sign-in; a fix changes existing API behaviour and needs its own decision. |
| R35 | After a code rollback, a browser with an HTML session and a phone cookie acts as the HTML user (SR-33) | **Closed in design** (D-5): the compatibility release refuses the phone cookie (plan §4.1). |
| R33 | A second active holder added **after** sign-in does not end the session | By design: Q1 is an eligibility rule at start and verify; none of the approved endings covers it. |
| R16 | At-use checks add reads per phone-session request | Corrected (SR-15): Bearer requests of other methods unchanged; phone-originated requests may add one statement (switch row); business row is needed anyway. T47. |
| R13 | Mixed identities in one browser can confuse people despite §8.11 | Owner-accepted (R1); React obligations and E2E checks. |

### 8.12.1 R25 — retention of user generation events (OPEN; nothing selected)

**Risk.** Rows remain after an account is deleted. They hold an internal user id, two generations, a cause and a count: no
contact data, but still data about a person who may ask for deletion.

| Option | Security and audit effect | Operational effect |
|---|---|---|
| A. Keep | Full evidence; append-only stays intact | Grows by one row per phone change; a privacy statement must cover it |
| B. Delete some time after account deletion (period **not** proposed; the owner would set it) | Removes evidence by design; needs a privileged path around the append-only trigger, itself a target | A scheduled job, a dedicated role, its own tests |
| C. Replace `user_id` on account deletion | Keeps counts and causes, loses the link to the person | Needs an `UPDATE` exception to append-only |

**Recommendation (not approved):** A until the platform audit retention policy (platform decision D-2, not the cookie decision) is decided, because B and C weaken
append-only protection for little privacy gain.

### 8.12.2 R26 — database privileges (OPEN; not implemented)

**Risk.** `docker-compose.yml` makes the runtime role the cluster's bootstrap superuser and owner of every table
(`database-roles-least-privilege.md` §1.1; not checked on the live server). Whoever holds that credential, or an SQL
injection using it, can disable triggers, lower a generation and delete events. The trigger guarantees then hold only
against application code and accidents.

| Option | Security effect | Operational effect |
|---|---|---|
| A. Accept until the database-roles programme (DB-1…DB-10) is done | Guarantees stay as stated above | None |
| B. Complete the programme before enabling phone sign-in | Triggers bind the runtime role; events can still be forged by a role with `INSERT` and `TEMP` | Maintenance window, rehearsal, credential change |
| C. B plus hardened event tables | Runtime cannot forge, change or delete events | As B, plus the conditions below |

**Conditions for C, including three found in this review:**

- runtime role: not a superuser, owns nothing, no `TRUNCATE` / `TRIGGER` / `REFERENCES`, no `CREATE` on `public`, no right
  to set `session_replication_role`; migrations only through `wp_migrator`;
- record functions `SECURITY DEFINER` with `SET search_path = public, pg_temp`, and **`REVOKE EXECUTE … FROM PUBLIC`**:
  otherwise the runtime role could attach such a function to its own temporary table and make it write false events or
  revoke sessions with the owner's rights. The function should also check `TG_TABLE_SCHEMA` and `TG_TABLE_NAME`;
- runtime has `SELECT` only on the three event tables;
- `SELECT … FOR SHARE` on the switch needs `UPDATE` on at least one column. Grant `UPDATE (id)` only (the trigger refuses
  any change of `id`), so the web role can lock the row but not turn the switch on; `UPDATE (enabled)` goes to the
  operator role;
- `db/schema.rb` does not carry grants or ownership, so they need their own check.

**Recommendation (not approved):** B before Production enablement, C with the event tables. If A is chosen, record it as
an accepted risk.

### 8.12.3 R27 — future triggers (OPEN)

**Risk.** A later trigger that fires after the `zz_` triggers and changes a phone, status, `settings`, `active` or country
would change the final row **without** advancing the generation: old sessions would survive.

**Rule (proposed):** (1) on `users`, `businesses`, `phone_sign_in_switch`, `api_sessions` and `verification_challenges` no
trigger name may sort at or after `zz_`, except the M-P1 ones; (2) nothing else writes generations, binding columns or
event tables; (3) a `BEFORE` trigger that normalizes a watched column must sort before `zz_`.

| Option | Security effect | Operational effect |
|---|---|---|
| A. Written rule and code review | Depends on people noticing | None |
| B. A plus catalog specs (T66, T68) in CI | A violating migration cannot merge; triggers created by hand in Production are not seen | Small |
| C. B plus a read-only catalog check after each Production migration | Also finds hand-made triggers | One operator step per migration |
| D. A database event trigger that refuses such DDL | Strongest | Needs superuser to install; can block legitimate maintenance |

**Recommendation (not approved):** B now, C as part of the `bin/migrate` procedure.

### 8.12.4 Cookie prefix [DECIDED D-2: `__Host-`; SR-28]

**Risk.** Anything able to set cookies on a `workpulse.info` subdomain can plant `__Secure-wp_phone_session` with
`Domain=workpulse.info`. The victim's React app then acts as the **attacker's** account (session fixation). `HttpOnly`,
`SameSite`, the Origin check and the CSRF token do not prevent it: the victim's own page sends the planted cookie. The
attacker gains no access to the victim's account; the harm is data entered into the wrong account.

| | `__Secure-`, `Path=/api/` (superseded) | `__Host-`, `Path=/` (**approved**) |
|---|---|---|
| Browser enforces `Secure` | Yes | Yes |
| Browser refuses a `Domain` attribute | **No** | **Yes** |
| Subdomain can plant it | Yes | No |
| `www` receives it | No (host-only as we set it) | No |
| Sent to HTML pages, assets, files | No | Yes, about 100 bytes a request |
| Page script can read it | No | No |
| XSS on the same origin can use it (R29) | Yes | Yes |
| HTML signed in by it | No | No |

**Why HTML ignores it although the browser sends it.** `Path` never was the guarantee. The guarantee is that no HTML code
path looks for it:

1. HTML identity comes from Warden, which has three inputs here: the user key inside `_work_pulse_session`; the signed
   `remember_user_token`; and the typed login and password. Rails looks cookies up **by exact name**, and Rack does not
   decode names (`rack` `utils.rb:328-336`), so no other name can stand in for these.
2. No Warden strategy is added in `config/initializers/devise.rb`.
3. Only the realm concern knows the phone cookie name, and only `Api::V1::BaseController` includes it. HTML controllers
   inherit `ApplicationController`, which does not.
4. The value is useless elsewhere: a random `wpc_` token is neither an encrypted session nor a signed remember token, so
   placing it under those names yields a signed-out visitor.
5. T3, T100 and T101 check this on every HTML route and statically.

**Requirements (mandatory):**

- Production name `__Host-wp_phone_session`; attributes `Secure`, `Path=/`, **no `Domain`**, `HttpOnly`,
  `SameSite=Strict`, no `Expires` / `Max-Age`.
- Development and test over plain HTTP: `wp_phone_session`. Production never accepts that name.
- **Clearing must send the same `Path=/` and `Secure`.** A clearing header without `Secure` breaks the prefix rule, so the
  browser ignores it and the cookie stays. Rails sends only the attributes passed to `cookies.delete`.
- The name present twice → refused, neither value used.
- The `Cookie` header is never logged by the application or Nginx.
- `Path=/` changes no other rule: CSRF, Origin and public-action rules stay as in §8.4–§8.5.

**Decision (owner, 2026-12-21): `__Host-` with `Path=/`.** It closes a real attack and gives up only a path limit that
was never a security boundary. Residual: script on `workpulse.info` itself (R29).

### 8.12.5 Login CSRF for phone endpoints [DECIDED D-3: option B; SR-35]

**Risk (of the superseded text).** Phone sign-in copied the email rule: the browser first calls `GET /auth/csrf`, whose answer always
rewrites the HTML session cookie. If A signs out of HTML while that call is running, A can be signed in again (§8.4.4).

| Option | Security effect | Operational effect |
|---|---|---|
| A. Keep the Rails session token plus the Origin checks (superseded) | Same strength; leaves the race in the phone flow | Same client code as email sign-in |
| **B (approved).** Phone sign-in endpoints rely on the **required exact Origin** and Fetch Metadata only | Another site or subdomain sends its own `Origin` and gets `403`; a missing `Origin` gets `403`. No session is needed, so the race disappears from the phone flow | React does not call `/auth/csrf` for phone sign-in. After sign-in, the phone CSRF token stays mandatory |

**Decision (owner, 2026-12-21): B**, with the seven conditions of §2.11. The full rule is in §8.5. It depends entirely on the
canonical origin, so V1–V6 must be complete before any production deployment or activation.

### 8.13 Acceptance tests (Phase C)

**T1–T104 are planned only. None has been written or run.**

`spec/requests/phone_otp_session_isolation_spec.rb` (request specs with a cookie jar; browser headers set explicitly):

| # | Case | Expected |
|---|---|---|
| T1 | HTML password sign-in as A, then phone sign-in as B in the same cookie jar | Rails session still holds A's Warden key (unchanged); `GET /api/v1/me` → B, `realm: "api_cookie"`; `GET` of HTML pages → A's pages (A's identity), never B |
| T2 | Phone sign-in as B with no HTML session | Every HTML route (route sweep over `GET` HTML routes) → redirect to the password sign-in page; no Warden key in the session |
| T3 | Phone cookie sent to HTML paths (`Path=/`, so browsers do send it) | Still signed out on HTML (HTML never reads it) |
| T4 | Route sweep: every API route with source `phone_cookie` | No `Set-Cookie` for the Rails session or `remember_user_token` on any response, success or error; Warden is never called (spy) |
| T5 | Phone-cookie write with a valid phone CSRF token and trusted `Origin` | Succeeds |
| T6 | Phone-cookie write without `X-CSRF-Token` / with a wrong one / with the Rails session token instead | `403 csrf_refused`; nothing written; session still valid |
| T7 | Phone-cookie write, `POST /phone_otp/session` and `DELETE /phone_otp/session`, each with `Origin` missing / empty / `null` / two values / trailing slash / upper case / `http://` / other port / `https://www.…` / `https://evil.example`; trusted `Origin` with `Sec-Fetch-Site: cross-site` or `same-site`, or `Sec-Fetch-Mode: navigate`; foreign `Origin` with `Sec-Fetch-Site: same-origin`; foreign `Origin` with CORS headers configured | `403` every time; **no** query on session or challenge tables, no attempt counted, `last_used_at` unchanged, no cookie set or cleared, no audit row |
| T8 | Phone-cookie write from a non-browser client (no `Origin`, no `Sec-Fetch-*`) | `403` (no T6 native exemption) |
| T9 | Phone-cookie read with `Sec-Fetch-Site: cross-site` | refused; with `same-origin` / absent → allowed |
| T10 | Phone CSRF token of session B1 used with the cookie of session B2 | `403` |
| T11 | Phone sign-in does not rotate the Rails session CSRF token | an HTML form token issued before the phone sign-in is still accepted by the HTML form post |
| T12 | Bearer request that also carries a phone cookie and a Devise cookie | authenticated by Bearer; CSRF exempt; `realm: "token"` (unchanged) |
| T13 | `wpc_` value sent as `Authorization: Bearer`; `wpa_` value placed in the phone cookie | both `401` |
| T14 | Existing Bearer suite (`token_authentication_spec`, `token_refresh_concurrency_spec`, `token_remediation_spec`) | unchanged, green |
| T15 | Devise cookie writes from browsers and native clients | behaviour identical to today (`csrf_token_spec`, `cookie_csrf_spec`, sessions specs) |
| T16 | Email OTP and Google sign-in with a stale/invalid phone cookie present | sign-in succeeds exactly as today; Devise session created; phone cookie ignored |
| T17 | `/auth/login`, `/auth/csrf`, activation, registration with a phone cookie present | unchanged answers |
| T18 | `DELETE /auth/phone_otp/session` with A (HTML) + B (phone) | B revoked (`logout`, audited), cookie cleared, body `ended: "phone_api_session"`; A's HTML session intact; next `/me` → A with `realm: "cookie"` |
| T19 | `DELETE /auth/logout` with A + B | A ended exactly as today; B still valid (`/me` → B, `api_cookie`) |
| T20 | `DELETE /auth/logout` with only B | `401` as today for a request without a Devise session; B still valid |
| T21 | Idle expiry (travel past `idle_expires_at` without use), sliding on use, absolute expiry | `401 auth.api_session_ended`, cookie cleared; use within the idle window extends it, never past absolute |
| T22 | Revocation: admin revoke, `DELETE /auth/sessions/:id`, `DELETE /auth/sessions`, deactivation, password change, password reset by an administrator, deletion | next phone-cookie request `401`; audit entries as §8.6 |
| T23 | Phone number changed, removed, reset to `unverified` (through the model and through `update_columns`); `legacy` → `verified` and `verified` → `legacy`; `phone_country` change that alters canonicalization | phone cookie and phone-issued Bearer sessions revoked `contact_changed` by the `users` / `businesses` trigger in the same transaction, for the model path and the column write alike; trusted → trusted ends nothing (T60); sessions of other methods untouched |
| T24 | New phone sign-in in a browser with an existing phone cookie | old session revoked `replaced_by_login` (audited); new cookie and new CSRF token |
| T25 | Eleventh live API session for one user | oldest revoked `session_limit` [EXISTING behaviour] |
| T26 | Cross-business: phone session of business X user requests records of business Y (ids in paths and parameters, list endpoints) | `404` / filtered exactly as for Bearer and Devise sessions; no Y data |
| T27 | Cross-employee: phone session of a staff member reads another employee's data without the permission | refused by the existing policies |
| T28 | Permission removed while the phone session is live | next request refused for that action; session stays valid |
| T29 | Session whose `business_id` differs from the user's | `401`, integrity refusal reported |
| T30 | Unknown phone cookie value on an authenticated API route | `401 auth.api_session_ended`, cookie cleared, no fallback to the Devise session in the same request |
| T31 | Feature switched off for the business through `FlagChange` | every live phone session of that business revoked `feature_disabled` in the same transaction, audited with the owner; other businesses and other methods untouched |
| T31a | Feature switched off globally; one session used, one unused; feature switched on again | both invalid at the disable commit and recorded `feature_disabled` in that transaction; after re-enabling **both stay invalid** (§8.6.3, T37) |
| T31b | Business deactivated (`update_column(:active, false)`) | invalid at commit (trigger), rows recorded `business_deactivated`, generation event written; reactivating revives nothing |
| T31c | Audit entry cannot be written during an at-use revocation | request refused `401`; revocation not committed; retried on next use; never accepted |
| T32 | `/me` for each source | `cookie`, `token`, `api_cookie` as §8.7 |
| T50 | Challenge issued, then global disable, then re-enable, then the correct code is verified | `otp.invalid`; challenge `cancelled` / `generation_changed`; no session; a new challenge after re-enable works |
| T51 | Challenge issued, then the business override switched off (by `FlagChange` and by raw `settings` SQL) and back on, then verified; same with business deactivate / reactivate | `otp.invalid`, no session |
| T52 | Challenge issued, then the phone number changed and changed back (model path and raw SQL), then verified | `otp.invalid` (`U+2`), no session |
| T53 | Two connections: A runs verification to just after step 4 (locks held); B issues global disable / business deactivate / override off / phone change; A commits; B completes | B waited for A; A's session exists but is revoked by B's trigger and refused at request time. Reverse order (B commits first, A then verifies): challenge cancelled, no session |
| T54 | Raw SQL, one statement each: `UPDATE users SET phone_number = <other>`; `SET phone_number = NULL`; from `legacy` and from `verified`: `SET phone_number_status = 'unverified'`; from `unverified`: `SET phone_number_status = 'verified'` and `= 'legacy'`; `UPDATE businesses SET phone_country = …` | `U` (or `B`) advanced by exactly 1 per statement; one event row per statement with causes `phone_number_changed`, `phone_number_removed`, `phone_trust_lost`, `phone_trust_gained`, `phone_country_changed`; live phone sessions revoked (`contact_changed`) with `revoked_count` matching; pending phone challenges fail verification (`generation_changed`) |
| T60 | Trusted → trusted: `legacy` → `verified` (model verification flow and raw SQL); `verified` → `legacy` (raw SQL); not trusted → not trusted: `unverified` ↔ `NULL` with the number unchanged | `U` unchanged; **no** event row; live phone sessions and pending challenges still valid |
| T61 | One `UPDATE` with several qualifying changes: number changed **and** status → `unverified` (the model's `save`); number removed and status → `NULL` | `U` advances by exactly 1; exactly one event (`phone_number_changed`, resp. `phone_number_removed`); `generation_after = generation_before + 1` |
| T62 | Separate transitions in one transaction: number A → B then B → A; `verified` → `unverified` then `unverified` → `verified`; a second `UPDATE` that repeats the same values | two advances and two events for the first two; **none** for the repeated values |
| T63 | User event insert forced to fail (constraint violated via a test-only trigger) during a phone change, model path and raw SQL | statement raises; transaction rolled back: phone number unchanged, `U` unchanged, no revocation, no event |
| T64 | User event table protection and content | `UPDATE` / `DELETE` refused by trigger; columns are exactly `id, user_id, generation_before, generation_after, cause, revoked_count, created_at`; a spec asserts no column or value contains the phone number, its digest or its status |
| T65 | Business update with several causes at once (deactivation and override off in one `UPDATE`) | `B` +1, one event, cause `business_deactivated`, sessions revoked `business_deactivated` |
| T66 | Trigger catalog (`pg_trigger` for `users`, `businesses`, `phone_sign_in_switch`, both event tables) | the expected triggers exist, are enabled, are row-level, are **not** column-restricted, and the `zz_` phone triggers sort last among `BEFORE` and among `AFTER` triggers of each table; any extra trigger sorting after them fails the spec |
| T67 | Direct generation writes, raw SQL and Rails: `SET phone_session_generation = gen + 1`, `= gen - 1`, `= NULL`, `= gen` (same value); combined with a qualifying phone change in the same statement; `update_column(:phone_session_generation, …)`; model assignment + `save`; `INSERT` with generation `5`; switch `SET generation = generation + 1` with and without a disable; switch re-insert / delete; event-table `INSERT` with `generation_after = generation_before + 2` | all refused (statement fails, nothing changed, no event) except the same-value write, which is a no-op; Rails assignment raises (`attr_readonly`) |
| T68 | Trigger ordering with test-only triggers (created and dropped inside the spec on the test database): an `aa_` `BEFORE` trigger that rewrites `phone_number`; an `aa_` `BEFORE` trigger that writes `phone_session_generation` | the first: the generation trigger sees the rewritten number → one increment, one event; the second: refused by the guard |
| T69 | One `save` that changes the phone **and** deactivates the user | phone sessions revoked `contact_changed` by the trigger, remaining sessions `deactivated` by the existing callback; no session revoked twice; one user event |
| T70 | Exactly one per row: one `UPDATE` changing number + status + `phone_number_verified_at`; `UPDATE … FROM` joining the same user row twice; `INSERT … ON CONFLICT DO UPDATE` on a user; a multi-row `UPDATE` over three users of which two qualify | +1 and one event per qualifying row; none for the non-qualifying row |
| T71 | Updates that touch no watched column (`users.name`, `businesses.timezone`) and a `settings` change that leaves the phone override unchanged | no increment, no event, no revocation |
| T55 | Raw SQL that sets a generation column directly, lowers the switch generation, or re-enables with a different generation | rejected by trigger |
| T56 | Fail closed: switch row deleted (refused by trigger; then forced by disabling the trigger in the spec), challenge or session with a `NULL` generation (constraint disabled in the spec), query error in the generation read | sign-in not offered / verification refused / request refused; never accepted |
| T57 | One `save` changing phone number and status together; `Business` save with the `after_save` settings write; off → on → off in one transaction | single advance and single event for the first two; two advances and two events for the last (see also T61–T62) |
| T58 | Failed transaction: trigger forced to raise during a business deactivation / global disable / phone change | no generation advance, no event, no revocation, and the triggering change not applied |
| T59 | Wrong code on a decoy and on a real challenge (current and stale) | identical statement sequence (T1 only); T2 runs only after a correct code |
| T37 | Global disable then enable, sessions never used, no job run | every pre-disable phone session (cookie and Bearer) invalid; new sign-in after enable valid |
| T38 | Sign-in transaction paused after `FOR SHARE` (two connections); global disable issued | disable waits; after both commit the new session is invalid and recorded `feature_disabled` |
| T39 | Global disable committed; sign-in started after | no session; decoy / refusal |
| T40 | Session inserted with a stale generation (lock bypassed in the spec) | refused |
| T41 | Business deactivated by `update_column` and by raw SQL; reactivated | sessions invalid immediately; event row written; reactivation revives nothing; pending challenges fail (T51) |
| T42 | Business override turned off by `FlagChange` and by a raw `settings` write; turned on again | invalid; revived never; unparseable `settings` advances the generation |
| T43 | Disable transaction forced to fail at the event insert and at the revocation `UPDATE` | switch, generation, events and sessions unchanged |
| T44 | Switch row absent | phone endpoints `404`; every phone session refused |
| T45 | Switch-event and generation-event tables | `UPDATE` / `DELETE` refused by trigger |
| T46 | Enable while encryption not ready | refused, nothing written |
| T47 | Query count (corrected, SR-15) | Bearer requests of other methods: exactly today's statements; a phone-originated request: today's statements plus at most one (the switch row) |
| T48 | Inactive business at sign-in | decoy, same timing / statement count as other decoys (O10, §15.3) |
| T49 | Encryption not ready or no live phone channel with live phone sessions | new sign-in `404`; existing sessions valid (O8) |
| T33 | Credential separation: `wpc_` as Bearer; `wpa_` in the cookie; a `wpc_` string forced past the prefix check into the Bearer lookup; a cookie session's id used with the refresher | all refused (§8.6.2) |
| T34 | Refresh rotation, 10-second replay, reuse detection, install replacement, session limit with mixed cookie and Bearer sessions | existing token specs green unchanged; the cookie session counts toward the limit and is never touched by the refresher |
| T35 | Canonical origin: production value `https://3asb.com`, independent of `APP_HOST`; a value that is not a plain `https` origin (scheme, case, wildcard, port, path, IP, `localhost`, `example.com`) keeps the phone endpoints at `404` and is reported at boot; `www.3asb.com`, `http://3asb.com`, `https://workpulse.info` and look-alikes refused (§2.13) | `phone_sign_in_origin_spec.rb`, `phone_otp_canonical_origin_spec.rb` |
| T36 | Cookie write or `/phone_otp/session` from a native client without `Origin`; `/phone_otp`, `/resend`, `/tokens` without `Origin` and with a foreign one | cookie operations `403` (no native exception); the other three work without `Origin` and answer `403` for a foreign one |
| T72 | Effective-on (SR-1, as amended by D4 2026-12-24): global off + any override → not offered (404), no code; global on → off advances `G` and ends override-on sessions too; no new sign-in for the override-on business until global is on again | as stated |
| T73 | Inactive user (SR-2, replaces the snapshot test): phone cookie of a deactivated user, with HTML session A and a remember-me cookie present; repeated with the authenticator stubbed to return the inactive user | `401`; no Devise hook runs; A's session and remember-me cookies untouched; no write to either user row |
| T74 | Resend of a stale real challenge (after global disable, override off, phone change) | no adapter call, no `messaging_deliveries` row; answer, counters and cooldown identical to a decoy resend |
| T75 | Two connections: a refresh of a phone Bearer session holds its session row; a global disable runs | no deadlock; the refreshed session ends revoked `feature_disabled`; request-time checks take no row locks (`pg_locks` shows none for the request) |
| T76 | Switch row forced away (trigger disabled in the spec), then re-inserted with phone sessions / challenges / events of generations 1–3 present | new row generation 4, disabled; old sessions refused |
| T77 | Direct `INSERT` into each event table (raw SQL, depth 1) | refused. The spec comment states the known limit (SR-6); a privilege spec replaces it once R26 is decided |
| T78 | `UPDATE` of `sign_in_method`, `transport` or a generation on `api_sessions` / `verification_challenges` | refused |
| T79 | Cookie attributes in production configuration (§8.12.4); the cookie name sent twice | `__Host-wp_phone_session`, no `Domain`, `Path=/`; duplicate refused; `HttpOnly`, `SameSite=Strict`, `Secure` |
| T80 | Phone cookie user calls `/auth/sessions` while API tokens are off | `404` (unchanged, R28); `DELETE /phone_otp/session` still works |
| T81 | CHECK probes with NULL and partial values: `cookie` with NULL method; one or two generations on a decoy, email or non-phone row; switch events with NULL "before" values | all refused |
| T82 | `settings` containing `"\u0000"`: override `true` → `false` → `true` by raw SQL and by `FlagChange` | `B` advances on each change; the old session never becomes valid |
| T83 | Full truth table and every transition of §7.2, for sign-in and for an existing session, on two processes / connections; switch row missing with an override ON | as tabulated; missing row refuses everything |
| T84 | Migration: `lock_timeout` active for the trigger step; each table's triggers created in one transaction | as stated |
| T85 | Tenant registry spec with the four new tables; boundary spec with the changed `Verification` files | green |
| T86 | **Lost-update race (SR-2):** a phone API request that loaded the session is held; the HTML user signs out; the API response then arrives | the browser stays signed out of HTML; the API response has no session cookie |
| T87 | Exception, `throw :warden`, early render, `404`, `403` CSRF refusal, `401` phone refusal, streaming response, each under the phone cookie with HTML session A | no session or remember-me cookie in any response |
| T88 | A test controller whose own prepended callback calls `current_user` before the realm callback, and one whose prepended callback renders | identity is B in the first case; no session cookie in either |
| T89 | Public-action list compared with the actions that really skip `authenticate_user!`; every API controller inherits `BaseController` or the device controller | equal; a new unclassified action fails |
| T90 | API code calling `sign_in`, `sign_out` or `reset_session` under the phone realm | raises; nothing written |
| T91 | Request log of a phone request and of a refused phone request with HTML session A present | user B with `api_cookie`; no user, never A |
| T92 | Google link with A (HTML) + B (phone) | nonce and link both belong to B; with A only, unchanged |
| T93 | Global disable while a delivery is queued | at most the queued message is sent; its code cannot sign in |
| T94 | T2 waits on a locked user row while a global disable is issued | T2 ends at `lock_timeout` without a session; the disable completes |
| T95 | Process stops between T1 and T2 | no session; attempt counted; the same code is refused afterwards |
| T96 | Enable and disable in one transaction while the switch is off | `G` + 1, two events, every phone session ended, no other connection sees it on |
| T97 | Old `FLOWS` (without the phone flow) writes another flow's override | documents that the phone override is lost (SR-21); the rollback runbook step is asserted in the operator checklist |
| T98 | An earlier prepended callback halts (rate limit `429`) or raises, phone cookie present, HTML session A | no session cookie; log shows no user A |
| T99 | Phone sign-in started and completed with HTML session A, without any call to `/auth/csrf` | succeeds with the trusted `Origin` only; no request of the flow sets a session cookie |
| T100 | Phone cookie value sent under `_work_pulse_session` and `remember_user_token`; phone cookie sent to every HTML `GET` route | signed out everywhere |
| T101 | Static: the phone cookie name and the realm concern appear only in the API namespace; no custom Warden strategy | true |
| T102 | Production cookie set and cleared | both headers carry `__Host-`, `Secure` and `Path=/`, no `Domain` |
| T103 | `DELETE` of a business that has generation events (raw SQL and Rails) | refused; business and events unchanged |
| T104 | Compatibility release (plan §4.1): phone cookie with HTML session A; another flow's override written; `/me`; boot on the old schema | `401`, never A; phone OFF kept; `phone_sign_in: false`; boots, `bin/migrate` runs |

E2E (3asb, §15.4) adds: real browser with HTML tab signed in as A and the SPA signed in by phone as B; the SPA shows B;
HTML tab stays A after phone sign-in and after phone sign-out; a forged cross-site form / fetch from another origin
cannot write with the phone cookie.

### 8.14 Test design for T73 and T86–T92 [planned; not written]

**Method.** Request specs through the full middleware stack, never controller specs (they replace the session). The
session is a cookie, so the server keeps no state between requests: applying responses to the browser's cookies in a
chosen order is the same as a real race. T86 therefore needs no threads and gives the same result every time.

**Common helpers.** `html_sign_in(A)` with "remember me"; `phone_session(B)` creating the session row and cookie;
`frozen_request(jar, …)` sends a request with a copy of the cookies and returns the raw `Set-Cookie` lines **without**
applying them; `apply(jar, lines)`; `expect_no_html_cookies(response)` checks both HTML cookie names.

**Every test has a control** that must show the failure, so that a test which cannot detect the defect is noticed.

| # | Steps | Assertions | Control |
|---|---|---|---|
| T73 | A signed in with remember-me; B's phone session; deactivate B with raw SQL so no hook revokes it; `GET /api/v1/me`. Repeat with the authenticator stubbed to return inactive B | `401 auth.api_session_ended`; no HTML cookies in the response; `remember_created_at` and `updated_at` of A **and** B unchanged; then an HTML page still shows A | A throw-away controller calling `warden.set_user(B, store: false)` with inactive B must delete the remember cookie |
| T86 | 1. `jar` = A + B. 2. `r = frozen_request(jar, GET /api/v1/me)`; B has no language, so the session is loaded. 3. HTML sign-out, apply. 4. `apply(jar, r)`. 5. `GET` an HTML page | `r` has no HTML cookies; step 5 redirects to sign-in. Also for `POST`, `401` and `403` answers | The same steps **without** the phone cookie: step 5 shows A. This documents SR-26 and proves the test detects the race |
| T86-B | 3asb Playwright: hold the API response with a route handler, sign out in a second tab, release it | second tab stays signed out after reload | — |
| T87 | Test-only controller under `BaseController` with one action per exit: raise, `throw :warden`, render in a callback, `head`, `send_data`, not found, forbidden; each reads `session[:locale]` and writes `session[:x]` first | no HTML cookies; the next HTML page shows A and `session[:x]` is absent | The same actions as A without the phone cookie: session cookie present |
| T88 | Test-only subclass whose own `prepend_before_action` (a) stores `current_user.id`, (b) renders, (c) reads the session, then raises | (a) is B; (a)–(c) no HTML cookies | — |
| T89 | For every API route: inspect the controller's callbacks and compare "skips `authenticate_user!`" with the constant; check ancestors; search `app/` for `warden`, `user_session`, `sign_in`, `sign_out` against a fixed list | equal; a planted unlisted controller fails | planted controller |
| T90 | Test-only actions calling `sign_in`, `sign_out`, `bypass_sign_in`, `reset_session` in the phone realm | each raises the realm error; no HTML cookies; A still signed in; no row changed | the same call by A works as today |
| T91 | Capture `process_action.action_controller` for a valid, a refused and a throttled (`429`) phone request, with A present | actor B with realm `api_cookie`; none; none — never A | A alone logs A |
| T92 | A + B: `POST /google/nonces` with `purpose=link`, then link. Then A only. Then `purpose=sign_in` with A + B | link belongs to B; A unchanged from today; `sign_in` nonce anonymous | — |

**Order of work (Phase B only).** These tests are written first and must fail against a simple version that calls
`warden.set_user`; then the realm is written.

## 9. Eligibility changes between start and verify

Verify runs as T1 (`Verification.verify`, committed) then T2 (§8.6.3): locks, generation comparison,
`Verification.consume!` (single use, even when no session follows) → re-check §5 in full (still active and
eligible, flow effective, **no other active holder** of the number now) and that the account's **current** canonical
phone digest equals the proof's destination digest. If any check fails, the proof is consumed, nothing is issued and the
answer is the account outcome of §5.1 (since §2.12; before: always `422 otp.invalid`). Covers: deactivation, the flow switched off, the phone
changed or reset to `unverified`, another account given the same number, the password removed. Deactivation and contact
changes already cancel open challenges (D16), so most of these end as `otp.invalid` (challenge no longer pending)
before the code is checked.

**Superseded 2026-12-22 (§2.12):** ~~the contact trust state is never written by phone sign-in~~. A successful sign-in
of an `unverified` number calls `ContactTrust.mark_verified!(user, "phone_number")` inside T2, after the locks and the
consume and before the session is issued. The `users` trigger records `phone_trust_gained`, moves the user generation and
ends that user's other phone sessions; the new session is issued with the new user generation. A wrong, expired, locked,
reused or other-purpose code, a moved generation, or a failure while issuing (rolled back) never promotes. Since the final
flow (§2.12.1) a `legacy` number is made `verified` the same way, with no generation move (§2.7); ~~`legacy` is not
written~~. `verified` is not written. A structured log line
`{event: "phone_sign_in.verified", outcome:, user_id:}` is written (no phone, no code). Sign-ins stay unaudited, as for
every sign-in method (authentication modernization D-E, deferred).

## 10. Lifetime, channels and status

### 10.1 Lifetime and limits (unchanged `Verification::Policy`, D17)

| Item | Value |
|---|---|
| Code | 6 digits; WhatsApp valid 10 min (equals the Meta template's printed expiry), SMS 5 min. No phone `sign_in` override. |
| Expiry shown | last send + 5 min for both channels (§6), never later than the real code's expiry |
| Attempts | 5 per challenge across resends, then `otp.locked` |
| Resends | 3, cooldowns 60 / 120 / 300 s, channel switch included |
| Challenge | 30 min (`CHALLENGE_LIFETIME`), challenge token 30 min, proof consumed in the same request |
| Destination caps | 5 sends / hour, 10 / day per number, all purposes together, silent |

### 10.2 WhatsApp preference, SMS choice and fallback (Q2)

As `otp_channel_fallback.md`, unchanged: with no `channel`, WhatsApp first; SMS at start when WhatsApp is unavailable or
not allowed for the number's country; a definitive WhatsApp failure falls back to SMS automatically on the same
challenge, once per send. `channel: "sms"` at start or resend sends by SMS. The answer echoes the requested channel for
real and decoy alike (§6). The existing purpose-independent `verification_code` template serves both channels (en and
ar); no new Meta template.

### 10.3 Masking

`Verification`'s three masking points (`handle_for`, `status`, the expired-code answer in `verify_locked`) today test
`UNDISCLOSED_DELIVERY_PURPOSES.include?(challenge.purpose)`. Phase B replaces that test with one predicate:

```ruby
def undisclosed?(challenge)
  UNDISCLOSED_DELIVERY_PURPOSES.include?(challenge.purpose) ||
    (challenge.purpose == "sign_in" && kind_of(challenge.channel) == :phone)
end
```

Email `sign_in` challenges (channel `email`) keep disclosing exactly as today; activation and recovery are unchanged.

### 10.4 No status endpoint (Q3)

No phone OTP status endpoint exists. Delivery progress, delivery failure and the WhatsApp → SMS fallback are never
exposed through any phone sign-in response. The client shows a countdown from `expires_at` and `resend_available_at`
and says that a code was sent if the number can sign in.

## 11. Rate limits and abuse controls (Q8: the email OTP sign-in limits)

| Limit | Value (as `EmailOtpsController`) |
|---|---|
| Start per IP + number | 5 / 15 min |
| Start per number, any IP | 10 / hour |
| Start per IP | `ip_requests_per_hour` (120) |
| CAPTCHA | `Identity::Captcha.allow?` thresholds (30 distinct numbers per IP per hour, 10 starts per number per hour), fail-closed 429 while no provider is set |
| Resend + verify per IP | 30 / 15 min |
| Per challenge | 5 attempts, 3 resends |
| Silent | per-destination caps, per-channel breaker and `daily_budget`, `allowed_countries` |

Keys are the IP and the typed number, never the account. Answers are `429 rate_limited` with `Retry-After`.

## 12. Pending-activation accounts (Q7)

*Since §2.12:* a pending account's number gets a real **unbound** code like every number, so a start never reveals that
it exists; after a valid code the answer is `auth.account_pending_activation` (next step `activate_account`, availability
per business). Before: it
also counts as an active co-holder (Q1). Activation remains its way in (`/api/v1/auth/activation…`, itself
decoy-protected). There is **no public activation-offered signal** (Q7) and the API never points a particular number to
activation; the client may show the same static hint to everyone. ~~`auth.account_pending_activation` is never returned by
phone sign-in~~ (superseded, see above).

## 13. Migrations and data

**One migration, M-P1** — schema approved **in principle** (owner, 2026-12-21). The complete, authoritative package
(exact schema per table, proposed SQL for tables, columns, constraints, indexes, functions and triggers, singleton
initialisation, existing-data preservation, pre-checks, lock analysis, rollback, sequencing and migration tests) is
[`phone_otp_migration_proposal.md`](phone_otp_migration_proposal.md). **Nothing is written or executed.**

Summary of objects:

| Table | Change |
|---|---|
| `api_sessions` | `sign_in_method`, `transport` (default `bearer`), `feature_generation`, `business_generation`, `user_generation`; NULL-safe CHECKs; revoked-reason list + `contact_changed`, `business_deactivated`, `feature_disabled`; partial index for live phone sessions per business; binding immutable |
| `verification_challenges` | three generations, required exactly for real phone `sign_in` challenges; `cancel_reason` value `generation_changed` (free text); binding immutable |
| `businesses`, `users` | `phone_session_generation bigint NOT NULL DEFAULT 1`; generation and record triggers |
| `phone_sign_in_switch` | singleton, seeded disabled by the migration; absent in schema-loaded databases (= off) |
| `phone_sign_in_switch_events`, `phone_session_generation_events`, `user_phone_session_generation_events` | append-only, no phone values; foreign key only `phone_session_generation_events.business_id` → `businesses` (required by the tenant registry, SR-25); all four new tables are added to `tenant-ownership.yml` |

**M-P2** (`20261222100000`, owner decision §2.12): `verification_challenges_phone_sign_in_generations` replaced by a
strictly looser CHECK that also accepts an unbound real phone `sign_in` challenge (no generations, no subject, no
business). Package: [proposal](phone_otp_migration_proposal.md) §14. Rehearsed on a disposable database only.

Unchanged: `api_access_tokens` (cookie credential uses existing columns with a separate digest key),
`api_refresh_tokens`, `verification_challenges_purpose_check` (`sign_in` exists since `20261219100000`), the channel
constraints, the pending-uniqueness indexes, `businesses.settings` (override). No phone record is modified; no
uniqueness constraint is added (D4).

## 14. Test-only code retrieval (D5, Q6 safeguards)

Codes leave the Rails process only through a test-only file, never through HTTP or logs.

| Safeguard (Q6) | Design |
|---|---|
| Both switches required | Active only when `Rails.env.test?` **and** `ENV["WORK_PULSE_E2E"] == "1"`. Without the variable, `test` behaves exactly as today (the RSpec suite is unaffected). |
| Database guard | With the profile on, the test database name comes from `E2E_DB_NAME`, and **boot aborts** unless it is exactly `work_pulse_3asb_e2e`. Without the profile it stays `work_pulse_test`. |
| Never in Development or Production | The writer is inside `Messaging::Adapters::Fake`, which is live-capable only in `test`; the outbox code checks `Rails.env.test?` itself as well. No configuration can enable it elsewhere. |
| File | `tmp/e2e/otp-outbox.jsonl`, created with mode **0600** (re-checked before each append; a wider mode aborts the write), path fixed under the app's `tmp/` (never configurable). One JSON line per delivery: `{at, channel, destination, code}` (synthetic numbers only). |
| Git-ignored | `tmp/*` is already ignored (`.gitignore:15`, verified with `git check-ignore`). A spec asserts the path stays ignored. |
| Not in HTTP, logs, HAR | No route, controller, rake task, job argument or log line carries the code. The E2E run collects every issued code from the outbox and **fails** if any appears in `log/test.log`, any captured HTTP response or the browser HAR. |
| Not in CI artifacts | E2E runs that read the outbox are local-only; if a CI job ever runs them, the outbox, `tmp/e2e/` and the HAR are excluded from artifact upload and the leak scan runs before any upload. Never committed or uploaded. |
| Cleanup | The server truncates the outbox at boot under the profile; the runner deletes `tmp/e2e/otp-outbox.jsonl` in its global teardown, also after a failed run. |
| Security parity | Under the profile: `allow_forgery_protection = true` (the API's browser CSRF checks run) and a `:memory_store` cache (rate limits and CAPTCHA thresholds run). Plain `test` keeps `false` / `:null_store`. |
| Delivery | `Messaging::Adapters::Fake`, jobs in-process; `Fake.fail_next!` exercises the WhatsApp → SMS fallback, checked through `messaging_deliveries`. |
| Principle 3 exception | This file is the single approved (D5, Q6) exception to "a plaintext code is never persisted", limited to this profile and to synthetic numbers. |
| Encryption keys | The profile uses the test environment's Active Record encryption configuration; the E2E database is seeded under the same keys. |

## 15. Test plan (Phase C)

### 15.1 New specs

| Spec | Covers |
|---|---|
| `spec/services/organization_access/identity/phone_sign_in_spec.rb` | eligible `legacy` and `verified` → real challenge to the stored number, sign-in after a correct code; unknown → decoy, no adapter call, no `messaging_deliveries` row (also after resends); `unverified` → decoy; inactive → decoy; pending → decoy; business override off (global on) → decoy; override on (global off) → real for that business only; **Q1:** a second active holder that is eligible, pending, or `unverified` → decoy for both; a deactivated second holder does not block; equivalent stored forms (`01…` vs `+20…`) detected; non-E.164 input → `invalid_destination` before any query; trust columns unchanged after `legacy` and `verified` sign-in; eligibility lost between start and verify (deactivated, flow off, phone changed, second holder added, phone reset to `unverified`) → `otp.invalid`, proof consumed; expired code → `invalid`, counted; 5 wrong → `locked`; 3 resends then `resend_limit`; cooldown; code reuse refused; cross-purpose proofs refused; explicit `sms` and default WhatsApp |
| `spec/requests/api/v1/auth/phone_otp_sign_in_spec.rb` | the six endpoints; 404 when not offered; tokens 404 while API tokens off; session: `user` payload identical to `/auth/login` plus the phone-session `csrf_token`, Rails CSRF token **not** rotated, missing or untrusted `Origin` → 403 before verify, attempt not counted, no Rails session token needed; tokens: `TokenResponse` body; no session or token before a valid code; `no-store` on every answer; no `auth.*` outcome ever; fallback with `Fake.fail_next!` masked in responses; rate limits and CAPTCHA (`:memory_store`) |
| `spec/requests/api/v1/auth/phone_otp_parity_spec.rb` | unknown, ineligible (inactive, pending, `unverified`, flow off), shared (each Q1 kind) and eligible numbers: identical start status, body keys and values (except token and hint digits), headers, visible limits; identical resend and wrong / expired / locked answers; **identical normalized SQL statement sequence at start** (§15.3, mandatory in CI) |
| `spec/requests/phone_otp_session_isolation_spec.rb` (**AC-ISO**, cases T1–T104 of §8.13; file-by-file audit in `phone_otp_implementation_plan.md` §5) | after `/phone_otp/session`: the Rails session has no Warden `:user` key; `GET` of representative HTML pages (the authenticated root and a page from each of finance, inventory and employees) → redirect to the password sign-in page; the API-only cookie has `HttpOnly`, `SameSite=Strict`, `Path=/` (and `Secure`, `__Host-` in production config); HTML `POST /users/sign_in` with a password still signs in and is unaffected by an API-only session in the same cookie jar; Bearer tokens from `/phone_otp/tokens` are ignored by HTML pages; **route sweep**: every API route driven with an API-only session leaves no Warden `:user` key (AC-ISO-2); API-only cookie writes without a CSRF token from a browser → 403 (AC-ISO-5); mixed identities (R1) as decided |
| `spec/requests/api/v1/auth/phone_otp_isolation_spec.rb` | email-sign-in token refused by phone endpoints and vice versa; phone endpoints are JSON-only under `/api/v1` (routes table: no non-API route added); `PhoneOtpsController < Api::V1::BaseController`; no HTML route or view references phone OTP |
| `spec/services/verification_phone_sign_in_masking_spec.rb` | `undisclosed?` true for phone `sign_in`, false for email `sign_in` (email handles, status and expired answers unchanged) |
| `flags_spec.rb` (extended) | `phone_sign_in` precedence, live phone channel required (email alone is not enough), offered? |
| concurrency | two verifies of one code → exactly one session; deactivation during verify; revocation during an API-only session |
| leakage (extend `verification_leakage_spec`) | no code, no phone in logs, job arguments, responses |
| E2E profile | outbox written only with both switches, mode 0600, path Git-ignored, boot aborts on any other database name |

### 15.2 Compatibility regression (must pass unchanged)

`spec/requests/users/phone_sign_in_spec.rb` (HTML and API password sign-in by phone),
`spec/requests/users/sign_in_identifier_spec.rb`, `spec/requests/users/sign_in_rate_limiting_spec.rb`,
`spec/requests/users/activations_spec.rb`, `spec/requests/api/v1/sessions_spec.rb`,
`spec/requests/api/v1/token_authentication_spec.rb`, `token_refresh_concurrency_spec.rb`, `token_remediation_spec.rb`,
`spec/requests/api/v1/csrf_token_spec.rb`, `spec/requests/api/v1/me_spec.rb`,
`spec/requests/api/v1/auth/email_otp_sign_in_spec.rb`, `…/authentication_modernization_spec.rb`,
`…/google_sign_in_spec.rb`, `…/google_account_matching_spec.rb`, `…/activations_spec.rb`,
`spec/services/organization_access/identity/email_sign_in_spec.rb`, `email_sign_in_concurrency_spec.rb`,
`activation_flow_spec.rb`, `flags_spec.rb`, `sign_in_eligibility_spec.rb`, every `spec/services/verification*_spec.rb`,
the route-count and cookie CSRF guard specs, the OpenAPI drift spec, i18n parity and the boundary / tenant registry
specs. Because §8 changes `Api::V1::BaseController`, every API request spec is in scope for the regression run;
focused runs first, the full suite only with owner approval.

### 15.3 Parity: mandatory CI guard and timing diagnostics (Q10)

**CI guard (mandatory, deterministic).** For each class — unknown; ineligible (inactive, pending, `unverified`, flow
off); shared (eligible + eligible, eligible + pending, eligible + `unverified`); eligible — the start request is run
with SQL instrumentation. The **normalized statement sequence** (statement text with literals and binds removed, in
order) must be identical across all classes: same count, same tables read, same tables written, same number of enqueued
jobs. Any difference fails CI.

**Timing diagnostics (separate script, not CI).** Its purpose is to show equivalence within a pre-set margin, not merely
the absence of a detected difference.

1. **Set-up:** the E2E profile with a production-sized synthetic dataset (at least 10 000 users across several
   businesses, every phone format present); production log level; one run with one Puma thread and one with the
   production thread count; 200 warm-up requests discarded.
2. **Design:** randomized complete blocks — each round sends one request of every class in random order; at least
   2 000 rounds; fresh numbers per round where needed so rate limits and supersede do not interfere (limits raised only
   inside this diagnostic profile).
3. **Margin (pre-registered):** δ = 1 ms on server-side latency (request start to response end), fixed before the run.
4. **Equivalence test:** for every class compared with the eligible class, the paired per-round differences; a
   two-one-sided-tests (TOST) procedure at α = 0.05, implemented as the **90 % bootstrap confidence interval** (10 000
   resamples) of (a) the median difference and (b) the 20 % trimmed-mean difference. Parity holds only if **both
   intervals lie entirely inside [−δ, +δ]**, and the 90th-percentile difference lies inside [−2δ, +2δ].
5. **Power:** if an interval is wider than δ, the result is **inconclusive** (more rounds), never a pass.
6. **Distinguishability check:** a threshold classifier trained on half the rounds must not exceed 55 % accuracy at
   telling a real (eligible) start from a decoy start on the other half.
7. **Report:** medians, trimmed means, p90, intervals, classifier accuracy, environment; attached to the PR. A failure
   leads to the symmetric-work fixes of §6.1, not to a wider margin without owner approval.

### 15.3.1 Timing diagnostics as run (2026-12-22)

Scripts: `script/phone_otp_timing/` — `seed.rb` (synthetic data), `server.ru` (the app with a server-side clock
header), `run.rb` (client), `analyze.rb` (the pre-registered analysis). Output goes to `tmp/phone_otp_timing/`
(gitignored).

| Item | As run | Against §15.3 |
|---|---|---|
| Database | Disposable PostgreSQL 16.14 cluster (`127.0.0.1:5499`, `cluster_name = phone-otp-throwaway-rehearsal`), database `work_pulse_3asb_e2e`; the seed refuses any other cluster and a database that has users | as required |
| Profile | `RAILS_ENV=test`, `WORK_PULSE_E2E=1` (fake adapters; codes to the outbox file); log level `info`, SQL logging off | "production log level": `info` |
| Data | 40,800 synthetic users in 5 businesses: 10,000 background users in every stored format (E.164, `00`, national, bare digits, Saudi `05…`), plus fresh numbers per round and class | ≥ 10,000 users, every format |
| Classes | eligible, eligible (legacy), unknown, inactive, pending, unverified, flow off, inactive business, shared (eligible + eligible / + pending / + unverified); added: **undeliverable** (an eligible account on a British number, which no channel serves) and **undeliverable_unknown** (a British number without an account) | §15.3 list plus the deliverability decoy |
| Design | randomized complete blocks, 2,200 rounds, the first 200 discarded (warm-up), seed 20261222; a fresh client IP per request (`X-Forwarded-For` from `2001:db8::/32`) so per-IP limits and captcha do not interfere; the daily message budget waived in that database (`Messaging::CircuitBreaker.reset!`) | "limits raised only inside this diagnostic profile": done by fresh IPs and the budget waiver, no code change |
| Server | Puma, runs with 1, 3 (`config/puma.rb` default) and 5 threads (`docker-compose.yml` default; the live Production value was not read), loopback, one client connection | as required |
| Measure | server-side: Rack entry to the end of the body; client-side: loopback round trip | server-side is the pre-registered one |
| Answer check | every answer `202` with the same body after replacing token, hint and times by their presence | — |
| Analysis | per-round paired differences against eligible; 90 % bootstrap CIs (10,000 resamples) of the median and the 20 % trimmed mean; p90 difference; threshold classifier trained on even rounds, tested on odd; δ = 1 ms | as pre-registered. The British classes are compared with **each other** (same country, account or not), because the country changes parsing and routing cost and the caller already knows it |

**Limits.** One laptop (macOS, Intel Core i7-9750H), loopback, no other load, `fsync` off; Production adds network jitter of
milliseconds, which hides sub-millisecond differences but does not remove them for an attacker who can average many
requests. Per-number limits (5 per 15 minutes per IP and number, 10 per hour per number) bound how many samples one
number yields; IP rotation is not bounded by them.

### 15.3.2 Timing results (2026-12-22)

**Before the §6.1 fix** (`c403091f`; 2,000 measured rounds per class; server-side; δ = 1 ms). Classes not listed passed
at both thread counts.

| Class vs eligible | Threads | Median diff 90 % CI (ms) | Trimmed-mean diff 90 % CI (ms) | p90 diff | Classifier | Verdict |
|---|---|---|---|---|---|---|
| unknown | 1 | [−1.027, −0.582] | [−0.884, −0.347] | +0.921 | 51.4 % | **FAIL** |
| unknown | 3 | [−0.739, −0.482] | [−0.738, −0.421] | −0.591 | 55.8 % | **FAIL** |
| unverified | 3 | [−0.638, −0.334] | [−0.544, −0.211] | +0.608 | 55.3 % | **FAIL** (classifier) |
| undeliverable (British, vs Egyptian eligible) | 1 / 3 | [+1.108, +1.564] / [+0.912, +1.221] | [+1.418, +1.960] / [+0.929, +1.269] | +3.33 / +1.57 | 56.6 / 55.6 % | FAIL, **confounded by country** (no British control in that run) |

Medians: eligible 19.2 ms (1 thread), 16.3 ms (3 threads). Client-side results gave the same verdicts.

**Cause (step timings on the same data, read-only).** An unknown number skips the per-candidate work in
`PhoneSignInAccounts.holders` and `eligible_for` (about −0.28 ms) and the `deliverable?` check; every decoy skips the
channel routing and the encryption of the stored destination that a real challenge does (about −0.3 ms, seen as all
decoy classes being slightly faster). A British number costs more to parse and route (+0.19 ms per parse, +0.39 ms for
`deliverable?`) whether or not it has an account.

**Fix (§6.1, as the specification prescribes for a failure).** See plan §0.5. The remaining in-memory difference for an
unknown number (no candidate rows to instantiate and check) is **not** equalized: doing so would mean running the rule
on a stand-in account, which this review did not do without the owner.

**After the fix, 1 thread** (2,000 rounds, server-side, δ = 1 ms; measured before the machine became loaded):

| Class | Reference | Median diff 90 % CI | Trimmed-mean diff 90 % CI | p90 diff | Classifier | Verdict |
|---|---|---|---|---|---|---|
| eligible_legacy | eligible | [−0.167, +0.192] | [−0.151, +0.164] | −0.142 | 49.2 % | PASS |
| unknown | eligible | [−0.390, −0.032] | [−0.324, +0.029] | +2.201 | 52.1 % | FAIL (p90) |
| inactive | eligible | [−0.200, +0.183] | [−0.101, +0.228] | +2.216 | 51.0 % | FAIL (p90) |
| pending | eligible | [+0.091, +0.413] | [+0.096, +0.450] | +2.496 | 53.0 % | FAIL (p90) |
| unverified | eligible | [−0.211, +0.141] | [−0.083, +0.276] | +2.105 | 53.0 % | FAIL (p90) |
| flow_off | eligible | [−0.146, +0.192] | [−0.071, +0.259] | +1.538 | 50.0 % | PASS |
| inactive_business | eligible | [+0.033, +0.311] | [+0.051, +0.386] | +2.397 | 52.4 % | FAIL (p90) |
| shared | eligible | [−0.093, +0.237] | [−0.089, +0.249] | +2.229 | 51.6 % | FAIL (p90) |
| shared_with_pending | eligible | [−0.089, +0.217] | [−0.000, +0.344] | +2.447 | 52.5 % | FAIL (p90) |
| shared_with_unverified | eligible | [−0.061, +0.209] | [−0.055, +0.276] | +1.796 | 52.4 % | PASS |
| undeliverable | undeliverable_unknown | [+0.429, +0.902] | [+0.480, +0.874] | +1.250 | 53.9 % | PASS |

Eligible: median 15.9 ms, p90 23.4 ms. **Overall: FAIL.**

**Reading.** The fix removed the central gap: every median and trimmed-mean interval now lies inside ±0.45 ms (unknown
moved from about −0.8 ms to about −0.2 ms) and no classifier exceeds 53 %. What fails is the tail: the decoy classes'
90th percentile is about 2.2 ms above the eligible one (eligible_legacy, also real, matches eligible).

**p90 tail investigation (exploratory, 2026-12-22; `script/phone_otp_timing/tail_by_previous.rb`, same data).**

- Every start enqueues `Verification::DeliverCodeJob`. For a decoy the job returns at once (no code, no work). For a
  real challenge it generates, digests and stores the code, takes the destination lock, renders the message and calls
  the adapter (here: the fake adapter's outbox file). In the E2E profile the job runs `:async` **in the web process**,
  right after the response.
- Splitting each request by the class of the request **before** it:

| Previous request | n | Median (ms) | p90 (ms) |
|---|---|---|---|
| a real start (eligible or eligible_legacy) | 4,000 | 26.33 | 31.72 |
| a decoy start | 21,999 | 15.52 | 18.87 |

- So the request that follows a real start is about 11 ms slower, whatever its own class. In randomized blocks a decoy
  class follows one of the two real classes about 2 times in 11, a real class follows the other one about 1 time in 11.
  That difference in exposure alone moves the decoy classes' p90 up.
- Restricted to requests that follow a decoy start, the p90 difference against eligible is between −0.39 and +0.10 ms
  for every Egyptian class (well inside 2δ); the British classes stay higher (+1.1 and +1.9 ms) because of the country,
  as before.

**Conclusion.** The p90 failure is **not** a difference in the start request's own work after the fix. It is the
delivery work of a real start slowing **later** requests. That is a real effect, not only a test artefact: in
Production `docker-compose.yml` sets `SOLID_QUEUE_IN_PUMA: "true"`, so delivery jobs share the web container's CPU.
An attacker could start a sign-in for a number and time their own next request. The size of that signal in Production
(where the provider call is mostly waiting on the network, and the job starts after a polling delay) is not measured.

**Options (owner decision; none implemented, none recommended as approved):**

| Option | Effect | Cost |
|---|---|---|
| A. Accept, recording it as a residual risk | Signal depends on worker placement and load; per-number limits bound repeated sampling per number but not across IPs | None |
| B. Decoy jobs repeat the CPU and database work of a real delivery and discard it (§6.1 applied to the job) | Closes most of the CPU difference; the provider call itself cannot be mirrored | More work per decoy; needs care not to create delivery records or touch the breaker |
| C. Run delivery workers apart from web (separate container or host) | Removes the CPU sharing; leaves database contention | Deployment change (separate approval) |
| D. Random delay before delivery | Spreads the effect in time; delays real codes | User-visible latency |

**After the fix, 3 and 5 threads** (2026-12-22, load average about 4; 2,000 rounds; server-side; δ = 1 ms).

| Class | Reference | 3 threads: median CI / trimmed CI / p90 diff / classifier | 5 threads: median CI / trimmed CI / p90 diff / classifier | Verdict (3 / 5) |
|---|---|---|---|---|
| unknown | eligible | [−0.546, −0.446] / [−0.495, −0.282] / +0.157 / **59.1 %** | [−0.510, −0.358] / [−0.425, −0.182] / −0.295 / **58.5 %** | **FAIL / FAIL** (classifier) |
| undeliverable | undeliverable_unknown | [+0.585, +0.701] / [+0.506, +0.754] / +0.434 / **58.1 %** | [+0.644, +0.776] / [+0.596, +0.892] / +0.856 / **56.6 %** | **FAIL / FAIL** (classifier) |
| the other 10 classes | eligible | all inside ±0.29 ms; p90 diffs ≤ +0.45; classifiers ≤ 53.9 % | all inside ±0.31 ms; p90 diffs ≤ +0.37; classifiers ≤ 53.7 % | PASS / PASS |

Eligible: median 15.5 ms, p90 21.7 ms (3 threads) and 22.4 ms (5 threads). **Overall: FAIL** at both. Full tables:
`tmp/phone_otp_timing/reports/` (gitignored), reproducible with the scripts.

**Reading across 1, 3 and 5 threads.**

1. With more than one thread, the delivery job of a real start runs beside later requests instead of in front of them,
   and the p90 tail of the 1-thread run disappears.
2. What remains is one consistent gap: a number **held by any account row** costs about 0.5–0.7 ms more at start than a
   number nobody holds, whatever the account's state. Inactive, pending, unverified, flow-off, shared and
   inactive-business numbers (all held) pass against eligible; unknown fails against eligible; the British number with
   an account fails against the British number without one. The step timings above match: `holders` and
   `eligible_for` do per-candidate work (instantiating the row, the business and the switch, `holds?`, the rule) that
   an empty result skips.
3. The gap is inside δ on medians and trimmed means, but it is consistent enough that a classifier tells the two apart
   58–59 % of the time on single requests (limit 55 %). It reveals that **a user record holds the number**, which D1
   requires to stay hidden.

**Recommendation (not implemented; security-sensitive, owner decision).** Finish §6.1 for the empty case: when no
account holds the number, run the same in-memory per-candidate work on a stand-in built from the typed number (no
database access, result discarded), and add a spec that counts that work as the decoy spec does. Then repeat the
three runs. Alternatives: accept the residual (record it; per-number limits bound sampling per number, not across IPs),
or a padded minimum response time for start (simple, adds latency to every start, needs a chosen floor).

**Measurement method note.** The pre-registered §15.3 analysis compares the start request only. It cannot separate a
class's own work from a neighbour's job. A variant that waits for the previous job to finish before the next request
would measure the start alone; a separate test of "start, then a follow-up request" would measure the job channel.
Neither is pre-registered; adopting either needs owner approval, and the verdict above stays **FAIL**.

**Stand-in for the empty case (old flow, 1 thread, 2026-12-22).** `PhoneSignInAccounts.eligible_for` now runs the
per-candidate work on a read-only stand-in built from the typed number when no row holds it (no database access, no
record, result discarded; spec "does the same in-memory work for a number nobody holds"). Same method and criteria.
All classes **PASS**: eligible median 13.66 ms, p90 22.50 ms, p95 25.99 ms; every median and trimmed-mean interval
inside about ±0.3 ms; p90 diffs −0.60…+1.41 ms; classifiers 49.6–52.5 %; unknown: median CI [−0.106, +0.074], p90
+0.72 ms, p95 +1.22 ms, 51.8 %. (Load average 3.2–5; data `after-fix-2-threads-1.csv`.) Superseded the same day by the
§2.12 flow before 3 and 5 threads were run; kept as evidence for the stand-in.

**Revised flow (§2.12), 1, 3 and 5 threads (2026-12-22).** Code: PR #299 working tree with §2.12 and the stand-in.
Same seed, classes, rounds, warm-up, δ, criteria and analysis; nothing removed. What changed is what each class
receives: every deliverable class now gets a **real** code (bound when one eligible account holds the number, unbound
otherwise); only the two undeliverable classes get decoys, and they are compared with each other as before. p95 is
reported, not a criterion. Data: `tmp/phone_otp_timing/revised-flow-threads-{1,3,5}.csv`; reports in `reports/`.

| Threads | Load (start → end) | Eligible median / p90 / p95 (ms) | Median-diff CIs (all classes) | Trimmed-mean CIs | p90 diffs | p95 diffs | Classifiers | Verdict |
|---|---|---|---|---|---|---|---|---|
| 1 | 3.19 → 5.31 | 22.64 / 29.41 / 35.09 | −0.485 … +0.407 | −0.651 … +0.508 | −0.79 … +0.24 | −1.87 … +0.35 | 49.3–52.3 % | **PASS** |
| 3 | 4.79 → 4.08 | 20.86 / 27.24 / 32.90 | −0.358 … +0.366 | −0.417 … +0.416 | −0.50 … +0.58 | −1.40 … +0.38 | 50.0–53.4 % | **PASS** |
| 5 | 3.85 → 4.47 | 21.30 / 27.69 / 32.58 | −0.440 … +0.261 | −0.506 … +0.291 | −1.20 … +0.08 | −1.59 … +0.50 | 50.0–51.9 % | **PASS** |

Unknown against eligible: median CI [−0.294, −0.078] / [−0.209, +0.007] / [−0.422, −0.190]; p90 +0.24 / +0.46 / −1.10 ms;
classifier 50.4 / 50.0 / 51.8 % (1 / 3 / 5 threads). Undeliverable against undeliverable_unknown: median CI
[+0.168, +0.407] / [+0.138, +0.366] / [+0.063, +0.261]; classifier 51.8 / 53.0 / 51.5 %.

**Delivery-job channel under §2.12** (`FLOW=revised tail_by_previous.rb`, exploratory). The request after a real start
is still about 7–9 ms slower in median than the request after a decoy start (1 thread: 23.4 vs 13.7 ms; 5 threads:
21.8 vs 15.4 ms). But since every deliverable number now gets a real code, what the job reveals is **deliverability**
(country and channel configuration, which the caller already knows), not whether an account holds the number. Within
each "previous request" group, the account classes stay within about ±1 ms of eligible at p90 (after a real start:
−1.04 … +0.54 ms), except the British classes, which differ by country as before.

**Worker-process variant, 1 thread** (`JOBS=worker`: jobs in a separate `bin/jobs` process on the same machine, Solid
Queue adapter, as the [worker-separation proposal](../operations/solid_queue_worker_separation_proposal.md) would do
in Production; load 5.75 → 5.35; all 28,600 jobs processed). **PASS**: eligible median 20.27 / p90 32.64 / p95 38.52 ms;
median CIs −0.352 … +0.212, trimmed −0.391 … +0.261; p90 diffs −0.62 … +0.79; p95 diffs −0.96 … +1.37; classifiers
50.4–53.0 %. The next-request effect disappears: after a real start 20.24 ms median, after a decoy 20.42 ms (eligible).
The tail is wider (p90 about 3 ms higher) from the worker polling the database on the same machine. So the job channel
seen above comes from jobs running inside the web process (`:async` here, `SOLID_QUEUE_IN_PUMA` in Production).

**Is the stand-in still needed?** Yes, while start still binds a challenge to the account (R15: generations are bound
at issue): start still looks the number up, and without the stand-in a number nobody holds skips the per-candidate
work (the 0.5–0.7 ms gap of the 3- and 5-thread runs above). A structural alternative would be to bind at verify
instead of at issue, so that start never reads accounts; that changes the approved R15 binding and needs an owner
decision (not proposed as approved).

**Verdict.** §15.3 **passes at 1, 3 and 5 threads** for the revised flow in this environment (one laptop, loopback,
in-process `:async` jobs, fake adapter). Limits as in §15.3.1. The criteria were not changed. Activation still needs
the other conditions (V1–V6, R26, M-P1/M-P2 approvals) and owner acceptance of these results.

### 15.4 E2E (3asb, after Phase B)

Through the E2E profile (§14): sign-in with a `legacy` and a `verified` synthetic number by code read from the outbox;
unknown, `unverified`, flow-off and each shared-number kind get the same screen and can never sign in; fallback via
`Fake.fail_next!`; **after a phone sign-in, a Rails HTML page on the same origin shows the password sign-in page**
(AC-ISO-1); HTML password login on the same server unchanged; leak scan; outbox removed at teardown.

## 16. Phase B change list (proposed)

**Authoritative, phased plan with dependencies, acceptance criteria, tests and approvals:**
[`phone_otp_implementation_plan.md`](phone_otp_implementation_plan.md). The table below is the file-level summary.

| File | Change |
|---|---|
| `app/services/organization_access/identity/phone_sign_in.rb` | **new** service (start, resend, verify) |
| `app/controllers/api/v1/auth/phone_otps_controller.rb` | **new** controller |
| API-only session realm (§8.4–§8.6.2) | `OrganizationAccess::ApiTokens`: cookie issuer (`wpc_` access-token row, cookie digest key, no refresh token), cookie authenticator, `transport` check in `Authenticator`, phone fingerprint variant and at-use eligibility checks in `Authenticator` and `Refresher` (phone-originated only), sliding idle for cookie sessions, `Issuer` metadata, `Revoker` reasons; `Api::V1::BaseController`: credential source and precedence, source-based CSRF (§8.5), trusted origin and Fetch Metadata for the phone cookie, request-local phone identity without Warden, session never committed, fixed public-action list, `Api::RequestContext` actor from the credential source (API plumbing only) |
| `db/migrate/…_phone_session_origin_and_reasons.rb`, `app/models/api_session.rb` | **M-P1, separate approval** (§13) |
| `app/models/user.rb`, `app/models/business.rb` | no revocation callbacks (triggers do it); read-only handling of `phone_session_generation` |
| `app/services/organization_access/identity/flag_change.rb` | unchanged logic; the trigger advances the business generation and revokes sessions in its transaction |
| `app/services/verification.rb` | neutral additions only: opaque binding values stored at issue and returned in `Proof`, cancel one proof with a reason, resend without delivery. Locks and comparisons are in `identity/phone_sign_in.rb` (SR-23) |
| `docs/architecture/tenant-ownership.yml` | the four new tables |
| global switch (§8.6.3) | model for `phone_sign_in_switch` (advance, events and revocations are in triggers), `otp:phone_sign_in:global[on|off]` task setting `workpulse.operator` / `workpulse.change_reason`, `Flags.global(:phone_sign_in)` reading it, issuance under `FOR SHARE`, generation check joined into the authenticators |
| canonical origin (§8.5.1, §2.13) | production value `https://3asb.com`, form validation (not `APP_HOST`); phone sign-in not offered in production when invalid |
| `app/serializers/api/v1/me_serializer.rb` | `session.realm` from the credential source; `api_cookie` (§8.7) |
| `config/routes.rb` | six routes inside `namespace :api / :v1` only |
| `app/services/verification.rb` | `undisclosed?(challenge)` predicate (§10.3) |
| `app/services/organization_access/identity/flags.rb` | `phone_sign_in` in `FLOWS`, phone-channel requirement, offered? |
| `config/otp.yml` | **no change** for `phone_sign_in` (global switch is in the database, R15) |
| `docs/api/openapi.yaml` | the six operations, `realm` enum `api_cookie`, `auth.api_session_ended`; drift spec |
| E2E profile (§14) | `config/environments/test.rb`, `config/database.yml` (test), `app/services/messaging/adapters/fake.rb` — test environment only, behind `WORK_PULSE_E2E` |
| specs | §15 |

**Not changed:** `app/controllers/users/**`, `app/views/users/**`, `config/initializers/devise.rb`, `devise_for`,
`ApplicationController`, `Api::V1::SessionsController` (`/auth/login`, `/auth/logout`), `Api::V1::Auth::TokensController`,
`PasswordLoginPolicy`, `EmailOtpsController`, `EmailSignIn`, Google controllers and services, `SignInEligibility`,
`AccountLookup`, `ContactTrust`, `config/authentication.yml`, `config/messaging.yml`, credentials.

## 17. Q4 — Production phone number formats (pending a separate operator report)

**Status: unresolved.** Numbers of other countries stored in **national** form (e.g. Saudi `05…`) do not match E.164
input through `PhoneNumber` (only Egyptian national forms are reconciled), so those employees would get decoys. No
record is changed by this work, and **no Production query is run by it**.

The owner will decide after a separate, **read-only, aggregate-only** report run by an operator. Requirements:

- read-only transaction; output is counts only; **no phone numbers, user or business identifiers, names or other
  personal data**; the output is shared, the query session is not;
- counts for all accounts and for active accounts (`users.active = true`) separately;
- buckets: **E.164** (`^\+[1-9][0-9]{6,14}$`), **international with `00`** (`^00[1-9][0-9]{6,14}$`), **national**
  (`^0[1-9][0-9]{5,13}$`), **unclassifiable** (anything else, including bare digits without a prefix);
- **national-format counts grouped by the business's known country** (`businesses.phone_country`, with `(none)` for
  businesses without one).

Reference query for the operator (not run here):

```sql
BEGIN TRANSACTION READ ONLY;

SELECT format, active, count(*) AS accounts
FROM (
  SELECT u.active,
         CASE
           WHEN u.phone_number ~ '^\+[1-9][0-9]{6,14}$'  THEN 'e164'
           WHEN u.phone_number ~ '^00[1-9][0-9]{6,14}$'  THEN 'international_00'
           WHEN u.phone_number ~ '^0[1-9][0-9]{5,13}$'   THEN 'national'
           ELSE 'unclassifiable'
         END AS format
  FROM users u
  WHERE u.phone_number IS NOT NULL AND u.phone_number <> ''
) classified
GROUP BY format, active
ORDER BY format, active;

SELECT COALESCE(b.phone_country, '(none)') AS business_country, u.active, count(*) AS accounts
FROM users u
LEFT JOIN businesses b ON b.id = u.business_id
WHERE u.phone_number ~ '^0[1-9][0-9]{5,13}$'
GROUP BY 1, 2
ORDER BY 1, 2;

ROLLBACK;
```

## 18. Deferred (Q9)

A notification on another channel after a new phone sign-in (SIM-swap mitigation) is deferred; no new notification
channel in this phase.

## 19. API versus HTML isolation (audit at `6f79bde6`)

| Claim | Evidence |
|---|---|
| Phone OTP endpoints are API-only | `Api::V1::Auth::PhoneOtpsController < Api::V1::BaseController`, JSON envelope only, routed only inside `namespace :api / :v1`. |
| A phone sign-in never authenticates HTML | No Devise `sign_in`; Warden and the Rails session never used by the phone realm (§8.4); route sweep (AC-ISO-1, AC-ISO-2). |
| HTML login is untouched | None of the HTML sign-in files is in the change list (§16). `Users::SessionsController` uses `SignInIdentifier`, `SignInResolution` and `Flags.activation_offered?`; none changes (`activation_offered?` reads only `account_activation`). |
| No HTML callback changes | `ApplicationController` and Devise configuration are not modified. API changes are confined to `Api::V1::BaseController`, `OrganizationAccess::ApiTokens`, the `/me` serializer and new files (§16). |
| Password API unchanged | `Api::V1::SessionsController` and `Auth::TokensController` are not modified. |
| Email and Google unchanged | Their controllers and services are not modified; their sessions stay Devise sessions. The masking predicate keeps email `sign_in` disclosing. |
| Logs | `phone`, `otp_code`, `challenge_token` and `captcha_token` are already filtered (`filter_parameter_logging.rb`: `:phone`, `:otp`, `:token`). |

## 20. Remaining open items (owner) — decision register (2026-12-22)

Phase B is implemented and merged (#293 `08a1318e`, #294 `372ddb84`, #295–#298; `main` `c403091f`); the readiness work and
the §2.12 flow are on PR #299 (not merged); nothing is deployed; M-P1 and M-P2 are run nowhere shared. **No item below is approved.** Each keeps the status the owner last gave it; the
recommendations are this review's, for the owner to accept or reject.

| # | Question (as recorded) | What the code and tests show | Implications | Recommendation | Alternatives | Status |
|---|---|---|---|---|---|---|
| V1–V6 | "Verification before any production deployment or activation" of the canonical origin (§8.5.1) | Since §2.13 `config/phone_sign_in.yml` trusts exactly `https://3asb.com`, independent of `APP_HOST`; specs prove exact comparison and refusal of `www.3asb.com`, HTTP, the backend host and look-alikes | Until done, D-3 condition 7 blocks deploying even the compatibility release | Operator runs the read-only checks of §8.5.1 and the [operations note](../operations/canonical_origin_3asb.md) | — | **Partly recorded (audit 2026-12-22); V1, V3, V5 not run** |
| Q4 | Production phone number formats (§17) | Non-Egyptian national numbers match only through `businesses.phone_country`; numbers whose business has no country get decoys (spec "no country for a national number") | Affected employees can't sign in by phone until their number is E.164 or their business has a country; they keep other methods | Operator runs the §17 aggregate query; the owner decides on data clean-up from the counts | Enable regardless and accept decoys for those employees | **Pending; not run** |
| R25 | Retention of user generation events (§8.12.1) | Events hold user id, generations, cause, count; append-only trigger; no deletion path exists | Rows outlive a deleted account | A (keep) until the platform audit-retention policy is decided | B (delete after a period), C (replace `user_id`) — both need an exception to append-only | **Open; nothing selected** |
| R26 | Database privileges (§8.12.2) | `PhoneSignInDatabaseGuards` refuses switch-on in Production while the role is superuser or owns a guarded table (plan §0.2); specs cover the refusal | Production activation is blocked in code until the roles programme lands | B before activation, C with the event tables | A (accept; would need removing the guard — **not done, not proposed**) | **Open; Production restriction kept** |
| R27 | Future triggers (§8.12.3) | Catalog specs T66, T68 check names and order in CI (B is effectively in place for migrations in the repository) | Hand-made Production triggers are not seen | B now (record it), C as a `bin/migrate` step | A, D | **Open** |
| SR-26 | Requests outside the phone realm can restore an HTML session after logout (security review) | Existing behaviour; control case in T86; phone-realm requests never commit the session | Not created by phone sign-in; a fix changes existing API behaviour | A separate change skipping the session commit on API requests that do not write it, with its own decision | Accept as existing behaviour | **Open; separate decision** |
| §15.3 | Timing diagnostics, required before activation | Earlier runs (kept): FAIL before and after the §6.1 fix. With the stand-in and the §2.12 flow: **PASS at 1, 3 and 5 threads**, same criteria (§15.3.2). The job channel now reveals deliverability, not accounts | Laptop, loopback, in-process jobs; Production placement differs | Owner accepts the results, or asks for a run on Production-like hardware; worker separation (W1–W4) as defence in depth | Bind at verify (structural); padded minimum time | **PASS in the diagnostic environment; owner acceptance open** |
| M-P1 | Running the migration | Merged file re-rehearsed (proposal §13); preflight and sequence written | Feature code on `main` needs it; `PendingMigrationGuard` refuses boot without it | Approve per proposal §13.7 when deploying | — | **Not approved; run nowhere shared** |
| M-P2 | Running migration `20261222100000` (§2.12; proposal §14) | Rehearsed on a disposable database: up, refusal of partial bindings, refused down while unbound rows exist, restore, idempotent up | Needed with the §2.12 code; strictly looser CHECK, no rewrite, brief ACCESS EXCLUSIVE lock (`lock_timeout` 5 s) | Approve together with M-P1, run right after it | — | **Not approved; run nowhere shared** |
| N1–N7 | Questions left by the 2026-12-22 flow decision (§2.12) | See §2.12 | — | See §2.12 | See §2.12 | N1 and N4 **resolved** by the final flow (§2.12.1); N2, N3, N5, N6, N7 **open** |
| W1–W4 | Running Solid Queue in its own container ([proposal](../operations/solid_queue_worker_separation_proposal.md)) | Production runs jobs inside the web container (`SOLID_QUEUE_IN_PUMA`) | Production infrastructure change | See the proposal | Keep jobs in Puma | **Proposal only; nothing changed** |
| www | Operator-managed redirects: `https://www.3asb.com` and `http://` → `https://3asb.com` (§2.13; O9's `www.workpulse.info` redirect still recommended) | Phone writes from `www` are refused | — | Operator applies the reviewed Nginx proposal | — | **Separate approval** |

## 21. History

- 2026-12-21: Phase A. Owner decisions recorded (code only; CG-011-D1…D5). Contract, design, isolation audit, test plan
  and open questions written. No code, configuration, migration or data changed.
- 2026-12-21: Phase A review. Q1–Q10 decided by the owner and recorded (§2.2). The shared Devise session for phone
  sign-in was rejected (Q5); §8 adds the API/HTML session-isolation requirement, facts, options, the recommended
  API-only session realm and its risks. Q1 tightened the shared-number rule and defined "active account". Q6 outbox
  safeguards, Q8 email rate limits, Q10 statement parity plus equivalence-tested timing recorded. Q4 left pending a
  read-only operator report. Documentation only.
- 2026-12-21: Option B review. Option B approved in principle; R1, R5, R6 decided and R4 proposed (§2.3). §8 rewritten:
  credential sources and precedence, source-based CSRF with a phone-session token, explicit origin and Fetch Metadata
  checks (production disables Rails' origin check), session lifecycle with existing and proposed behaviour labelled,
  `session.realm` `api_cookie`, tenant and authorization isolation, compatibility matrix, React obligations and
  acceptance tests T1–T32. Documentation only.
- 2026-12-21: Option B final decisions (§2.4): O1, O3 approved; O6 approved conditionally (§8.5.1, verification
  V1–V6); corrections O2, O4, O5 designed as audited, permanent revocations (§8.6.1) needing migration M-P1 (§13,
  separate approval); browser-only cookie restated; credential separation and token lifecycle (§8.6.2); tests
  T23, T31–T31c, T33–T36. Documentation only.
- 2026-12-21: final Phase A decisions (§2.5): M-P1 approved in principle (design only); O8, O9, O10 decided. R15
  resolved in design by durable generations (§8.6.3): global switch moved to a database row with an append-only event
  log, per-business generation advanced by trigger, issuance under shared locks, validity joined into authentication;
  M-P1 extended accordingly (needs approval). Tests T37–T49. Documentation only.
- 2026-12-21: R15 approved in principle with correction; R18 closed. §8.6.3 rewritten: challenges bound to global,
  business and user generations; verification locks switch → business → user → challenge, compares all three,
  cancels on change, creates the session from the challenge's values; triggers on the switch, `businesses` and
  `users` (raw-SQL safe); duplicate-increment analysis; sweep withdrawn. M-P1 schema completed (§13). Tests T50–T59.
  Documentation only.
- 2026-12-21: challenge binding approved in principle; R20 closed with `user_phone_session_generation_events`
  (append-only, no phone values). Trust-transition table (`legacy` ↔ `verified` does not advance); one increment and
  one event per qualifying row update, cause by precedence, for users and businesses; event-insert failure aborts the
  change. T23, T54, T57 corrected; T60–T65 added. Documentation only.
- 2026-12-21: owner approved the trust-transition rules, user event table and trigger behaviour (§2.7); R25 kept open
  (no retention chosen). §8.6.4 added: guard-then-increment rejection of direct generation writes, `zz_` naming for
  deterministic ordering (triggers not column-restricted), interactions with existing callbacks, exactly-one
  confirmation; R26, R27; tests T66–T71. Documentation only.
- 2026-12-21: **Phase A closed** (§2.8). Final adversarial review against the repository (SR-1…SR-18, security review
  document): effective-on validity (SR-1), promotion-guard placement (SR-2), stale resend (SR-3), lock-free request
  checks (SR-4), switch insert floor (SR-5), insert-only events (SR-6), immutable bindings (SR-7), schema-dump claim
  corrected (SR-8), cookie name and scope (SR-11), query-count claim (SR-15). Superseded decisions listed. M-P1
  package, security review and implementation plan (with test audit and traceability) written. R25–R27 options and
  requirements documented, still open. Tests T72–T80. Documentation only; nothing implemented or executed.
- 2026-12-21: **independent owner review, second pass** (§2.9; security review). SR-2's snapshot-and-restore design was
  shown not to work and replaced by a realm that never uses Warden or commits the Rails session. Truth table and
  transition table added; missing-row rule unified. Verification corrected to two transactions and moved behind the
  `Verification` boundary. SQL defects M1–M10 corrected in the proposal. R25–R27 kept open with fuller options; cookie
  prefix added as an open choice. Tests T59, T73, T77 corrected, T81–T97 added. Documentation only; nothing executed.
- 2026-12-21: **decision preparation, third pass** (§2.10). Request lifecycle, cookie matrix, proof and sequence diagram for
  SR-2 (§8.4.1–§8.4.5); test design (§8.14); prefix evaluation; login-CSRF option; tests T98–T104; SR-33…SR-35 added;
  SR-26 widened. Nothing approved, nothing executed. Documentation only.
- 2026-12-21: **D-1…D-5 approved and Phase A closed again** (§2.11). Statuses updated; the seven owner conditions for D-3
  written into §8.5: exact comparison, never from the request `Host` in any environment, checked first and before any
  lookup, operation table, layer table. The `__Secure-` cookie and the Rails-token login rule are marked superseded; the
  SR-2 snapshot design stays recorded as superseded. SR-26, R25–R27 open; Q4, V1–V6 pending. Documentation only.
- 2026-12-22: **Phase B merged; readiness work** (§15.3.1–§15.3.2, §20, PR #299). Timing diagnostics run on a disposable
  cluster at 1, 3 and 5 threads; failed before and after the §6.1 fix; every run's data kept. Stand-in work for
  numbers that nobody holds. M-P1 re-rehearsed. Decision register (§20) written; nothing approved there.
- 2026-12-22: **owner decision: phone first, account after** (§2.12). A code goes to every deliverable number; the
  account is looked at only after the code is verified. `unverified` numbers are promoted on sign-in; outcomes after a
  valid code as for email (§5.1). CG-011-D1/D2 superseded. Migration M-P2 written and rehearsed on a disposable
  database only (proposal §14). Worker-separation proposal written (W1–W4, no change). N1–N7 open. Not deployed;
  nothing run on a shared database; phone sign-in stays off everywhere.
- 2026-12-22: **canonical web origin `https://3asb.com`** (owner; §2.13). The production trusted origin moves from
  `https://workpulse.info` to `https://3asb.com` and is no longer tied to `APP_HOST`, which stays the backend host for
  admin pages and email links. Strict exact matching, fail-closed form check, CSRF, Fetch Metadata and cookie rules
  unchanged. Nginx redirects proposed for the operator ([operations note](../operations/canonical_origin_3asb.md)); no
  Production change made.
