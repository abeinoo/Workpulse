# Authentication modernization — email one-time code, Google first sign-in, password login deprecation

**Status:** implemented on branch `feature/auth-modernization` (uncommitted). Everything is **off or unchanged by
default**: email sign-in is switched off (`config/authentication.yml`), password login keeps working.
**Owner decision:** 2026-12-19 ("Work Pulse — Authentication Modernization (API-Only)").
**Supersedes:** G-1 (linking part) and G-3 (for account outcomes after a valid token) of
`docs/architecture/google_sign_in.md`, and "Login stays password-only" in
`docs/architecture/otp_verification_architecture.md` §1 (for API sign-in only; HTML sign-in stays password-based).
**Extended by:** phone one-time-code sign-in, owner decisions 2026-12-21 (code only, CG-011-D1…D5), specified in
`docs/architecture/phone_otp_sign_in.md` — backend written, **off and not deployed** (`phone_otp_implementation_plan.md` §0).
**Migration:** one, **not run anywhere** — §12.

## 1. Summary

| Method | Endpoints | Proof | Result |
|---|---|---|---|
| Email one-time code | `POST /api/v1/auth/email_otp`, `…/resend`, `…/session`, `…/tokens` | a 6-digit code sent to the address | the existing cookie session or API tokens |
| Continue with Google | `POST /api/v1/auth/google/session`, `…/tokens` (unchanged paths) | Google's verified ID token | the same; a first sign-in links automatically (§6) |
| Password (deprecated) | `POST /api/v1/auth/login`, `POST /api/v1/auth/tokens` | password | unchanged while `password_login` is on (§3) |
| Phone one-time code (approved 2026-12-21, written, **off**) | `POST /api/v1/auth/phone_otp`, `…/resend`, `…/session`, `…/tokens` | a 6-digit code sent by WhatsApp (SMS fallback) to the account's stored, trusted number | API tokens, or an **API-only** browser session that WorkPulse HTML views never accept (Q5); see `phone_otp_sign_in.md` §8 |

**Phone sign-in differs from email sign-in** (CG-011, 2026-12-21):

| | Email (§4) | Phone (`phone_otp_sign_in.md`) |
|---|---|---|
| Start | a real code to any address; no account lookup | account looked up; a real code only to one eligible account's stored number, a **decoy** for every other number (D1) |
| Delivery progress | disclosed | never disclosed (masked, real and decoy alike) |
| After a valid code without an eligible account | `auth.<outcome>` (`no_account`, `account_inactive`, …) | never happens at start; eligibility lost before verify answers `otp.invalid` |
| Contact trust | the email becomes `verified` | unchanged; `legacy` is **never** promoted (D2) |
| Switch | `config/authentication.yml` `email_otp` (global) | OTP flow `phone_sign_in`, off by default: global value in the audited database switch `phone_sign_in_switch` (R15), with per-business overrides (D3) |
| Input | an email address | complete E.164 only; a number any other active account also holds gets the decoy (D4, Q1) |
| Session | a normal Devise session (also valid on HTML views; unchanged) | never a Devise session: API tokens or an API-only session (Q5) |

Nothing creates an account or a workspace. Every session still comes from Devise `sign_in` or
`OrganizationAccess::ApiTokens::Issuer`; there is no new token system.

## 2. Reused, not duplicated

| Concern | Reused component |
|---|---|
| Codes (generation, HMAC, attempts, resends, single use, supersede) | `Verification` (+ `DeliverCodeJob`, `Messaging`, circuit breaker) — new purpose `sign_in` |
| Challenge handles for API clients | `Identity::ChallengeToken` (signed, purpose-scoped), `Auth::OtpResponses` |
| Destination normalization | `Identity::Destination.email` (strip + lower-case) |
| CAPTCHA thresholds | `Identity::Captcha` |
| Cookie session | Devise `sign_in(…, event: :authentication)` + CSRF rotation, exactly as `/auth/login` |
| API tokens | `ApiTokens::Issuer`; body shared by `Auth::TokenResponse` (now used by all three token sign-ins) |
| Google token verification, nonces | `Google::IdTokenVerifier` (+ `hd` claim), `Google::Nonces` |
| Google link row + audit | `Google::LinkRecord` (extracted from `Google::Link`; one writer for explicit and automatic links) |
| Contact trust (D2) | `User#contact_recoverable?`, `Identity::ContactTrust.mark_verified!` |

## 3. Password policy

| Kind | What | After this change |
|---|---|---|
| 1. Ordinary password login | `POST /api/v1/auth/login` (cookie), `POST /api/v1/auth/tokens` (API tokens) | **Deprecated.** `password_login: true` (default): works unchanged, every answer carries `Deprecation: @1797638400` (RFC 9745) and, when `password_login_sunset` is set, `Sunset` (RFC 8594). `password_login: false`: `403 forbidden`, `details[0].code = auth.password_login_disabled`, before any credential is read; refused attempts still count against the login rate limits. |
| 2. Password confirmation of sensitive actions | Google link / unlink (`PasswordProof`), the user's own password change | Unchanged, whatever the switch. |
| 3. Administrative recovery | Admin password reset (`admin/users/:id/password`), API session revocation, activation invites | Unchanged. |
| 4. Account recovery / first access | OTP activation (sets the first password); OTP password recovery (P4) | Unchanged. P4 is still not implemented (blocked on TQ-11). |

The HTML sign-in pages (Devise, SEC-SIGNIN-1) are outside this API-only change and still use passwords.

**Consumers that must move before the switch is turned off** (not changed here):

* **3asb-web** signs in with `POST /api/v1/auth/login` (`apps/web/src/auth…`, e2e `auth.spec.ts`, `onboarding.spec.ts`);
  its Account & security screen also uses the password for Google link / unlink (unaffected).
* **The existing mobile app** uses `/auth/login`; the `/auth/login` payload keeps fields solely for it
  (`manages_area`, `manages_branch`). No mobile source is in this workspace, so the exact dependency must be confirmed.
* Biometric devices use their own device token; unaffected.

Migration plan: (1) ship with `password_login: true` — clients see `Deprecation`; (2) clients adopt email code and
Google; (3) owner sets `password_login_sunset`; (4) owner sets `password_login: false`. The endpoints are kept (they
answer 403) so an old client gets an explicit reason rather than a 404.

## 4. Email one-time code

1. **Request** `POST /auth/email_otp { email }` → the address is normalized (`Destination.email`; at most 254
   characters) and a **real** challenge is issued to **that** address — no account is looked up at all, so the
   answer, the work and the timing are identical for every address. `202` with the standard OTP challenge
   (`challenge_token`, hint, expiry, resend availability). Never creates an account.
2. **Verify** `POST /auth/email_otp/session | tokens { challenge_token, otp_code }` → `Verification.verify` under the
   challenge row lock (attempts counted, max 5 then `locked`), then in one transaction the proof is **consumed** (single
   use, whatever follows), the account is found by the **proven** address (case-insensitive) and locked, and the outcome
   decided (§5). An eligible account's email becomes `verified`.
3. **Existing account** → the cookie session (`/session`, same payload, CSRF rotation and browser login-CSRF rule as
   `/auth/login`) or API tokens (`/tokens`, same body as `/auth/tokens`, `device` optional).
4. **Unknown address** → `422 auth.no_account` with next steps; no session, no token, nothing created.

| Policy | Value | Where |
|---|---|---|
| Length | 6 digits (Arabic-Indic digits accepted) | `Policy::CODE_LENGTH` |
| Validity | **5 minutes** (purpose `sign_in` on the email channel only; other purposes and channels unchanged) | `Policy::PURPOSE_VALIDITY` |
| Resend cooldown | 60 s before the 1st resend, then 120 s, 300 s (existing escalation) | `Policy::RESEND_COOLDOWNS` |
| Max resends / attempts | 3 / 5 (DB check constraints too) | `Policy` |
| Single use, purpose-bound | proof consumed in the sign-in transaction; HMAC input binds challenge + purpose; challenge tokens are purpose-scoped | `Verification`, `Codes`, `ChallengeToken` |
| Storage | HMAC-SHA256 digest only; destination encrypted and cleared when the challenge ends | `verification_challenges` |
| Jobs / logs | the job takes only the challenge id; codes, addresses and tokens are filtered from logs | `DeliverCodeJob`, `filter_parameter_logging.rb` |
| Channel | email only; no fallback to another channel (`otp.channel_unavailable` instead) | `EmailSignIn::CHANNEL` |

## 5. Account eligibility (`Identity::SignInEligibility`)

After a **proven** address (valid code, or Google token with verified authoritative email):

| Account state | Outcome |
|---|---|
| none uses the address | `no_account` |
| deactivated (`active_for_authentication?` false) | `account_inactive` |
| no password yet (pending activation) | `account_pending_activation` — activation comes first; the `activate_account` next step is `available: true` only when the account's business has one-time-code activation switched on with a live channel (`ActivationFlow.eligible?`) |
| stored email `unverified` (not legacy, not verified) | `account_unavailable` — D2: only a legacy or verified contact may give access to an account someone already uses |
| otherwise | signed in |

A **linked** Google identity skips the email-trust check (the link is the proof) but keeps the first three.

## 6. Google — first sign-in links automatically

`Google::SignIn`: nonce live → token verified (signature RS256 via JWKS, `iss`, `aud` ∈ configured client ids,
`azp` for multiple audiences, `exp`/`iat`/`nbf`, `sub`, `nonce`) → nonce consumed → a **live** link for `sub`?
→ sign in that account (§5, no email matching, no one-time code). No link → `Google::AutoLink`, which links only when
**all** hold:

1. `email_verified` is `true` in the token (never from the client — the client sends only `id_token` and `nonce`);
2. Google is **authoritative** for the address: `@gmail.com`, or a Workspace account whose `hd` claim equals the
   address's domain (Google's own guidance; other Google accounts carry an address Google verified once but does not
   own, so it proves nothing today);
3. exactly one account uses that address (case-insensitive; emails are unique, D-1), and it is eligible (§5);
4. the account has no live Google link and never had one removed (an owner who unlinked is never re-linked behind
   their back), and the `sub` is linked to no one;
5. under the account's row lock: the email still matches and the account is still eligible.

Then `LinkRecord` creates the row (`provider + subject` = Google's stable `sub`; the email is display-only) and the
fail-closed audit entry `external_identity_linked` with `link_method: "verified_email_match"` (the explicit link
records `password_confirmed`), in one transaction. Partial unique indexes (one live link per subject, one per user
and provider) are the final guard. Two simultaneous first sign-ins of the same Google account end signed in to the
same account with one link; a different Google account racing for the same account gets `google.identity_conflict`.
The display name is never used. Nothing is ever created.

## 7. API contract

Standard envelope (`docs/api/conventions.md`). Account outcomes are `422 business_rule_violation` with one detail:

```json
{ "success": false,
  "error": { "code": "business_rule_violation", "message": "No Work Pulse account uses this email address. …",
             "details": [ { "code": "auth.no_account",
                            "next_steps": [ { "action": "join_workspace", "available": true, "requires": "registration_link" },
                                            { "action": "create_workspace", "available": false } ] } ] },
  "request_id": "…", "message": "…", "errors": [] }
```

| Endpoint | Request | Success | Errors |
|---|---|---|---|
| `POST /auth/email_otp` | `{ email, captcha_token? }` | `202 { challenge_token, channel: "email", delivery_channel, delivery_state, destination_hint, expires_at, resend_available_at, resends_remaining }` | `422 otp.invalid_destination`, `otp.channel_unavailable`; `429` rate limits, `otp.captcha_required`; `404` while off |
| `POST /auth/email_otp/resend` | `{ challenge_token }` | `202` (same shape) | `429 otp.cooldown` (`Retry-After`); `422 otp.resend_limit`, `otp.not_found` |
| `POST /auth/email_otp/session` | `{ challenge_token, otp_code }` | `200 { user: <the /auth/login payload> }` + session cookie | `422 otp.invalid`, `otp.expired`, `otp.locked`, `otp.not_found`, `auth.no_account`, `auth.account_inactive`, `auth.account_pending_activation`, `auth.account_unavailable`; `403` browser without CSRF token |
| `POST /auth/email_otp/tokens` | `{ challenge_token, otp_code, device? }` | `201 { access_token, access_token_expires_at, refresh_token, refresh_token_expires_at, session: { id }, user }` | as `/session`; `404` while API tokens are off |
| `POST /auth/google/session`, `/tokens` | unchanged | unchanged | `401` (opaque) for every token / nonce problem; `422 auth.*` and `google.email_unverified`; `409 google.identity_conflict`; `503 google.unavailable` |
| `POST /auth/login`, `/auth/tokens` | unchanged | unchanged + `Deprecation` (+ `Sunset`) | `403 auth.password_login_disabled` when switched off |

Example (request a code, then sign in for a mobile app):

```http
POST /api/v1/auth/email_otp            {"email": "mona@gmail.com"}
→ 202 {"success": true, "data": {"challenge_token": "eyJf…", "channel": "email", "destination_hint": "m•••@gmail.com", "expires_at": "2026-12-19T10:05:00Z", "resend_available_at": "2026-12-19T10:01:00Z", "resends_remaining": 3, …}}

POST /api/v1/auth/email_otp/tokens     {"challenge_token": "eyJf…", "otp_code": "482913", "device": {"platform": "android", "install_id": "…"}}
→ 201 {"success": true, "data": {"access_token": "wpa_…", "refresh_token": "wpr_…", "session": {"id": "…"}, "user": {…}}}
```

All responses of these endpoints are `Cache-Control: no-store`. Operation ids: `startEmailOtpSignIn`,
`resendEmailOtpSignInCode`, `loginWithEmailOtpSession`, `createApiTokensWithEmailOtp` (`docs/api/openapi.yaml`;
`clients/api-client` regenerated).

## 8. Rate limits

| Step | Limits |
|---|---|
| Request a code | 5 / 15 min per IP + mailbox; 10 / hour per mailbox from any IP; `ip_requests_per_hour` (120) per IP; CAPTCHA thresholds (30 distinct addresses per IP per hour, 10 starts per address per hour — fail-closed 429 while no CAPTCHA provider exists); silent delivery caps 5 / hour, 10 / day per destination (all purposes) |
| Resend, verify | 30 / 15 min per IP (all steps together); 5 attempts per challenge; 3 resends |
| Password login (deprecated) | unchanged |
| Google | unchanged |

**Mailbox key** (`Identity::MailboxKey`, rate limiting only): lower-cased, `+tag` removed, Gmail dots removed and
`googlemail.com` folded into `gmail.com`, so variants of one inbox share a bucket. An email address is one account
(unique), so the per-mailbox limit is also the per-account limit. Cache keys hold digests only.

## 9. Concurrency

* Concurrent verifications of one code: the challenge row lock serializes them — exactly one signs in.
* Concurrent requests for one address: superseding + the partial unique index leave one pending challenge.
* Concurrent first Google sign-ins: §6.
* Lock order in the email sign-in transaction: challenge row, then user row (activation locks user, then a
  different challenge row; no shared pair, no deadlock).

## 10. Security review (2026-12-19)

| Area | Finding | Status |
|---|---|---|
| Account enumeration — code request | no lookup before the proof; identical answers and work for every address | controlled |
| Enumeration — Google | token problems are one opaque 401; outcomes only after a valid token | controlled; residual: a non-authoritative address's former owner learns whether an account uses it (`no_account` vs `account_unavailable`) |
| OTP replay / reuse across purposes | single-use consumption in the sign-in transaction; HMAC + challenge token bound to purpose | controlled |
| OTP brute force | 5 attempts per challenge; ≤ 10 delivered codes per address per day | controlled |
| Rate-limit bypass by normalization or IP rotation | mailbox key; per-mailbox limit from any IP | controlled |
| Google token validation, audience, email verification | unchanged verifier; `email_verified` and `hd` read only from the signed token | controlled |
| Automatic linking | verified + authoritative + exact match + eligible + no previous unlink, re-checked under lock; never replaces a link | controlled |
| Re-link after a deliberate unlink | **found in review**: a removed link would have been re-created on the next Google sign-in | **fixed** (§6 condition 4) |
| Admin-typed email belonging to someone else | an `unverified` email never gives access (D2) | controlled — see decision D-A |
| Identity collisions / concurrent linking | row lock + partial unique indexes; specs with two connections | controlled |
| Token issuance | only the existing issuer / Devise; sessions bound to the password fingerprint as before | controlled |
| Account status | §5 on every path, re-checked under lock | controlled |
| Leakage | no code, nonce, token or address in logs, jobs, responses or audit records | controlled |
| Audit | automatic link audited fail-closed with `link_method` | controlled; sign-ins themselves are not audited (as for password sign-in) |
| First concurrent use of a messaging channel (BUG-085, pre-existing) | the losing request answered 500 | **fixed** — `ChannelState.for!` uses `INSERT … ON CONFLICT DO NOTHING`; two-connection spec on an empty table |
| Abuse of email sending | real codes go to any well-formed address; fixed content | residual: an attacker with many IPs can use the email channel's daily budget (2,000) and trip its breaker, or spend a victim's per-destination caps (sign-in by email unavailable to them for a day). Mitigation: a CAPTCHA provider (TQ-10, still open) |

## 11. Compatibility

* `/auth/login`, `/auth/tokens` (deprecated), `/auth/google/*` paths, bodies and the `/auth/login` user payload are
  unchanged. New: `Deprecation` / `Sunset` headers.
* **Changed (approved):** Google sign-in of an unlinked Google account now links automatically or answers an
  `auth.*` / `google.*` outcome instead of `401`; a deactivated or pending linked account answers `422 auth.*`
  instead of `401`. Clients (3asb-web's Continue with Google, mobile) need to handle these new codes.
* Email sign-in is new and off until switched on; the email channel must be live (an operator smoke test) and
  Active Record encryption configured.
* Phone sign-in (approved 2026-12-21, off) changes none of the paths, bodies or behaviour above, nor the
  HTML sign-in. Besides its own endpoints, its proposed API-only session realm changes the authentication order and
  the CSRF exemption in `Api::V1::BaseController` (API plumbing, not HTML); every API request spec is in its regression
  scope (`phone_otp_sign_in.md` §8, §15, §16).
* Frontend / mobile work needed (documented, not done): email-code sign-in screens; handling of `auth.*` next steps;
  moving off `/auth/login` before `password_login: false`.

## 12. Migration proposal (NOT run)

**File:** `db/migrate/20261219100000_allow_sign_in_verification_purpose.rb`.
**Change:** `verification_challenges_purpose_check` allows `sign_in` as well. Nothing else: no column, index or data.

Expected SQL (`disable_ddl_transaction!`; steps commit separately):

```sql
SET lock_timeout = '5s';
ALTER TABLE "verification_challenges" ADD CONSTRAINT "verification_challenges_purpose_check_v2"
  CHECK (purpose IN ('account_activation', 'password_recovery', 'contact_verification', 'contact_change',
                     'registration', 'sign_in')) NOT VALID;
RESET lock_timeout;
ALTER TABLE "verification_challenges" VALIDATE CONSTRAINT "verification_challenges_purpose_check_v2";
BEGIN;
SET lock_timeout = '5s';
ALTER TABLE "verification_challenges" DROP CONSTRAINT IF EXISTS "verification_challenges_purpose_check";
ALTER TABLE "verification_challenges" RENAME CONSTRAINT "verification_challenges_purpose_check_v2"
  TO "verification_challenges_purpose_check";
RESET lock_timeout;
COMMIT;
INSERT INTO "schema_migrations" ("version") VALUES ('20261219100000');
```

| Item | Assessment |
|---|---|
| Tables / indexes | `verification_challenges` — one CHECK constraint; no index |
| Data | none moved or rewritten; every existing row already satisfies the wider list |
| Locks | ACCESS EXCLUSIVE only for the catalog-only ADD and DROP/RENAME (milliseconds, `lock_timeout` 5 s so it never queues behind a long transaction); VALIDATE takes SHARE UPDATE EXCLUSIVE (reads and writes continue). The table holds short-lived challenges (small). |
| Downtime | none. Old code never writes `sign_in`; new code writes it only when email sign-in is switched on. |
| Re-runnable | every step is skipped when done |
| Rollback | `down` restores the five-purpose list the same way, and refuses (`IrreversibleMigration`, no row deleted) while any `sign_in` challenge exists — switch email sign-in off and wait for those challenges to expire and be retained out, or keep the constraint. Code rollback alone is safe: the wider constraint is harmless to old code. |
| Production | the production database is several migrations behind (`20261203100000`, incident of Dec 17); this one must follow those, through the approved `bin/migrate` procedure, never automatically. |
| schema.rb | updated by hand to the expected dump (version `2026_12_19_100000`, the one constraint line). |

## 13. Owner decisions (2026-12-19, after the implementation review)

* **D-A — approved:** an `unverified` stored email gives access through neither email codes nor automatic Google
  linking (D2 parity).
* **D-B — approved:** automatic linking requires Google to be authoritative for the address (§6 condition 2).
* **D-C — approved:** resend cooldowns stay 60 / 120 / 300 s.
* **D-D — approved:** password login stays on; no Sunset date is configured. (Review finding: most current employees
  have no email address, so they have no non-password API sign-in method yet.)
* **D-E — deferred:** sign-ins stay unaudited, as today.
* Also approved and done: BUG-085 fix; R1 (activation next step follows the business configuration); R2 (the Google
  outage message no longer recommends password sign-in); the shared `TokenResponse` stays.
