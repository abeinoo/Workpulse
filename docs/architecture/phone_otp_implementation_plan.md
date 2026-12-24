# Phone sign-in — implementation plan, test audit and traceability

**Status:** **Phase A closed; Phase B authorized** (owner, 2026-12-21). Current state: §0. Migrating any shared database,
deploying, activating and merging still need separate approval.
**Inputs:** [`phone_otp_sign_in.md`](phone_otp_sign_in.md) (specification),
[`phone_otp_migration_proposal.md`](phone_otp_migration_proposal.md) (M-P1),
[`phone_otp_security_review.md`](phone_otp_security_review.md) (SR-1…SR-35).
**Baseline:** `6f79bde6`. File names are those of the repository; "new" marks files that do not exist yet.

## 0. Implementation record

Updated with each pull request. Anything not listed here is not implemented.

| Stage | State |
|---|---|
| Compatibility release (B-1) | Implemented. `Flags::PHONE_SIGN_IN`, `FlagChange` refusal, `EncryptionReadinessGuard`, `Api::PhoneCookieRealm` (refusal only), `ApiSession::REVOKE_REASONS`, `api.errors.api_session_ended` (en, ar). Runs on the current schema; no migration. Tests: `spec/requests/phone_otp_session_isolation_spec.rb`, `spec/architecture/api_phone_realm_spec.rb`, and additions to `flags_spec`, `me_spec`, `encryption_readiness_guard_spec` (T104). Results: CI of its pull request |
| M-P1 (B0) | Written, rehearsed on a disposable database (proposal §12), **run nowhere else**. Tests: `spec/db/phone_otp_sessions_migration_spec.rb`, `spec/models/phone_session_generation_triggers_spec.rb` (T23, T31, T41–T43, T45, T52, T54–T58, T60–T71, T76–T78, T81, T82, T84, T85, T103 at database level) |
| B1 Flags and switch | Implemented. `PhoneSignInSwitch`, `PhoneSignInGlobalSwitch` (`otp:phone_sign_in:{enable,disable,end_all_sessions,status}` with `REASON`, `OPERATOR`, optional `ACTOR_ID`), `Flags` reads the switch row, `FlagChange` accepts ON |
| B2 Challenge | Implemented in `Verification`: three generations stored at issue and returned in the proof, cancellation of a verified proof, quiet resend. Still free of any Identity name |
| B3 Sessions | Implemented. `CookieIssuer`, `CookieAuthenticator`, `PhoneSession` (checks at every use), `SessionLimit` |
| B4 API realm | Implemented in `Api::PhoneCookieRealm` |
| B5 Service and endpoints | Implemented. `Identity::PhoneSignIn`, `PhoneSignInAccounts`, `PhoneSignInOrigin`, six routes, OpenAPI, generated client types |
| B6 E2E profile | Implemented (`lib/deployment/e2e_profile.rb`, `e2e_outbox.rb`). Not used against any database yet |
| C Tests | T1–T104 written, except those listed under "Not done" |
| R, O | Not started; separate approvals |

**Phone sign-in is off everywhere.** M-P1 creates the switch row as disabled, no business has an override, and no provider
is configured. The B1–B6 code **needs M-P1**: the token issuer writes the new columns for every method. Never deploy it to
a database without M-P1 (`pending_migration_guard.rb` refuses to start).

### 0.1 Clarifications and deviations made while implementing

None changes an approved decision.

| Subject | What the code does |
|---|---|
| Realm header (2026-12-22) | `X-WorkPulse-Auth-Realm` puts a non-public API request in the phone realm with or without the cookie, so a browser restart (cookie gone, HTML "remember me" kept) can never answer as the HTML user. The cookie alone still enters the realm as before. A Bearer token is never used in the realm: the realm's own skip was shadowed by `BaseController#authenticate_api_token` and is now there. The realm's `verify_browser_cookie_write` was shadowed too; it was never needed, since `BaseController` checks Devise cookie writes only. The web client (3asb) must send the header |
| Undeliverable number at start | A number whose country no channel may serve gets a decoy, decided **before** a challenge is issued. A first version tried a real one first; the parity test found the extra statements |
| Undeliverable number at resend | Answers like a decoy and sends nothing |
| Parity after the start | The start is compared statement by statement (§15.3 of the specification). For resend and verify the comparison leaves out which columns an `UPDATE` sets: a decoy never held a code, so the same statement sets two columns fewer |
| `GET …/phone_otp/csrf` | Answers for a valid session even while phone sign-in is not offered (O8); without a session `404` when not offered, else `401` |
| `/me` | Reads the switch row to list the feature, so other methods can cost one more statement on this endpoint only |
| Password changed behind the triggers | Recorded as `password_changed` when only the fingerprint differs |
| Replaced session (T24) | Audited to the account it belonged to |
| Lock wait or deadlock in the second transaction | `otp.invalid`, reported; the code is spent |
| Event tables | Read by SQL in tests and by `otp:phone_sign_in:status`; no models were added (the plan expected read-only models) |
| Names and places | `end_all_sessions` instead of "disable and enable"; CSRF tests in `spec/requests/phone_otp_csrf_spec.rb`; expiry and revocation tests in `spec/requests/phone_otp_session_lifecycle_spec.rb` |

### 0.2 R26 — what was done and what is still open

The repository configures one database role for web, jobs and migrations. It owns the tables and is the bootstrap
superuser of the container ([`database-roles-least-privilege.md`](database-roles-least-privilege.md)). Such a role can disable every trigger, so
**the triggers do not protect against the application role itself**. The live server was not inspected.

Implemented: in Production, `PhoneSignInDatabaseGuards` refuses to switch phone sign-in **on** (global switch or business
override) while the connected role is, or can become, a superuser or owns a guarded table. Switching off always works.
This is a lock, not the privilege separation itself. **R26 stays open and blocks Production activation** until the roles
of the database-roles design are in place.

### 0.3 Test results

All on a throw-away PostgreSQL 16.14 (127.0.0.1:5499, cluster `phone-otp-throwaway-rehearsal`). See the pull requests for
CI.

| Run | Result |
|---|---|
| Affected suites with the finished code: every API request spec, authentication, session and OTP request specs, organization access, messaging, verification, architecture, lib, db, jobs, user and business models | 3,562 examples, 1 failure: the pinned number of API write routes (135, now 140) |
| That spec, the leakage, lifecycle, sign-in and parity specs, after the correction and with the last tests added | 223 examples, 1 failure: a new assertion of the lifecycle spec expected `403` from `GET /shifts`, which applies no permission check (existing behaviour) |
| Lifecycle spec with that assertion moved to a write | 28 examples, 0 failures |
| RuboCop (whole repository), Brakeman | no offenses, 0 warnings |
| Client types | generated, type check clean |

The complete suite was not run locally; CI runs it on each pull request.

### 0.4 Not done

- Privilege spec for SR-9 and SR-29: after R26.
- Open: R25, R26, R27, SR-26. Pending: Q4, V1–V6 (register: specification §20).

### 0.5 Readiness work (2026-12-22, branch `feature/phone-otp-readiness`)

| Item | State |
|---|---|
| Timing diagnostics (§15.3) | Run on the disposable cluster (method §15.3.1, results §15.3.2); every run kept. Before and after the §6.1 fix: **FAIL** (held vs unheld gap; delivery-job tail). With the stand-in and the §2.12 flow: **PASS at 1, 3 and 5 threads** with the unchanged criteria. Owner acceptance of the results is open |
| §6.1 fix | `PhoneSignIn#start` asks deliverability for every number; `Verification.issue` repeats, for a phone sign-in decoy, the channel routing and the destination encryption a real start does, and discards them. No query, write or answer changes. Spec: `phone_sign_in_spec.rb` ("does the same deliverability and encryption work …") |
| M-P1 review | Merged file re-rehearsed; preflight, lock risk, rollback limits, sequence and approval checkpoint: proposal §13. **Not run anywhere shared** |
| Decision register | Specification §20; nothing approved there. The §2.12 flow decision (owner, 2026-12-22) is recorded in §2.12 with N1–N7 open |
| §2.12 flow (phone first, account after) | Unbound real codes for numbers no eligible account holds (stand-in work keeps the lookup equal); outcomes after a valid code (§5.1); atomic `unverified` → `verified` promotion in the verification transaction (the trust trigger bumps the user generation; the session takes the new value); `legacy` unchanged (N4). Migration **M-P2** (`20261222100000`, proposal §14), rehearsed on a disposable database only. No new endpoint; `verify` answers `422 auth.<outcome>` with `next_steps` like email |
| Worker separation | Proposal only: [`docs/operations/solid_queue_worker_separation_proposal.md`](../operations/solid_queue_worker_separation_proposal.md) (W1–W4); nothing changed |
| T86 / E2E (§15.4) | 3asb `feature/phone-otp-sign-in`, `e2e/phone-sign-in.spec.ts`, against Rails `test` + E2E profile on the disposable cluster. First run (before §2.12): 3 of 3 passed. **After §2.12 (2026-12-22): 4 of 4 passed**: an unknown number gets the same screen and a real code; after it, `422 auth.no_account` with Join (`/join`) and Create (not available yet), no cookie, no realm; sign-in, cookie `HttpOnly`/`SameSite=Strict`, realm header on `/me`, reload, sign-out with the phone token; realm kept on `401 auth.api_session_ended`. A temporary (not committed) check with phone switched off in that database: a real 404 leads to the password step after one request; 500, 503 and 429 show an error and never the password |

**Behaviour of the compatibility release worth knowing**

- An API request with the phone cookie gets `401 auth.api_session_ended` in the standard envelope, on legacy-contract
  controllers too, because the client needs the code. It carries no session `Set-Cookie`.
- The same answer is given to an API request that sends the header `X-WorkPulse-Auth-Realm` (value `api_cookie`; any
  value counts), **with or without the cookie** (follow-up of 2026-12-22). A browser drops the session-only phone cookie
  when it restarts, while the HTML "remember me" cookie survives; without the header the web client's next request would
  be answered as the HTML user. The header is not a credential: it can only lead to the phone session or a refusal. A
  Bearer token is ignored on such a request; public actions and HTML pages ignore the header.
- No `Origin` check is made yet: the only effect of such a request is to clear a cookie that this release cannot use, and
  `SameSite=Strict` keeps other sites from sending it.
- `FlagChange` refuses ON with an `ArgumentError`, before any write or audit entry.
- The database still refuses the three new revocation reasons until M-P1 runs. Nothing writes them.

## 1. Phase overview

| Phase | Scope | Depends on | Owner approval needed to start |
|---|---|---|---|
| **B-1** | Compatibility release (D-5, §4.1): flow name known but off, phone cookie refused, boot guard, revocation reasons | V1–V6 before its production deployment | Phase B |
| **B0** | M-P1 migration file + migration spec, disposable-database rehearsal | B-1; in Production, B-1 deployed first | Phase B authorization **and** approval to write M-P1; separate approvals to run it on Development and on Production |
| **B1** | Generation model layer: switch model and task, flags, read-only generation attributes | B0 (on the test DB) | Phase B |
| **B2** | OTP challenge integration: generation binding, phone verification transaction, resend rule, masking | B1 | Phase B |
| **B3** | Session infrastructure: cookie credential, authenticators, refresher, revoker, lifetimes | B1 | Phase B |
| **B4** | API realm: credential source, CSRF / Origin / Fetch Metadata, request-local identity without Warden, session never committed, logout exclusion, canonical origin, `/me` | B3 | Phase B |
| **B5** | Phone sign-in service, controller, routes, rate limits, OpenAPI, i18n | B2, B4 | Phase B |
| **B6** | E2E profile (test-only outbox, Q6 safeguards) | B5 | Phase B |
| **C** | Security, concurrency, parity and regression test campaign | B0–B6 | Full suite run needs owner approval (memory rule) |
| **R** | 3asb React integration (separate repository) | B5 merged | Separate approval (3asb) |
| **O** | Rollout and operations: M-P1 execution, V1–V6, R26 roles, enabling the switch | B–C, R | Each step separately (Production) |

## 2. Backend phases

### B0 — M-P1 migration

- **Files:** `db/migrate/<ts>_add_phone_sign_in_sessions_and_generations.rb` (new); `db/schema.rb` (regenerated on the
  disposable database only, triggers appended by the existing initializer); `spec/db/phone_otp_sessions_migration_spec.rb`
  (new); `spec/models/durable_audit_database_guards_spec.rb` (exact trigger list updated);
  `docs/architecture/tenant-ownership.yml` (four new tables, SR-25);
  `docs/architecture/phone_otp_migration_proposal.md` (SQL log of the rehearsal appended).
- **Acceptance:** proposal §4 SQL reproduced exactly; idempotent re-run; `down` only in state A (proposal §8);
  existing-row behaviour of proposal §5; no change to `config/initializers/schema_dumper_database_guards.rb`.
- **Focused tests:** the migration spec; T44, T45, T55, T56, T64, T66, T67, T76–T78, T81, T82, T84, T85 at model level.
- **Regression:** `durable_audit_database_guards_spec`, `spec/architecture/otp_token_foreign_key_index_spec.rb`,
  `spec/architecture/deployment_migration_separation_spec.rb`, token and verification specs.
- **Gate:** the SQL has never been parsed by PostgreSQL. The disposable-database rehearsal must pass before approval to
  run it anywhere else is requested.
- **Risks:** R17, R21, R31; long `VALIDATE` on large tables (measure P1 first).

### B1 — Generation model layer

- **Files:** `app/models/phone_sign_in_switch.rb` (new, read-only except the task's `update!`), event models (new,
  `readonly?` true); `app/models/user.rb`, `app/models/business.rb` (`attr_readonly :phone_session_generation`);
  `app/services/organization_access/identity/flags.rb` (`phone_sign_in` in `FLOWS`; `global(:phone_sign_in)` reads the
  switch row uncached; missing row refuses everything, override-on businesses included; phone-channel requirement); `lib/tasks/otp.rake` (`otp:phone_sign_in:global[on|off]`
  with `REASON`, `OPERATOR`, `ACTOR_ID` → `SET LOCAL workpulse.*`; refuses enable unless `EncryptionReadiness.ready?`);
  `spec/support/phone_sign_in_switch_helpers.rb` (new; creates the row in specs).
- **Boot guard (SR-34):** `EncryptionReadinessGuard.features` calls `Flags.global` for every flow at boot
  (`encryption_readiness_guard.rb:25`). A database-backed phone flag there would query a table that may not exist yet and
  stop `bin/migrate` itself. The phone flow must be left out of that list; the enable task checks encryption instead.
- **Rules:** row locks through `Model.lock(…)`, never a hand-written locking `SELECT` (query cache). The task offers
  "disable" and "end all sessions" (enable and disable in one transaction) as separate operations. Since D4
  (2026-12-24) it states that the global OFF stops every business, override ON included (SR-31 resolved). `phone_sign_in` is already in
  `FLOWS` from the compatibility release (D-5).
- **Acceptance:** D3 precedence unchanged for every other flow; `phone_sign_in` absent from `config/otp.yml`;
  effective-on rule of SR-1.
- **Tests:** `flags_spec` (extended), T37, T44, T46, T72, T83, T96, T97.
- **Risks:** R19, R31.

### B2 — OTP challenge integration

- **Boundary (SR-23):** `spec/architecture/verification_boundary_spec.rb` forbids `User`, `Business` and
  `OrganizationAccess` in verification files. Eligibility, generation reads, locks and comparisons therefore live in
  `identity/phone_sign_in.rb` (B5); this phase adds only neutral features.
- **Files:** `app/services/verification.rb` (three opaque integers stored at issue and returned in `Proof`; cancel one
  verified proof with a given reason; resend option "do not deliver" that stores an already failed delivery state;
  `undisclosed?` includes phone `sign_in`); `app/models/verification/challenge.rb` (attributes, reason);
  `app/services/organization_access/identity/anonymous_challenge.rb` (phone decoy shape, `NULL` values).
- **Transactions:** `Verification.verify` keeps its own committed transaction (T1). The caller opens T2 (spec §8.6.3).
- **Acceptance:** email sign-in and every other purpose keep the same statements, order and answers; wrong codes run the
  same statements for decoy and real challenges (Q10); boundary spec unchanged and green.
- **Tests:** T50–T52, T59, T74, T85, T93, `verification_*_spec` (all), `email_sign_in_concurrency_spec`, parity spec.
- **Risks:** R23.

### B3 — Session infrastructure

- **Files:** `app/services/organization_access/api_tokens.rb` (cookie prefix `wpc_`, cookie digest key, phone
  fingerprint variant, CSRF key); `api_tokens/issuer.rb` (`sign_in_method`, `transport`, generations from the
  challenge, metadata, `replaced_by_login` via `Revoker` for an existing phone cookie); new
  `api_tokens/cookie_issuer.rb`, `api_tokens/cookie_authenticator.rb`; `api_tokens/authenticator.rb` and
  `refresher.rb` (`transport = 'bearer'`; for phone sessions: plain-read generation and effective-on checks, phone
  fingerprint); `api_tokens/revoker.rb` (reasons); `app/models/api_session.rb` (`REVOKE_REASONS`, `TRANSPORTS`).
- **Acceptance:** Bearer behaviour of other methods unchanged (statements and answers); cookie sessions have no
  refresh token; sliding idle only for cookies; no row locks at request time (SR-4).
- **Tests:** T13, T14, T21, T22, T24, T25, T29, T33, T34, T40, T47, T75; `token_*_spec`, `api_token_retention_job_spec`,
  `admin/api_sessions_spec`, `user_account_change_hooks_spec`.
- **Risks:** R14, R22.

### B4 — API realm, CSRF and isolation

- **Files:** new `app/controllers/concerns/api/phone_cookie_realm.rb` (credential source resolved lazily and once;
  `current_user`, `user_signed_in?`, `authenticate_user!`, `ensure_active_user` answered from the request-local
  principal for `phone_cookie`, `super` otherwise; `session_options[:skip] = true` at the entry of `process_action`; included
  after `Api::ErrorHandling`; `sign_in`,
  `sign_out`, `bypass_sign_in`, `reset_session` raise under this source; the two fixed action lists);
  `app/controllers/api/v1/base_controller.rb` (includes it; source-based CSRF; Origin and Fetch
  Metadata first, before any lookup (D-3, spec §8.5);
  `401 auth.api_session_ended` with cookie clearing); `app/controllers/concerns/api/request_context.rb` (log actor from
  the credential source); `app/services/organization_access/identity/public_urls.rb` or a new `CanonicalOrigin`
  (one configured value, never from the request; in Production only `https://3asb.com`, §2.13; formerly `https://workpulse.info`); `app/serializers/api/v1/me_serializer.rb` (`realm` from source);
  `config/locales/{en,ar}.yml` (message for `auth.api_session_ended`).
- **Forbidden:** any Warden call, snapshot or restoration for the phone source (SR-2). Bearer code path unchanged.
- **Implementation order:** T1, T73, T86–T92 (design: spec §8.14) are written first and must fail against a naive `warden.set_user` version.
- **Not changed:** `ApplicationController`, Devise, `Users::*`, HTML routes and views, `Api::V1::SessionsController`,
  `CsrfTokensController`.
- **Acceptance:** the seven D-3 conditions (spec §2.11); D-2 cookie requirements (§8.12.4); AC-ISO-1…6; F7 behaviour for Devise cookie writes byte-identical.
- **Tests:** T1–T12, T15–T20, T30, T32, T35, T36, T73, T79, T80, T86–T92, T98–T102; `cookie_csrf_spec`, `login_csrf_spec`,
  `login_csrf_rotation_spec`, `csrf_token_spec`, `sessions_spec`, `me_spec`, `cross_business_authorization_spec`,
  `authorization_enforcement_spec`, every API request spec (regression).
- **Risks:** R3 (highest regression surface).

### B5 — Phone sign-in service and endpoints

- **Files:** new `app/services/organization_access/identity/phone_sign_in.rb`; new
  `app/controllers/api/v1/auth/phone_otps_controller.rb`; `config/routes.rb` (six routes under `api/v1`);
  `docs/api/openapi.yaml` (six operations, `realm` enum, error code); `config/locales/{en,ar}.yml`.
- **Verification:** `phone_sign_in.rb` runs T1 then T2 (spec §8.6.3): switch → business → user → challenge locks, short
  `lock_timeout`, comparison on the locked rows only, session with the challenge's generations.
- **Acceptance:** §4 contract; §5 eligibility incl. Q1 and O10; §11 rate limits (Q8); no `auth.*` outcome; `no-store`.
- **Tests:** service spec, request spec, parity spec, T26–T28, T48, T49, T53, T94, T95; `openapi_spec`, i18n parity, boundary specs
  (`otp_identity_boundary_spec`).
- **Risks:** R30; Q4 (national-format numbers get decoys).

### B6 — E2E profile

- **Files:** `config/environments/test.rb`, `config/database.yml` (test), `app/services/messaging/adapters/fake.rb`
  (outbox behind `WORK_PULSE_E2E=1` and DB name `work_pulse_3asb_e2e`), `.gitignore`.
- **Acceptance:** Q6 safeguards table (spec §14).
- **Tests:** E2E profile spec; leakage spec.

## 3. React phase (3asb-web, separate repository)

| Item | Detail |
|---|---|
| Files (expected) | `packages/api/src/schema.d.ts` (regenerated from OpenAPI), phone sign-in feature module, session/identity provider, CSRF header handling, `e2e/` Playwright specs |
| Contract | spec §8.11: show `/me` identity and realm; on `401 auth.api_session_ended` drop cached data and re-read `/me`; phone logout calls only `DELETE /phone_otp/session`; send the phone CSRF token on writes while realm is `api_cookie` |
| Acceptance | Mixed identities (A HTML, B phone) never confused; no delivery status shown; Arabic and English copy |
| Tests | Playwright against real Rails (E2E profile), outbox-based code retrieval; `npm run verify` |
| Approval | 3asb change approval; no merge without owner |

## 4. Rollout and operations

| Step | Owner approval | Notes |
|---|---|---|
| M-P1 on Development | yes | `bin/migrate`; never automatic (memory rule) |
| M-P1 on Production | yes, separate | P1–P5 first; maintenance window; backup |
| V1–V6 | yes (operator) | **before any production deployment**, compatibility release included (D-3); read-only; results recorded in spec §8.5.1 |
| `www` → apex redirect | yes (operator, infrastructure) | O9 |
| Database roles (R26) | yes | database-roles design P0 pack |
| Enable switch | yes | `otp:phone_sign_in:global[on]`, or per-business override via `FlagChange` |
| Monitoring | — | logs `api.phone_cookie_*`, switch and generation events, `auth.api_session_ended` rate |

### 4.1 Release sequence (SR-21, SR-33, SR-34) — APPROVED (D-5); state: §0

Every release below is application code or schema and therefore belongs to Phase B. **None is authorized.**

| Release | Contains | Condition to continue |
|---|---|---|
| **0** (today) | No knowledge of phone sign-in | **V1–V6 complete** (D-3 condition 7) |
| **1 Compatibility** | `phone_sign_in` in `FLOWS`; the flow is **always off** (no database read); `FlagChange` accepts OFF or unset, refuses ON; boot guard skips the flow; an API request in the phone realm (spec §8.4.1) is answered `401 auth.api_session_ended` and the cookie cleared, never treated as the HTML user; the three new revocation reasons are known | Running in Production and stable. **From here on, never roll back below release 1** |
| **2 Schema** | Release 1 plus the M-P1 file and `db/schema.rb`. Order: build image → approved `bin/migrate` → replace web | P1–P5, backup, rehearsal, owner approval |
| **3 Feature** | Phase B code, global switch OFF, no business ON | All processes on release 3; Phase C tests passed; V1–V6 still valid |
| **4 Enable** | No code. One business ON first, then wider | Owner decision |

Visible change in release 1: `/me` lists `features.otp.phone_sign_in: false` (allowed by the OpenAPI schema, which accepts
any flow name).

| Situation | What happens | Safe? |
|---|---|---|
| Release 0 or 1 code, **new** schema | New columns take defaults; old code never writes them. Business and phone edits advance generations and write events. Old processes can show brief "cached plan" errors until restarted (proposal §7) | Yes; restart soon after migrating |
| Release 2 or 3 code, **old** schema | The web server refuses to start (`pending_migration_guard.rb`); the previous container must keep running. `bin/migrate` must still start: SR-34 | Yes, if SR-34 is respected |
| Releases 2 and 3 together, switch OFF | No phone session can be created | Yes |
| Releases 2 and 3 together, switch **ON** | Release 2 answers phone requests with `401` and clears the cookie, so users are signed out at random | Safe but broken: **never enable during a rollout** |
| Release 0 and 3 together, switch ON | Release 0 ignores the phone cookie and **acts as the HTML user**: reads return A's data to B's screen; browser writes fail the CSRF check (SR-33) | **No.** Release 1 prevents it |

**Rollback from release 3 after phone sessions exist:**

1. With release 3 still running: global switch OFF. `G` advances and all phone sessions are revoked and recorded.
2. Since D4 (2026-12-24) the global OFF stops every business, override ON included; no per-business step is needed.
3. Record the current overrides.
4. Deploy release 2, which has release 1 behaviour and the migration file. Release 1 also runs on the new schema. Overrides
   are kept because `FLOWS` contains the key; phone cookies get `401`; phone Bearer tokens fail (revoked, and the
   fingerprint differs).
5. Never run `down`, delete events or lower a generation (proposal §8).
6. To return: deploy release 3, compare overrides with step 3 and the `otp_flow_changed` audit entries, then enable. A
   business still ON becomes active **as soon as release 3 runs**, even with the global switch OFF. Old sessions stay
   invalid.

**Release 0 must not run again (D-5: never roll back below the compatibility release).** If it ever happens by mistake: do
step 1 first, change **no** OTP flow override while it runs (that write drops
the phone key), and expect the SR-33 behaviour. Return to release 1 or later before anything else.

## 5. Test audit (T1–T104)

**This table is the plan. What exists is recorded in §0.**

Legend: **E** existing spec covers it unchanged; **M** existing spec must be modified; **N** new spec;
**2C** two database connections (`spec/support/otp_two_connections.rb`, truncating); **SQL** raw SQL; **OB** needs the
test-only outbox / E2E database; **CI** catalog query.

| Test | Area | Spec | Kind | 2C | SQL | OB |
|---|---|---|---|---|---|---|
| T1–T4 | HTML isolation, route sweep | `spec/requests/phone_otp_session_isolation_spec.rb` | N | | | |
| T5–T11 | CSRF / Origin / Fetch Metadata | `spec/requests/api/v1/security/phone_cookie_csrf_spec.rb` | N | | | |
| T12, T13 | source precedence, prefixes | isolation spec | N | | | |
| T14 | Bearer suite | `token_authentication_spec`, `token_refresh_concurrency_spec`, `token_remediation_spec` | E | (existing 2C) | | |
| T15 | Devise cookie writes | `cookie_csrf_spec`, `csrf_token_spec` | E | | | |
| T16, T17 | email / Google / login / csrf with phone cookie | `email_otp_sign_in_spec`, `google_sign_in_spec`, `sessions_spec` | M (add cookie-present cases) | | | |
| T18–T20 | logout isolation | isolation spec | N | | | |
| T21 | expiry | `spec/services/organization_access/api_tokens/cookie_authenticator_spec.rb` | N | | | |
| T22 | revocation paths | `admin/api_sessions_spec`, `user_account_change_hooks_spec` | M | | | |
| T23 | contact change | `spec/models/phone_session_generation_triggers_spec.rb` | N | | yes | |
| T24, T25 | replacement, session limit | issuer spec | N | | | |
| T26–T28 | tenant / permission | `cross_business_authorization_spec` | M (phone-cookie variant) | | | |
| T29, T30 | integrity, unknown cookie | cookie authenticator spec | N | | | |
| T31, T31a–T31c | feature / business endings | triggers spec | N | | yes | |
| T32 | `/me` realm | `me_spec` | M | | | |
| T33, T34 | credential separation, token lifecycle | token specs + cookie specs | M + N | T34 partly | | |
| T35, T36 | canonical origin, native client | phone cookie CSRF spec | N | | | |
| T37–T40 | global switch, races, stale insert | `spec/services/organization_access/identity/phone_sign_in_concurrency_spec.rb` | N | T38 | T40 | |
| T41–T45 | business endings, failures, absent row, append-only | triggers spec | N | | yes | |
| T46 | enable without encryption | task spec | N | | | |
| T47 | query count | `QueryCounter` (spec/support/query_counter.rb) | N | | | |
| T48 | inactive business decoy | parity spec | N | | | |
| T49 | O8 | cookie authenticator spec | N | | | |
| T50–T52 | stale challenges | phone sign-in service spec | N | | T51, T52 | |
| T53 | concurrent verify vs disable | concurrency spec | N | **yes** | | |
| T54–T58 | raw SQL, direct writes, fail-closed, duplicates, failures | triggers spec | N | | yes | |
| T59 | wrong-code parity (T1 only) | parity spec | N | | | |
| T60–T65 | trust transitions, events | triggers spec | N | | yes | |
| T66 | trigger catalog | triggers spec | N | | | | 
| T67–T71 | direct writes, ordering, interactions, exactly-one | triggers spec | N | | yes | |
| T72–T80 | review additions (spec §8.13) | as noted there | N | T75 | T76–T78 | |
| T81, T82, T84 | NULL-safe CHECKs, unreadable settings, migration steps | migration spec, triggers spec | N | | yes | |
| T83, T96, T97 | truth table and transitions, one-transaction cycle, rollback override loss | `flags_spec` (M), concurrency spec | M + N | T83, T96 | yes | |
| T85 | tenant registry, verification boundary | `tenant_ownership_registry_spec`, `verification_boundary_spec` | E (registry file changes) | | | |
| T86–T91 | session never committed, exceptions, early `current_user`, action lists, forbidden calls, request log | isolation spec; `spec/architecture/api_phone_realm_spec.rb` | N | | | |
| T86 (browser) | slow API response after HTML logout | 3asb Playwright, two pages | N | | | **yes** |
| T92 | Google link with mixed identities | `google_link` request spec | M | | | |
| T93–T95 | in-flight delivery, lock wait, stop between T1 and T2 | concurrency spec | N | T94 | | |
| T98, T99 | halted before the realm callback, sign-in without `/auth/csrf` | isolation spec; phone cookie CSRF spec | N | | | |
| T100–T102 | HTML ignores the cookie, static check, set and clear attributes | isolation spec; `api_phone_realm_spec` | N | | | |
| T103 | business deletion refused | triggers spec | N | | yes | |
| T104 | compatibility release | `flags_spec`, `me_spec`, `encryption_readiness_guard_spec` (M); isolation spec | M + N | | | |
| E2E (§15.4) | browser A + B, phone sign-in via outbox | 3asb Playwright | N | | | **yes** |

Tests that need the dedicated E2E database: only the 3asb Playwright run (Q6). Every other test runs on
`work_pulse_test` (transactional, or truncating with the empty-database guard for 2C).

## 6. Traceability matrix

| Decision | Spec section | Implementation | Tests |
|---|---|---|---|
| Code only (CG-011) | §2.1, §4 | B2, B5 | service, request specs |
| D1 decoys, no delivery status | §6, §10.4 | B2, B5 | parity spec, T59 |
| D2 trust states | §5 | B5 | service spec, T60 |
| D3 global + overrides | §7 | B1 | `flags_spec`, T72, T83 |
| D4 E.164, shared numbers | §5 | B5 | service spec |
| D5 E2E retrieval | §14 | B6 | E2E profile spec |
| Q1 shared active holders | §5 | B5 | parity spec |
| Q2 channel | §4.1, §10.2 | B5 | request spec |
| Q3 no status endpoint | §10.4 | B5 | request spec |
| Q4 national formats | §17 | — (pending report) | — |
| Q5 HTML never authenticated | §8 | B4 | T1–T4 |
| Q6 outbox safeguards | §14 | B6 | E2E profile spec |
| Q7 no activation signal | §12 | B5 | request spec |
| Q8 rate limits | §11 | B5 | request spec |
| Q9 notification deferred | §18 | — | — |
| Q10 parity | §15.3 | B2, B5 | parity spec, T47, T59 |
| Option B, R1 | §8.2–§8.4, §8.11 | B4, R | T1, T18–T20 |
| R4 `api_cookie` realm | §8.7 | B4 | T32 |
| R5 logout | §8.6 | B4 | T18–T20 |
| R6 switch dependency | §8.10 | B1, B4 | T49 |
| O1 lifetimes | §8.6 | B3 | T21 |
| O2 contact change | §8.6.1, §8.6.3 | B0, B3 | T23, T52, T54 |
| O3 error code, realm | §8.4, §8.7 | B4 | T30, T32 |
| O4 / O10 business | §5, §8.6.1 | B0, B5 | T31b, T41, T48 |
| O5 feature off | §8.6.1, §8.6.3 | B0, B1 | T31, T31a, T37, T42 |
| O6 / O9 canonical origin | §8.5.1 | B4, O | T35 |
| O8 encryption / channel | §8.6.1 | B3 | T49 |
| M-P1 schema | §13, proposal | B0 | migration spec |
| R15 generations, challenge binding | §8.6.3 | B0, B2, B3 | T37–T45, T50–T53 |
| R18 user generation | §8.6.3 | B0 | T52, T54 |
| R20 user events | §8.6.3 | B0 | T61–T64 |
| Trust transitions | §8.6.3 | B0 | T54, T60 |
| One increment, one event | §8.6.3, §8.6.4 | B0 | T57, T61, T62, T65, T70 |
| Trigger contract | §8.6.4 | B0 | T66–T71 |
| Browser-only cookie | §8.5 | B4 | T8, T36 |
| Credential separation | §8.6.2 | B3 | T13, T33, T34 |
| SR-1…SR-18 corrections | review | B0–B4 | T72–T80 |
| D-1 request-only identity (SR-2) | §2.9, §8.4 | B4 | T73, T86–T92 |
| SR-19…SR-32 corrections | review | B0–B5 | T81–T97 |
| D-2 `__Host-` cookie | §8.12.4 | B4 | T79, T100–T102 |
| D-4 business event foreign key | proposal §2.7.1 | B0 | T85, T103 |
| D-5 compatibility release | §4.1 | B-1 | T104 |
| D-3 exact Origin (seven conditions) | §2.11, §8.5 | B4, B5 | T4, T7–T9, T35, T36, T99 |
| R25 / R26 / R27 (open) | §8.12 | — / O / B0 (T66) | T66 for R27 |
