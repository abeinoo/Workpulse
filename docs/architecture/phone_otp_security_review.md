# Phone sign-in — security and concurrency review

**Scope:** the design in [`phone_otp_sign_in.md`](phone_otp_sign_in.md) and the M-P1 SQL in
[`phone_otp_migration_proposal.md`](phone_otp_migration_proposal.md), against the repository at `6f79bde6`.
**Second pass** (independent owner review) with **third-pass additions** (decision preparation), both 2026-12-21. It replaces the first-pass text; first-pass
conclusions that proved wrong are named under each finding and listed in §4.
**Method:** reading source, schema, specs, installed gems (warden 1.2.9, devise 5.0.4, rack-session 2.1.2,
actionpack 8.1.4.1) and documentation. No SQL, test, database or Production access. **Nothing here has been proved by
execution**; every regression test named below still has to be written.

**Owner decisions D-1…D-5 were approved on 2026-12-21** (spec §2.11) and Phase A is closed. *Corrected in design* below means
approved on paper only: nothing is implemented, and T1–T104 are neither written nor run.

**Status words.** *Verified*: the claim holds in existing code, by reading. *Corrected*: the document was wrong or
incomplete and has been changed; the design is not yet implemented. *Open*: an owner decision or a prerequisite outside
this work remains.

## 0. State after implementation (2026-12-21)

The review below is kept as written before the code existed. Since then:

- The code follows every *Corrected* finding; tests T1–T104 are written and run, except those in
  [plan](phone_otp_implementation_plan.md) §0.4. Results: plan §0.3.
- M-P1 was parsed, rehearsed and tested on a disposable PostgreSQL 16 (proposal §12).
- The race and isolation tests have controls: without the locks, the generation comparison or the phone cookie, the unsafe
  outcome appears.
- **Found by the parity test and fixed:** starting with a number that no channel may deliver to ran extra statements when an
  eligible account held it, which could reveal the account by timing.
- **Still open:** SR-9 and SR-29 (R26: Production switch-on is refused in code, privileges are not separated), SR-12
  (inherent), SR-26 (existing behaviour, not changed; a control test shows it), R25, R27.

## 1. Verdicts

| Subject | Verdict |
|---|---|
| SR-1 | The rule is right and matches CG-011-D3. Three gaps around it were corrected (SR-1, SR-20, SR-21). |
| SR-2 | **The first-pass design was unsafe and is withdrawn.** The replacement is approved (D-1); it still needs proof by tests. |
| SR-3…SR-18 | SR-3, SR-6, SR-14, SR-18 contained wrong claims (corrected). SR-11 is superseded by D-2 (SR-28). SR-9 stays open. The others hold. |
| M-P1 SQL | Ten defects or omissions, M1–M10 (proposal §11). Corrected on paper; the SQL has never been parsed by PostgreSQL. |

| Status | Findings |
|---|---|
| Open | SR-9 (R26), SR-12 (inherent), **SR-26** (existing behaviour), SR-29 (R26) |
| Corrected in design, owner-approved | SR-2 (D-1), SR-11 and SR-28 (D-2), SR-35 (D-3), SR-25 (D-4), SR-21 and SR-33 (D-5) |
| Corrected | SR-1, SR-3 to SR-8, SR-13 to SR-15, SR-18 to SR-20, SR-22 to SR-24, SR-27, SR-30 to SR-32, SR-34 |
| Verified / documented | SR-10, SR-16, SR-17 |

## 2. SR-1 and SR-2

### SR-1 — Effective enablement and generations

- **Severity:** High
- **Evidence:** `Flags.switched_on?` returns the global value when the override is `nil`, otherwise `override == true`
  (`flags.rb:23-26`); overrides are read from `businesses.settings` (`business.rb:266-276`). This yields exactly the
  required table:

| Global | Override | Result | Path |
|---|---|---|---|
| OFF | unset | OFF | `override.nil?` → global |
| OFF | ON | ON | `true == true` |
| ON | unset | ON | `override.nil?` → global |
| ON | OFF | OFF | `false == true` |

- **Found in this pass:** the rule was right in §8.6.3, but §8.6.1 still said "global switch on", and §7.1 said a missing
  switch row "counts as off", which with the truth table would have left override-ON businesses **on** without any `G`.

| Point checked | Result |
|---|---|
| Four concepts kept apart (default, effective, `G`, `B`) | Yes, spec §7.2 |
| Global OFF with override ON | New sign-ins work; sessions and challenges from before the switch-off are refused (`G` advanced) |
| Global OFF → ON, override ON → OFF → ON | Old sessions never revive: every effective ON → OFF advances `G` or `B` |
| Override removed while global is ON | `B` advances although phone sign-in stays on; ends more than needed, fails closed |
| Challenge at issue, verify, session creation, each request, refresh | Each uses the effective rule and all three generations |
| Missing row / unreadable state | Refuses everything |
| Several processes | The switch and generations are database reads; only YAML is memoized, and the phone flag is not in YAML |
| Query cache | Locked relations bypass it (`query_cache.rb:266-268`); raw SQL strings do not, so the spec requires `Model.lock` |
| Other flows | `FLOWS` gains one entry; precedence for email and the rest is unchanged |
| Emergency stop | Global OFF **is** one for every business since D4, 2026-12-24 (SR-31 resolved) |

- **Failure scenario:** (first pass) every override-ON business refused while global is OFF; (this pass) a lost switch row
  leaving override-ON businesses working without a generation check.
- **Required correction:** done in spec §7.1, §7.2, §8.6.1.
- **Regression test:** T72, T83.
- **Status:** Corrected.

### SR-2 — HTML and phone API isolation

- **Severity:** High
- **First-pass design (withdrawn):** `warden.set_user(B, store: false)`, a snapshot of the Warden session key in "the first
  prepended callback", and restoration in `after_action` / `ensure`.
- **Evidence that it fails:**

| # | Evidence | Consequence |
|---|---|---|
| a | `rack-session` commits whenever the session was loaded (`abstract/id.rb:350-357`) and the cookie store writes the whole cookie again. `set_locale` reads `session[:locale]` (`application_controller.rb:29-30`); `api_log_actor` loads it through Warden (`request_context.rb:26-31`). | A phone API response rewrites the HTML session cookie even when nothing changed. Restoring a snapshot writes the same stale content. |
| b | `Warden::Proxy#set_user` runs `after_set_user` hooks even with `store: false` (`proxy.rb:170-194`). For an inactive user Devise calls `warden.logout`, then `throw :warden` (`hooks/activatable.rb`). | Session key removed; the callback chain is left abnormally. |
| c | `logout` runs `before_logout` → `forget_me`, which deletes the remember-me cookie and saves the user (`hooks/forgetable.rb`, `controllers/rememberable.rb:30-34`, `models/rememberable.rb:58-63`). | A cookie and a database write that no session snapshot covers. |
| d | A subclass's `prepend_before_action` runs before the base one (`otp_responses.rb:19`). | "First callback" cannot be guaranteed. |
| e | `authenticate_user!` for the legacy contract calls Devise's `warden.authenticate!` (`error_handling.rb:59-64`). | Without an override, a phone request could be answered as the HTML user. |

- **Failure scenario (a):** A is signed in to the HTML pages, B in the React app, same browser. React sends a slow API
  request. A signs out of HTML. The API response then arrives with the old session cookie: **the browser is signed in as A
  again**, on a computer A believes was signed out.
- **Required correction:** spec §8.4. The phone realm holds its identity in the request only, never calls Warden or
  Devise, and sets `session_options[:skip]` at the entry of `process_action`, so the session cookie is never written.
  Lifecycle, middleware table, proof and diagram: spec §8.4.1–§8.4.5.

| Point checked in the new flow | Result |
|---|---|
| Valid phone cookie + HTML session A | `current_user` = B in the API; no `Set-Cookie` for the session; HTML stays A |
| Invalid phone cookie + A | `401`, no fallback to A, session cookie not written |
| Inactive B | Refused by the authenticator; no Devise hook can run because Warden is not used |
| Exception, `throw`, early render, `rescue_from`, streaming | Nothing to restore; `skip` stays set |
| Concurrent HTML sign-in, logout or locale change | Cannot be overwritten by a phone response |
| Subclass callback running first | Lazy resolution gives B regardless of order |
| `sign_out` / `sign_in` / `reset_session` in API code | Raise under the phone source |
| `/auth/logout` | Public list: ends A only (`sessions_controller.rb:47`), never B |
| HTML controllers | Do not include the realm; the cookie is never read there |
| Bearer, Devise-cookie, email, Google, password | `super` / unlisted code path, unchanged |
| Device API (`BiometricBaseController`) | Inherits `ActionController::API`; unaffected |

- **Limit of the claim:** it covers phone-realm requests only. Other requests keep the existing weakness (SR-26), but phone
  sign-in no longer calls `GET /auth/csrf` (D-3).
- **What is still not proved:** the concern is not written. The protection depends on `skip` being set on every path and
  on every API controller inheriting `BaseController`; T86–T91 check this. It also depends on the cookie session store.
- **Regression test:** T1–T4, T18–T20, T73, T86–T92 (design: spec §8.14), T98.
- **Status:** Corrected in design; approved D-1. Not implemented, not tested.

## 3. Findings SR-3 to SR-35

### SR-3 — Resend of a stale challenge

- **Severity:** Medium
- **Evidence:** `Verification.resend` checks only the challenge.
- **Failure scenario:** A code is sent after a disable, or to a number that left the account.
- **Correction:** Generation and availability check at resend; a stale row is stored as not deliverable (`deliver_code_job.rb`, `deliverable?`). The first-pass claim "no real message is ever sent" was too strong, see SR-24.
- **Regression test:** T74
- **Status:** Corrected

### SR-4 — Request-time checks take no row locks

- **Severity:** Medium
- **Evidence:** `Refresher` locks the refresh token, then the session, and reads the user without a lock; the disable locks the switch, then sessions.
- **Failure scenario:** A `FOR SHARE` on the switch during refresh could deadlock with a disable.
- **Correction:** Plain reads at request time and refresh; locks only in T2. Re-checked: no cycle. Remaining deadlock: unordered bulk revocations of other methods (R22), detected and rolled back.
- **Regression test:** T75
- **Status:** Corrected

### SR-5 — Missing or re-inserted switch row

- **Severity:** Medium
- **Evidence:** `db/schema.rb` carries no rows.
- **Failure scenario:** A row inserted again with generation 1 revives sessions of generation 1.
- **Correction:** Insert trigger computes one above every known generation and starts disabled; delete refused. A sequence of `TRUNCATE` on all tables is outside this protection (SR-10).
- **Regression test:** T76
- **Status:** Corrected

### SR-6 — Forged event rows

- **Severity:** Medium
- **Evidence:** The guard tests `pg_trigger_depth() >= 2` only.
- **Failure scenario:** A role with `INSERT` and `TEMP` creates its own temporary table and trigger and inserts false events from there. The first pass claimed only the record triggers could insert.
- **Correction:** Claim corrected (spec §8.6.4, proposal §3.5). Real control: privileges, R26.
- **Regression test:** T77 (limit stated)
- **Status:** Corrected (claim); control open under R26

### SR-7 — Binding columns could change after insert

- **Severity:** Low
- **Evidence:** `UPDATE` was possible on method, transport and generations.
- **Failure scenario:** A defect "refreshes" an old session to the current generation.
- **Correction:** Immutable by trigger.
- **Regression test:** T78
- **Status:** Corrected

### SR-8 — Schema dump covers the triggers

- **Severity:** Info
- **Evidence:** `schema_dumper_database_guards.rb` dumps every function and trigger of `public`; `durable_audit_database_guards_spec.rb` lists them exactly.
- **Failure scenario:** The existing spec fails when triggers are added.
- **Correction:** No initializer change; update that spec in B0. Grants and ownership are **not** dumped (R26).
- **Regression test:** existing guard spec
- **Status:** Corrected

### SR-9 — Runtime role can bypass every trigger

- **Severity:** Medium (High if the runtime credential or an SQL injection is in the attacker's hands)
- **Evidence:** `docker-compose.yml`; `database-roles-least-privilege.md` lines 26, 47, 101. Not checked on the live server.
- **Failure scenario:** Triggers disabled, generation lowered, events deleted; old sessions valid again.
- **Correction:** Database-roles programme; options in spec §8.12.2.
- **Regression test:** privilege spec, after R26
- **Status:** Open

### SR-10 — `TRUNCATE` bypasses append-only triggers

- **Severity:** Low
- **Evidence:** No `TRUNCATE` trigger exists on any append-only table (DB-7); test harnesses rely on it.
- **Failure scenario:** A role with `TRUNCATE` empties the event tables.
- **Correction:** None in M-P1; the runtime role must lack `TRUNCATE` (R26).
- **Regression test:** privilege spec, after R26
- **Status:** Verified, documented

### SR-11 — Cookie name and attributes

- **Severity:** Medium
- **Evidence:** Spec §8.5.
- **Failure scenario:** A cookie without `Secure` or with `Domain` reaches other hosts.
- **Correction:** Host-only, `HttpOnly`, `SameSite=Strict`, `Secure`. The prefix is `__Host-` (D-2, SR-28).
- **Regression test:** T79
- **Status:** Corrected in design; superseded by D-2

### SR-12 — Script injection on the same origin

- **Severity:** Medium
- **Evidence:** `Path` and `HttpOnly` do not stop same-origin script from calling the API and reading the CSRF token.
- **Failure scenario:** An XSS in an HTML page acts as the phone user.
- **Correction:** None in this design; the Devise session has the same exposure. CSP and output encoding.
- **Regression test:** none specific
- **Status:** Open, inherent (R29)

### SR-13 — Device list depends on the API token switch

- **Severity:** Low
- **Evidence:** `Auth::SessionsController`, `TokensController` answer `404` when API tokens are off.
- **Failure scenario:** A cookie user cannot end other sessions; own logout still works.
- **Correction:** Documented (R28); unchanged by AC-ISO-4.
- **Regression test:** T80
- **Status:** Corrected (documented)

### SR-14 — Timing under lock contention

- **Severity:** Low
- **Evidence:** `verification.rb:98-106`: `verify` commits before `consume!`; locks on business and user come only afterwards.
- **Failure scenario:** None before a correct code. The first pass wrongly said decoys execute the lock statements with NULL ids.
- **Correction:** Text corrected; R30 closed in design.
- **Regression test:** T59
- **Status:** Corrected

### SR-15 — Query count

- **Severity:** Info
- **Evidence:** `ApiTokens::Authenticator` preloads session and user.
- **Failure scenario:** None (cost only).
- **Correction:** At most one more statement for phone sessions; none for others.
- **Regression test:** T47
- **Status:** Corrected

### SR-16 — Global disable ends sessions of override-ON businesses

- **Severity:** Info
- **Evidence:** `G` is part of every phone session.
- **Failure scenario:** None; intended (R15).
- **Correction:** Documented; see SR-31 for the other half.
- **Regression test:** T72, T83
- **Status:** Verified, documented

### SR-17 — Restores

- **Severity:** Info
- **Evidence:** `pg_dump` creates triggers after loading rows.
- **Failure scenario:** A data-only restore into a schema with triggers is refused.
- **Correction:** Operator procedure with `--disable-triggers` (superuser).
- **Regression test:** rehearsal
- **Status:** Verified by reading, not rehearsed

### SR-18 — Attempt count after a failed verification

- **Severity:** Low
- **Evidence:** T1 commits the attempt before T2 starts.
- **Failure scenario:** None. The first pass (R24) claimed the count was rolled back; that would have allowed extra guesses.
- **Correction:** Claim withdrawn.
- **Regression test:** T95
- **Status:** Corrected

### SR-19 — CHECKs that accept NULL

- **Severity:** Medium
- **Evidence:** A CHECK passes when it evaluates to NULL (M1–M3).
- **Failure scenario:** A cookie session with a NULL method exists and is covered by no generation check.
- **Correction:** `IS NOT DISTINCT FROM`, `num_nonnulls` (proposal §2, §4).
- **Regression test:** T81
- **Status:** Corrected

### SR-20 — Unreadable `settings` could revive sessions

- **Severity:** Medium
- **Evidence:** Ruby reads `"\u0000"`, PostgreSQL `jsonb` does not; two unreadable versions compared as equal (M4).
- **Failure scenario:** Override true → false → true inside such a value: `B` never advances and old sessions work again. Needs an unusual value in `settings`.
- **Correction:** Any change to a value PostgreSQL cannot read advances `B`.
- **Regression test:** T82
- **Status:** Corrected

### SR-21 — Code rollback can lose an explicit OFF

- **Severity:** Medium
- **Evidence:** `assign_otp_flow_override` keeps only the flows its version knows (`business.rb:266-276`). Ordinary settings saves keep the key; only a change of another OTP flow drops it.
- **Failure scenario:** Old code saves another flow's override and drops the phone OFF; after rolling forward with global ON the business is ON.
- **Correction:** Compatibility release that knows the key, and never rolling back below it (plan §4.1).
- **Regression test:** T97, T104
- **Status:** Corrected in design; approved D-5

### SR-22 — Trigger step without `lock_timeout`, not atomic

- **Severity:** Medium
- **Evidence:** M5, M6.
- **Failure scenario:** `CREATE TRIGGER` queues behind a long transaction and blocks all writes to `users`; or increments happen without events.
- **Correction:** Timeout set again; one transaction per table.
- **Regression test:** T84
- **Status:** Corrected

### SR-23 — Verification boundary and transaction structure

- **Severity:** Medium
- **Evidence:** `verification_boundary_spec.rb` forbids `User`, `Business`, `OrganizationAccess`; `verify` has its own transaction.
- **Failure scenario:** The planned code would have failed CI, or been forced into a wrong place or a wrong lock order.
- **Correction:** Locks and comparisons move to `PhoneSignIn`; T1 / T2 specified.
- **Regression test:** T85, T53, T95
- **Status:** Corrected

### SR-24 — Message already queued when the feature is disabled

- **Severity:** Low
- **Evidence:** `DeliverCodeJob` receives only a challenge id; retries at 10 s and 30 s, and SMS fallback.
- **Failure scenario:** One more code can arrive after a disable; it cannot sign in.
- **Correction:** Stated as residual; checking in the job would break the boundary.
- **Regression test:** T93
- **Status:** Corrected (residual documented)

### SR-25 — Business event foreign key and tenant registry

- **Severity:** Medium (blocks CI)
- **Evidence:** `script/architecture/tenant_ownership.rb`: a table with `business_id` must be `direct` and have the key (M7).
- **Failure scenario:** CI fails; or events outlive a business nobody can identify any more.
- **Correction:** Key with `ON DELETE NO ACTION`, which refuses deletion and so keeps history. Not needed for the security rule itself (proposal §2.7.1). Four registry entries.
- **Regression test:** T85, T103
- **Status:** Corrected in design; approved D-4

### SR-26 — Existing: requests outside the phone realm can restore an HTML session after logout

- **Severity:** Medium, existing behaviour
- **Evidence:** `set_locale` reads the session on almost every request (`application_controller.rb:25-41`), and a loaded session is written back. The second pass limited this to Bearer requests; that was too narrow.
- **Failure scenario:** A slow API or HTML request started before the logout is answered after it: the browser is signed in as A again. Also: `/auth/logout` with a Bearer token clears the HTML session (`sessions_controller.rb:47`).
- **Correction:** None in this work, because existing API behaviour must stay unchanged. A separate change could skip the commit on API requests that do not write the session.
- **Regression test:** control case of T86 documents it
- **Status:** Open, existing behaviour; separate owner decision

### SR-27 — Google link nonce

- **Severity:** Low
- **Evidence:** `google_nonces#create` skips authentication but reads `current_user` (`google_nonces_controller.rb:27-30`); `link.rb:30` requires the same user.
- **Failure scenario:** With A (HTML) and B (phone), the nonce would belong to A and the link to B: refused, but broken for the user.
- **Correction:** `purpose=link` uses normal precedence.
- **Regression test:** T92
- **Status:** Corrected

### SR-28 — Planted phone cookie

- **Severity:** Medium
- **Evidence:** `__Secure-` does not forbid `Domain`; the CSRF token is derived from whichever cookie is sent.
- **Failure scenario:** A compromised subdomain plants the attacker's session; the victim enters data into the attacker's account.
- **Correction:** `__Host-` with `Path=/`, clearing with the same attributes, refusal of duplicates (spec §8.12.4).
- **Regression test:** T79, T100, T101, T102
- **Status:** Corrected in design; approved D-2

### SR-29 — Conditions for privileged trigger functions

- **Severity:** Medium
- **Evidence:** PostgreSQL grants `EXECUTE` to `PUBLIC` by default; `FOR SHARE` needs `UPDATE` on a column.
- **Failure scenario:** A `SECURITY DEFINER` function attached to an attacker's temporary table writes with the owner's rights; or a least-privilege role cannot lock the switch and sign-in fails.
- **Correction:** Conditions added to R26 (spec §8.12.2). M-P1 uses no `SECURITY DEFINER`.
- **Regression test:** privilege spec, after R26
- **Status:** Open (R26)

### SR-30 — Prepared statements and rollback window

- **Severity:** Low
- **Evidence:** M9; `database_statements.rb:134-146`.
- **Failure scenario:** Processes with the old schema get brief errors after the DDL; `down` stops being possible after the first phone row.
- **Correction:** Restart after migrating; use the disabled switch, not `down`.
- **Regression test:** rehearsal
- **Status:** Corrected (documented)

### SR-31 — Global OFF is not an emergency stop

- **Severity:** Info
- **Evidence:** Follows from the truth table.
- **Failure scenario:** An operator turns global off during an incident; employees of override-ON businesses sign in again.
- **Correction:** Documented; the task must say so and offer "end all sessions".
- **Regression test:** T96
- **Status:** **Resolved (owner decision D4, 2026-12-24).** The global switch is now the master: while it is OFF no
  business can sign in by phone, override ON included, and the endpoints answer 404 (`Flags.phone_sign_in_on?`,
  `phone_sign_in_offered?`; specs `flags_spec.rb`, `phone_otp_session_lifecycle_spec.rb` T72,
  `spec/security/whatsapp_otp_paused_state_spec.rb`). Application code only; no migration.

### SR-32 — Lock wait can delay a disable

- **Severity:** Low
- **Evidence:** T2 holds the switch `FOR SHARE` while waiting for the user row.
- **Failure scenario:** A long transaction on one user row delays an emergency disable.
- **Correction:** Short `lock_timeout` in T2 and in the task.
- **Regression test:** T94
- **Status:** Corrected

### SR-33 — Rollback turns a phone request into an HTML-user request

- **Severity:** Medium
- **Evidence:** Code without the realm ignores the phone cookie and uses the HTML session (`base_controller.rb`, `authenticate_user!`).
- **Failure scenario:** After a rollback to today's code, B's React app receives A's data if A is signed in to HTML in that browser. Browser writes fail the CSRF check.
- **Correction:** Compatibility release answers `401` and clears the cookie (plan §4.1).
- **Regression test:** T104
- **Status:** Corrected in design; approved D-5

### SR-34 — Boot guard would query the switch table

- **Severity:** Medium
- **Evidence:** `EncryptionReadinessGuard.features` calls `Flags.global` for every flow in every production boot (`encryption_readiness_guard.rb:25`, `after_initialize`).
- **Failure scenario:** New code on the old schema: the query fails because the table is missing, so `bin/migrate` cannot start either and the deployment is stuck.
- **Correction:** The phone flow is left out of that list; the enable task checks encryption (plan B1).
- **Regression test:** T104
- **Status:** Corrected in the plan

### SR-35 — Phone sign-in needs `GET /auth/csrf`

- **Severity:** Low
- **Evidence:** The superseded login-CSRF rule needed the Rails session token; `csrf_tokens_controller.rb` stores it in the session, so the answer rewrites the session cookie.
- **Failure scenario:** A signs out of HTML while React fetches the token for B: A is signed in again.
- **Correction:** Rely on the required exact Origin and Fetch Metadata for phone endpoints (spec §8.5, §8.12.5). The check runs first, before any lookup or state change, and never uses the request `Host`.
- **Regression test:** T99
- **Status:** Corrected in design; approved D-3 with seven conditions (spec §2.11)

## 4. First-pass conclusions withdrawn

| First pass | Now |
|---|---|
| SR-2: snapshot and restore the Warden key in the first prepended callback | Does not work; no Warden, session never committed |
| SR-3: a stale resend never leads to a message | Resend: none. A message already queued can still go out (SR-24) |
| SR-5: missing row = off | Missing row = everything refused |
| SR-6: only the record triggers can insert events | True only without a hostile role holding `INSERT` and `TEMP` |
| SR-14: decoys run the lock statements with NULL ids | Decoys never reach those statements |
| SR-18 / R24: an aborted verification rolls back the attempt | The attempt is already committed |

## 5. Topic-by-topic confirmation

### 5.1 Authentication isolation

| Question | Answer | Basis |
|---|---|---|
| Can the phone cookie authenticate a Rails HTML request? | **No.** HTML controllers never run the API realm; the credential is not a Warden session key; browsers do send it to HTML pages (`Path=/`, D-2), where nothing reads it (spec §8.12.4). | `ApplicationController` has no API realm; spec §8.4; T2, T3 |
| Can a Devise session become a phone API session? | **No.** Phone sessions are created only by `POST /phone_otp/session` after a valid phone `sign_in` code; nothing converts a Devise session. | spec §4, §8.6 |
| Can Bearer and cookie credentials be confused? | **No.** Different prefixes (`wpa_` / `wpc_`), different digest keys, `transport` column checked by each authenticator, binding immutable. | spec §8.6.2; proposal §2.1; T13, T33 |
| Can public OTP endpoints trust an existing session? | **No.** They `skip_before_action :authenticate_user!`; the phone cookie is not evaluated there; login CSRF is the required exact `Origin` (D-3), not a session. | `EmailOtpsController` pattern (line 30); spec §8.4 |
| Can an invalid phone cookie fall back to another mechanism? | **No.** `401 auth.api_session_ended`, cookie cleared, and `authenticate_user!` is answered by the realm, so Devise's strategies never run (`error_handling.rb:59-64` would otherwise reach `warden.authenticate!`). | spec §8.4; T30, T87 |
| Mixed sources → privilege confusion? | **No.** Exactly one credential source per request; Pundit sees only `current_user`; the HTML session is never consulted for **identity** in a phone-cookie request. `set_locale` may still read its `locale` entry (language only). | spec §8.4, §8.8 |
| `/auth/logout` with A + B | Ends only A (unchanged), never B; phone cookie excluded from that action. | `SessionsController#destroy` (`sign_out(current_user)`, line 47); T19 |

### 5.2 CSRF and browser security

| Item | Result |
|---|---|
| Trusted origin | Exactly `https://3asb.com` (§2.13 of the specification, D-3; ~~`https://workpulse.info`~~, O9 superseded 2026-12-22), from configuration validated at boot; any other value in Production keeps the feature off; request `Host` never used, in any environment. V1–V6 **not run**. |
| Origin header | Required on every phone-cookie write and on phone sign-in and sign-out; missing, `null`, malformed, other scheme/host/port → `403` before any lookup or change. Reads: checked if present. Operation table: spec §8.5. |
| CORS | Not a CSRF defence and not counted as one (D-3 condition 5). |
| `SameSite=Strict` | Stops other sites, not subdomains, and does not protect sign-in; third layer only. |
| Fetch Metadata | Writes: `Sec-Fetch-Site` absent or `same-origin`; `Sec-Fetch-Mode: navigate` refused. Reads: `cross-site` / `same-site` refused. `same-site` refusal matters because a subdomain is same-site. |
| CSRF token | `HMAC(key("phone-api-csrf/v1"), cookie credential)`; per session; constant-time compare; not stored; does not touch the Rails session token (HTML forms unaffected). |
| Missing / invalid token | `403` before the action; nothing written; session not revoked; secret-free log. |
| Cookie | `__Host-wp_phone_session` (D-2, spec §8.12.4). |
| Browser on the canonical host | Same origin as 3asb (FD-03); `SameSite=Strict` cookie is sent on same-origin `fetch`; `allow_browser versions: :modern` excludes browsers that omit `Origin` on same-origin writes. |

### 5.3 OTP security (verified in `app/services/verification.rb`)

| Property | Verified |
|---|---|
| Purpose binding | `Challenge.lock.find_by(public_id:, purpose:)` (verify, resend); `consume!` re-checks purpose. |
| Single use | `consume!` under row lock: `verified?` and proof lifetime, then `finish!("consumed")`. |
| Attempts / resends | `MAX_ATTEMPTS` lock-out under row lock; `MAX_RESENDS`, cooldowns; DB CHECKs `attempts_count <= 5`, `resends_count <= 3`. |
| Expired / cancelled / superseded / consumed | `expire_if_over!`; `pending?` required; supersede cancels pending by destination or key, identically for decoys (audit H1). |
| Decoy vs real | Same writes (decoys enqueued too, job no-ops); same supersede; phone `sign_in` added to `undisclosed?` so expired-code answers match (spec §10.3). |
| Statement parity | Required in CI (Q10). Wrong codes run T1 only, on decoy and real challenges alike; the switch / business / user locks are taken only after a correct code. |
| Delivery status | Not exposed for phone sign-in (no status endpoint, Q3; `delivery_state` always `queued` in handles). |
| Generation binding | At **issue** (one joined read), copied to the session at verification — never re-read at session creation. |
| Disable / re-enable cycles | Old challenges and sessions carry an old `G`; `G` only increases; insert floor (SR-5). |

### 5.4 Generation invalidation (PostgreSQL behaviour)

| Property | Holds because |
|---|---|
| One increment per qualifying row update | Single `BEFORE … FOR EACH ROW` function, last in name order, assigns `OLD + 1` at most once after evaluating all causes; a row is updated at most once per statement (including `UPDATE … FROM` and `ON CONFLICT DO UPDATE`). |
| Readability | A `settings` value PostgreSQL cannot parse advances `B` on every change (SR-20). |
| One event per increment | `AFTER` trigger `WHEN (NEW.gen <> OLD.gen)` inserts one row; CHECK `after = before + 1`. |
| Direct writes rejected | Guard compares incoming `NEW` with `OLD` before the trigger's own assignment; inserts must be `1` (switch: computed). |
| Raw SQL covered | Triggers fire for every writer; not column-restricted (`UPDATE OF` would miss changes made by other triggers). |
| Event failure rolls back the change | The event insert runs in the triggering statement; an error aborts the statement and (via the caller) the transaction. |
| Deterministic order | PostgreSQL fires same-timing triggers in name order; `zz_` names sort last; catalog spec T66. |
| Existing callbacks | `revoke_api_sessions_on_account_change` runs after the `UPDATE` and only touches `revoked_at IS NULL` rows → no double revocation, deterministic reasons (T69). |
| Lock order | Verification: switch → business → user → challenge. Disable/change operations: one row, then session rows ordered by `id`. Request-time / refresh: no locks (SR-4). Remaining deadlock: bulk revocation vs `Issuer` `session_limit` `update_all` on overlapping rows (other methods) — detected by PostgreSQL, full rollback (R22). |
| Isolation | Rails uses READ COMMITTED. Locking reads (`FOR SHARE` / `FOR UPDATE`) return the newest committed row version, so T2's comparisons see the latest generations. Under REPEATABLE READ the same reads would raise serialization failures (retry) — the services must not raise the isolation level. |
| No caching | Generations are read from the database per verification and per request; no process memoizes them (`Flags.config` memoizes YAML only). |
| Missing / unreadable state | Missing switch row → everything refused, override-on businesses included; NULL generation on a phone row → impossible by CHECK, refused if met; query error → 5xx, never acceptance. |

## 6. Residual risks

Recorded in spec §8.12: R10 (V1–V6 not run), R12 (M-P1 never executed), R14, R17, R21–R23, **R25, R26, R27 (open)**, R28,
R29, R31, R32 and R35 (closed in design by D-2, D-5), R33, **R34 (SR-26, open)**, plus R3, R7–R9, R11, R13, R19 and Q4.
