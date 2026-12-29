# WhatsApp OTP and phone OTP sign-in — pause record and resume guide

**Status: PAUSED, indefinitely** (owner decision, 2026-12-24). This is a postponement, not a cancellation. All code,
decisions, tests and configuration listed here are kept. Do not continue the WhatsApp OTP or phone OTP sign-in work until
the owner writes exactly: **"Resume WhatsApp OTP implementation for 3asb."** Unrelated requests (deployments, bug fixes,
authentication discussions) do not resume it, and nothing here is activated without the owner's explicit authorization.

**Resumed 2026-12-29 (owner), development only.** Scope approved that day, nothing else:
1. A separate Meta authentication template per language: `en` → `workpulse_login_otp` (language `en`), `ar` →
   `workpulse_ar_login_otp` (language `ar`), AUTHENTICATION, copy code, 10 minutes. They replace
   `workpulse_verification_code` in `config/messaging.yml` (`templates.verification_code.languages.<locale>` =
   `{ name:, language: }`; the earlier shared-name form is still accepted). Code validity (10 minutes), 6 digits,
   5 attempts and 3 resends are unchanged.
2. 3asb: a phone sign-in whose valid code ends in `auth.no_account` goes to `/welcome` (3asb decision log).
Production is unchanged: `api_version` blank, no channel selects `meta_whatsapp`, phone sign-in OFF. The development
test WABA still needs a new token and both templates approved in it (§13 step 4); §13 steps 5–6 keep their approvals.

**Paused state (owner strategy change, 2026-12-24): `main` is the single source of truth.**

- The WhatsApp OTP implementation is **consolidated into `main`** (one PR from branch
  `feature/whatsapp-otp-consolidation`: the local opt-in commit `fc840aaf`, the pause safety commit, this document).
  No long-lived WhatsApp branch is needed any more; the earlier ones are kept as history (§6).
- The **global phone sign-in switch is OFF** everywhere (no switch row on any shared database), and since owner decision
  **D4** no per-business override can enable phone sign-in while it is OFF (§3a, §8).
- **Password login remains the normal sign-in method** (HTML and API). Email one-time code and Google Sign-In are
  unchanged.
- **No WhatsApp messages are sent.** Production keeps WhatsApp and SMS on the fake adapter, disabled and not live, with no
  Meta API version; the Meta adapter refuses every HTTP request outside Production; nothing activates by itself from
  Meta readiness or environment settings (`spec/security/whatsapp_otp_paused_state_spec.rb`).
- All remaining Meta and Production blockers are listed in §11.

The facts below were verified on 2026-12-24 (about 05:30 UTC) unless they are marked *historical* or *last read*.
Identifiers are shortened to their last digits because this repository is public. Never add token values, keys,
one-time codes or full phone numbers to this file.

Status labels used throughout:

| Label | Meaning |
|---|---|
| **DONE + TESTED** | Implemented and covered by tests that ran and passed |
| **DONE, UNTESTED** | Implemented, but not yet exercised where it matters (e.g. against real Meta) |
| **CONFIGURED, NOT APPROVED** | Settings or files exist, but activation was never approved |
| **BLOCKED BY META** | Needs a change on Meta's side (account, verification, template, subscription) |
| **NOT STARTED** | No work done |
| **HISTORICAL** | Was true earlier; no longer the active state |

Detailed specifications are not repeated here; follow the links.

## 1. Why it is paused

The owner is establishing the 3asb company and obtaining its commercial registration and tax card. Meta business
verification (needed to lift the production WhatsApp Business Account restriction and to publish the app) depends on
those documents. Until then, production WhatsApp delivery cannot be activated, so the work is parked in a stable state.

## 2. Authentication today (unchanged by the pause)

Nothing about authentication was changed for the pause or the consolidation. The repository state on `main` (after
the consolidation PR; `0bc315f5` before it):

| Method | Where | State |
|---|---|---|
| **Password, HTML** (Devise, workpulse.info pages) | `Users::SessionsController` | **On**, every environment. Phone sign-in never authenticates HTML views. |
| **Password, API** (`POST /api/v1/auth/login`, `POST /api/v1/auth/tokens`) | `config/authentication.yml` `password_login: true` | **On** (deprecated with `Deprecation` / `Link` headers, no sunset date). Used by 3asb-web and the mobile app. |
| Email one-time code (`/api/v1/auth/email_otp…`) | `config/authentication.yml` | Production `email_otp: true`, but it answers 404 unless encryption keys and the live email channel are present. Not touched. |
| Google Sign-In (`/api/v1/auth/google/*`) | `config/google_sign_in.yml` | Production `enabled: true`, effective only with `GOOGLE_SIGN_IN_CLIENT_IDS` on the server. Not touched. |
| **Phone one-time code** (`/api/v1/auth/phone_otp…`) | Database switch `phone_sign_in_switch` (the master, D4) + per-business override (can only switch a business off) | **Off everywhere.** No switch row exists on any shared database (M-P1 not run there); a missing or OFF switch refuses everything, overrides included. The start endpoint answers **404**. |

**3asb-web** (`main` `a92cc68`): the first sign-in screen asks for the mobile number. When Work Pulse answers `404` to
`POST /api/v1/auth/phone_otp` (phone sign-in not offered — the case on every server while paused), the screen goes to
the existing number-then-password step (FD-46 point 5, "temporary password fallback", `SignInScreen.tsx`). Email code,
Google and `?step=password` stay as they were. **Do not remove that fallback while phone OTP is paused**: it is what
keeps password sign-in reachable from the mobile-number screen.

Verified 2026-12-24:
- WorkPulse focused specs (password HTML + API login, login CSRF, tokens, email OTP, Google, phone OTP incl. the 404
  when not offered, sign-in rate limiting): **276 examples, 0 failures** (13 files, throw-away PostgreSQL on 5498).
- 3asb-web `auth.test.tsx`, `phoneSignIn.test.tsx` (incl. "the temporary password fallback"), `emailSignIn.test.tsx`,
  `googleSignIn.test.tsx`: **143 passed**.
- Production public GETs only: `https://3asb.com/` 200, `https://3asb.com/api/v1/me` 401, `https://workpulse.info/users/sign_in`
  200. Which commits Production runs was **not** verified (no server access).

## 3. Backend work completed (Work Pulse, all merged to `main`, none deployed)

| Area | What | State | Where |
|---|---|---|---|
| OTP engine | `Verification` challenges: purposes password recovery, account activation, registration, contact verification, contact change, email `sign_in`, phone sign-in. Codes stored only as digests; destinations encrypted with Active Record encryption; 5 wrong codes lock; per-destination caps 5/h and 10/day; IP and identifier limits; CAPTCHA fails closed (429) while no provider is chosen. | DONE + TESTED | `otp_verification_architecture.md`, `otp_decision_register.md` |
| Channel policy | WhatsApp first, SMS fallback (same code on an immediate rejection, new 5-minute code on a late failure); delivery tracking table; M-1 identical country lists for SMS and WhatsApp. WhatsApp codes valid 10 minutes. | DONE + TESTED | `otp_channel_fallback.md` (PRs #280, #292) |
| Phone sign-in API | `POST /api/v1/auth/phone_otp`, `/resend`, `POST`/`DELETE /session`, `GET /csrf`, `POST /tokens`. Phone first, account after (§2.12): every deliverable number gets a real code; outcomes only after a valid code. API-only `HttpOnly` / `SameSite=Strict` cookie realm, `X-WorkPulse-Auth-Realm` header, Origin check against `trusted_origin` (production `https://3asb.com`), generations that revoke sessions on switch/business/user changes. | DONE + TESTED (RAILS_ENV=test and real-Rails E2E with the fake adapter) | `phone_otp_sign_in.md`, `phone_otp_security_review.md`, `phone_otp_implementation_plan.md` §0 (PRs #293–#300) |
| E.164 | `PhoneSignIn.canonical`: E.164-shaped input parsed by Phonelib, must be valid, stored canonical; spaced / `00` / national / Arabic-digit input refused. | DONE + TESTED | PR #301 |
| Meta adapter | `Messaging::Adapters::MetaWhatsapp`: template send, error classification (recipient vs provider), circuit breaker input, network only in Production (`NetworkRefused` elsewhere), read-only `graph_get`. Webhook `GET`/`POST /webhooks/meta/whatsapp` with body HMAC, 256 KiB limit, idempotency. | DONE + TESTED with stubbed HTTP; **real send UNTESTED** (see §9) | `docs/operations/meta_whatsapp_configuration.md` (PRs #281, #301) |
| Operator tools | `bin/rails otp:phone_sign_in:{status,enable,disable}` (audited, append-only events), `messaging:smoke_test_whatsapp[+E164,locale] CONFIRM=yes`, `messaging:whatsapp:readiness [REMOTE=yes]` | DONE + TESTED; never run on Production | `docs/operations/whatsapp_otp_activation.md` |
| Migrations | M-P1 `20261221100000`, M-P2 `20261222100000` (plus earlier OTP migrations) | Written, rehearsed on disposable DBs only. **Not run** on Development, shared E2E, Staging or Production. | `phone_otp_migration_proposal.md` |
| Timing parity | §15.3 timing scripts `script/phone_otp_timing/` | PASS at 1/3/5 threads + worker variant (2026-12-22); owner acceptance pending | plan §0.5 |
| Local Meta test opt-in | `DEVELOPMENT_WHATSAPP_DELIVERY=meta` (development only): Meta adapter with **separate development credentials** `config/credentials/development.yml.enc` (never the shared file, no production fallback), any valid E.164 recipient (Meta enforces its own test-recipient list), Meta error `131030` classified as a recipient failure. | DONE + TESTED (stubbed) — **on `main`** since the consolidation (2026-12-24); off unless the variable is set in development | `lib/development/whatsapp_delivery.rb`, `config/messaging.yml` comments |

Note on `131030`: the opt-in commit adds `131030` to `RECIPIENT_CODES`, which also changes the classification in
Production (a recipient failure instead of a provider failure: it never trips the breaker). **Decided 2026-12-24 (D2):
global.** It describes the recipient, not an outage, and does not occur with real numbers.

## 3a. Consolidation decisions (owner, 2026-12-24)

| # | Decision | Implemented | Verified by |
|---|---|---|---|
| D1 | SMS fallback only to an **available** SMS channel (live, breaker closed) — registered and resolved as **BUG-086** | `Verification::DeliverCodeJob#fallback_possible?` (both fallbacks) | `verification_channel_fallback_spec.rb` "BUG-086" (3 examples; failed 3/3 on the old job) |
| D2 | `131030` classified as a recipient failure **globally** | `MetaWhatsapp::RECIPIENT_CODES` (from `fc840aaf`) | `meta_whatsapp_spec.rb` |
| D3 | Development Meta delivery stays exactly as in `fc840aaf` (development only, `DEVELOPMENT_WHATSAPP_DELIVERY=meta`, development credentials required, any valid E.164, Meta's test list authoritative); `config/credentials/development.yml.enc` and `config/credentials/*.key` are git-ignored | `lib/development/whatsapp_delivery.rb`, `.gitignore` | `whatsapp_delivery_spec.rb`, `config_spec.rb`, paused-state spec |
| D4 | **The global switch is the master.** OFF or missing: off for every business and not offered (404), whatever any override says; ON: an override `false` keeps one business out. Amends CG-011-D3, resolves SR-31. Application code only (the database uses overrides only to revoke), no migration | `Flags.phone_sign_in_on?`, `Flags.phone_sign_in_offered?`, `otp:phone_sign_in:*` reports | `flags_spec.rb` (every switch × override combination), `phone_otp_session_lifecycle_spec.rb` T72/T83, `phone_otp_sign_in_spec.rb`, paused-state spec; the new examples failed 10/10 on the old `Flags` |
| D5 | The superseded allow-list draft (6 uncommitted files in the primary checkout) is preserved | local branch `archive/whatsapp-otp-allowlist-draft-2026-12-23` (`523d777c`, never to be merged) + patch backup `~/WorkPulse-backups/2026-12-24-superseded-whatsapp-allowlist/` (SHA256SUMS) | byte-for-byte `cmp` against the primary checkout |

Consequence of D4 for activation: a single-business pilot is no longer "override ON with the global switch OFF". It is
"override OFF for every other business, then the global switch ON" (`docs/operations/whatsapp_otp_activation.md` §6).

## 4. Frontend work completed (3asb-web, merged to `main` `a92cc68`, not deployed)

| What | State | Where |
|---|---|---|
| Phone code sign-in UI (number → code → signed in), `PhoneCodeStep`, same wording for every number, no delivery state | DONE + TESTED | FD-46, FD-47 in `docs/architecture/frontend-decision-log.md` |
| Phone realm lifecycle (`api/authRealm.ts`: `enterPhone()` only after a session, `leave()` on other sign-ins), phone CSRF token | DONE + TESTED | FD-46 points 2–3 |
| Account outcomes after a valid code (join / create "not available yet" / inactive …) via `AccountOutcomeStep` | DONE + TESTED | FD-47 |
| Temporary 404 → password fallback | DONE + TESTED; **must stay while paused** | FD-46 point 5 |
| Real-Rails Playwright E2E `e2e/phone-sign-in.spec.ts` (fake adapter, RAILS_ENV=test) | DONE + TESTED (3/3, 2026-12-22) | 3asb-web README "Phone sign-in" |
| PR #13 canonical origin / FD-48–FD-49 (403/503 never fall back to password) | **OPEN, not merged**; one CI failure on an unrelated flaky email test, not re-run | branch `feature/canonical-origin-3asb` |
| PR #10 real-Rails OTP status E2E | **OPEN, not merged** | branch `test/otp-status-real-rails-e2e` |
| Mobile (React Native) app | NOT STARTED (no repository found) | — |

## 5. Meta / WhatsApp setup

Production (the WhatsApp Business Account used by `config/credentials.yml.enc`), *last read 2026-12-23 with GET
requests only*:

| Item | State | Label |
|---|---|---|
| Business verification | `not_verified`; WABA health LIMITED (error 141010 "business not verified"); owner screenshot: "Account Restricted" | BLOCKED BY META (needs company documents) |
| App | Unpublished (owner screenshot) | BLOCKED BY META |
| WABA review / limit | review PENDING, TIER_250, quality UNKNOWN | BLOCKED BY META |
| Phone number | one number, CONNECTED, ID ending `…8355` | Configured |
| `phone_number_id` in production credentials | **wrong** (differs from `…8355` at 4 digit positions → Meta error 100). Fix prepared, NOT applied: primary checkout `tmp/whatsapp-phone-number-id/set_phone_number_id.rb` (dry run by default) | CONFIGURED, NOT APPROVED |
| Template `workpulse_verification_code` | AUTHENTICATION, copy-code, TTL 600 s; `en_US` and `ar` **APPROVED**; `ar` has no expiry footer | Approved by Meta |
| Webhook | App-level subscription exists (callback `https://workpulse.info/webhooks/meta/whatsapp`, fields incl. `messages`); **WABA `subscribed_apps` = 0** (app not subscribed to the WABA → no delivery statuses) | BLOCKED (owner action in Meta) |
| Token | System-user token, never expires, correct scopes (held only in production credentials) | Configured |
| `api_version` | blank on `main` (`v27.0` was the latest accepted when last read) | CONFIGURED, NOT APPROVED |
| Payment method | unreadable with the token (permission error 10) | Unknown |

Development test setup (new Meta app "3asb", app ID ending `…2591`), *verified 2026-12-24*:

| Item | State |
|---|---|
| Test WABA "Test Messaging Account" (ID ending `…4984`), review APPROVED | Exists |
| Test phone number (ID ending `…3554`, "Test Number", CONNECTED) | Exists |
| Template `workpulse_verification_code` in the test WABA | **MISSING** (only `hello_world` and `jaspers_market_*` samples) → every send fails with `132001` |
| Development token (in `config/credentials/development.yml.enc`, worktree only, git-ignored) | Temporary **user** token, **EXPIRED 2026-12-24 04:00 UTC**. Treat as dead: do not reuse; replace it on resumption (ideally with a system-user token). |
| Recipient registration (API Setup "To" list) | Not confirmed by any real send |

No token value has been written to Git, documentation or reports in this work.

## 6. Git: branches, worktrees, PRs, commits

**Preserve all of these. Do not delete them.**

| Repository | Item | State |
|---|---|---|
| Work Pulse | **`main`** | **Single source of truth** since the consolidation PR (2026-12-24, merge commit, so `fc840aaf` stays reachable): everything in §3 and §3a. Not deployed. |
| Work Pulse | branch `feature/whatsapp-otp-consolidation`, worktree `~/RubymineProjects/WorkPulse-whatsapp-consolidation` | The consolidation PR's branch: `fc840aaf` + the pause safety commit + the documentation commit. History after the merge. |
| Work Pulse | branch `feature/whatsapp-local-otp-testing`, worktree `~/RubymineProjects/WorkPulse-whatsapp-local-test` | Local only. Its one commit `fc840aaf` is now in `main`; the worktree keeps the git-ignored isolated environment of §7 (data, scripts, development credentials). **Keep it.** |
| Work Pulse | branch `archive/whatsapp-otp-allowlist-draft-2026-12-23` (`523d777c`), worktree `~/RubymineProjects/WorkPulse-whatsapp-allowlist-archive` | Local only, **never merge**: the superseded allow-list draft (D5), byte-for-byte as it was in the primary checkout. Patch backup: `~/WorkPulse-backups/2026-12-24-superseded-whatsapp-allowlist/`. |
| Work Pulse | primary checkout `~/RubymineProjects/WorkPulse` (`main`) | Still holds the **uncommitted, superseded** copies of the opt-in in 6 files (preserved by D5) and the owner's own `db/schema.rb` change (check-constraint order only). They block a plain `git pull` of the consolidated files; removing them needs **separate owner approval**. Also `tmp/whatsapp-phone-number-id/set_phone_number_id.rb` (prepared production fix). |
| Work Pulse | merged PRs | #280, #281, #285, #292, #293–#301 |
| Work Pulse | worktrees from earlier phone work | `WorkPulse-phone-otp`, `WorkPulse-whatsapp-otp` (detached at `0bc315f5`), `WorkPulse-meta-webhook`, `WorkPulse-otp-fallback`, `WorkPulse-otp`, `WorkPulse-signin` |
| 3asb-web | `main` `a92cc68` | Phone UI merged (#11, #12) |
| 3asb-web | open PRs #13 (`feature/canonical-origin-3asb`, worktree `3asb-web-phone-signin`), #10 (`test/otp-status-real-rails-e2e`, worktree `3asb-web-otp-status`) | Open, not merged |
| 3asb-web | worktrees `3asb-web-phone`, `3asb-web-phone-realm` | Keep |

## 7. Local development environment (isolated, stopped)

All of it lives in the worktree and is git-ignored. **Stopped on 2026-12-24** (data kept on disk):

| Item | Value |
|---|---|
| PostgreSQL 14 cluster | data `tmp/whatsapp-dev-test/pg5499`, port **5499**, `127.0.0.1` only; database **`work_pulse_whatsapp_dev_test`**, built only from the committed `db/schema.rb` (169 tables; migrations shown up, none run) |
| Backend | Rails development, `127.0.0.1:3200`, pid file `tmp/pids/whatsapp_dev_test.pid`, Solid Queue in Puma — stopped |
| Frontend | 3asb-web Vite on `127.0.0.1:5175` with its own config `tmp/whatsapp-dev-test/vite/` — stopped |
| Scripts | `tmp/whatsapp-dev-test/`: `env.sh` (guards `wa_dev_test_guard`, `wa_cluster_guard`), `0_verify_isolation.rb`, `1_prepare_database.sh`, `2_seed_synthetic.rb`, `2a_global_switch_on.rb`, `3_start_backend.sh`, `4_start_frontend.sh`, `5_meta_get_checks.rb` (GET only) |
| Secrets (never commit) | `.env.development.local` (development encryption keys), `config/credentials/development.yml.enc` + `development.key` (Meta test credentials) |
| Synthetic data | 1 business "3asb Dev WhatsApp Test", 1 owner (`whatsapp-dev-test@example.invalid`, random password, phone unverified). No real people. |
| Last OTP attempt | 2026-12-24 02:55 UTC, challenge #1: WhatsApp delivery failed with Meta `132001` (template missing in the test WABA); it then fell back to the **fake** SMS adapter (development), so the UI showed the code screen although no message existed. Code expired 03:05. |

Never used for this work: `work_pulse_development`, the shared E2E/test databases on 5432, Puma 11663, the Vite servers
on 5173/5174.

## 8. Feature flags and switches

| Switch | Development (isolated DB) | `main` defaults | Production |
|---|---|---|---|
| Global phone sign-in (`phone_sign_in_switch`) — **the master (D4)** | **OFF**, generation 2 (turned on for the test, then off for the pause via `otp:phone_sign_in:disable`, both audited) | No row after `schema:load` → refused | No table (M-P1 not run) → refused; enabling is also refused in code while the DB role is a superuser (R26) |
| Per-business `phone_sign_in` override | none | none | none — and since D4 an override can only switch a business **off**; it never enables anything while the global switch is OFF |
| `DEVELOPMENT_WHATSAPP_DELIVERY` | `meta` only inside the isolated `env.sh`; unset everywhere else | on `main`; unset → off (fake adapter, no network) | ignored (test and production) |
| `messaging.yml` whatsapp / sms | fake + not live (meta only with the opt-in) | fake, disabled | fake, disabled |
| `password_login` | on | on | on |

## 9. Tests executed and their actual results

| When | What | Result |
|---|---|---|
| 2026-12-22 | #299 CI; timing §15.3 at 1/3/5 threads | 5/5 green; PASS |
| 2026-12-22 | Real-Rails phone E2E (Playwright, fake adapter, disposable PG) | 3/3 passed |
| 2026-12-23 | #301 CI | 5/5 green (test 16127/0, system 545/0) |
| 2026-12-23 | `main` after #300/#301 | CI green (test 16114/0); combined local tree 3532/0 |
| 2026-12-24 | Opt-in, focused (28 files, throw-away DB 5498) | 441 examples, 0 failures; RuboCop 0 offenses (5 files); Brakeman no warnings |
| 2026-12-24 | Pause verification (13 files: password/email/Google/phone sign-in + opt-in) | 276 examples, 0 failures |
| 2026-12-24 | 3asb-web sign-in unit tests (4 files) | 143 passed |
| 2026-12-24 | First real WhatsApp send through Meta's test number | **FAILED**: Meta `132001` (template missing). No message delivered. |
| 2026-12-24 | Consolidation, focused (90 files: phone/email/Google/password sign-in, OTP engine, messaging, Meta adapter and webhook, opt-in, readiness, paused-state spec; throw-away PostgreSQL 14 on 5497) | **1421 examples, 0 failures** |
| 2026-12-24 | Consolidation, architecture specs + every spec using OTP flags (51 more files) | **656 examples, 0 failures** |
| 2026-12-24 | Regression proof: new D1 examples on the old job; new D4 examples on the old `Flags` | failed 3/3 and 10/10 before, pass after |
| 2026-12-24 | RuboCop (changed Ruby files), Brakeman | 0 offenses; 0 warnings |
| never | Real send to a production number, smoke test on Production, real webhook callback | NOT STARTED |

## 10. Outstanding implementation tasks

1. ~~Development fallback gap~~ — **resolved 2026-12-24** (D1, BUG-086): every fallback needs an available SMS channel.
2. ~~`131030` scope~~ — **decided 2026-12-24** (D2): global.
3. ~~Opt-in branch as a PR~~ — **done 2026-12-24**: consolidated into `main` in one PR.
4. Remove the temporary 3asb-web password fallback only once Production offers phone OTP (FD-46 point 5).
5. 3asb-web PR #13 and #10: review and merge decisions.
6. Open owner decisions recorded elsewhere: N2, N3, N5–N7 (§2.12), V1–V6, Q4, R25, R27, SR-26, W1–W4, timing acceptance,
   Arabic template expiry footer.
7. SMS provider: NOT STARTED (none exists; Production SMS stays disabled).
8. Mobile app integration: NOT STARTED.

## 11. Production blockers

From `docs/operations/whatsapp_otp_activation.md` §0, updated:

| # | Blocker | State 2026-12-24 |
|---|---|---|
| — | Meta business verification / account restriction / app unpublished | BLOCKED BY META until the company registration and tax card exist |
| B1 | Wrong `phone_number_id` in production credentials | Fix prepared, not applied (needs commit of the encrypted file + rebuild) |
| B2 | App not subscribed to the WABA (`subscribed_apps` = 0) | Owner action in Meta |
| B3 | `api_version` blank | Owner decision (v27.0 was accepted) |
| B4 | R26: production DB role is a superuser → switch-on refused | Database-roles P0 pack or owner decision |
| B5 | Trusted origin | Resolved in code (`https://3asb.com`, #300); not deployed |
| B6 | Production behind `main` by many migrations, incl. M-P1/M-P2 (last read 2026-12-17 at `20261203100000`) | Needs backup + approved `bin/migrate` + deploy |
| B7 | Production Active Record encryption keys unverified | Operator check |
| — | No scheduled database backups on the server | Operator |
| — | Nginx / canonical origin proposal (`docs/operations/canonical_origin_3asb.md`) | Not applied; `workpulse.info` and `www.workpulse.info` must stay unchanged |
| — | SMS provider | NOT STARTED: Production SMS stays disabled, so there is no fallback channel |
| — | Production `messaging.yml`: WhatsApp `adapter: meta_whatsapp`, `enabled`/`live`, `allowed_countries`, `api_version` | Activation PR only, after the smoke test (`whatsapp_otp_activation.md` §5) |
| — | Arabic template has no expiry footer; timing-parity acceptance (§15.3) | Owner decisions |
| — | Development test WABA: template `workpulse_verification_code` missing (`132001`); development token expired 2026-12-24 | Owner, in Meta, before any further local test |
| — | Pilot procedure since D4: override OFF for every other business, then the global switch ON | Documented in `whatsapp_otp_activation.md` §6–§7 |

## 12. Security considerations

- Phone OTP stays off until the owner explicitly approves activation after every prerequisite is independently verified.
- The development token expired on 2026-12-24 04:00 UTC: treat it as dead and do not reuse it. If any Meta token is ever
  exposed (chat, logs, Git), revoke it in Meta and record it here as compromised, without its value.
- Development credentials are separate from Production by design; the opt-in refuses to send unless
  `config/credentials/development.yml.enc` is the loaded file. Never copy production credentials into development.
- Tests that need codes use the fake adapter in `RAILS_ENV=test`; never read codes from the database, logs or outboxes
  in any other environment.
- The repository is public: identifiers in documents are shortened; no phone numbers, tokens or keys.
- Production role is a superuser (R26): triggers that guard phone sessions can be bypassed until P0 is applied.

## 13. How to resume

Only after the owner writes **"Resume WhatsApp OTP implementation for 3asb."**:

1. Re-read this file, `phone_otp_sign_in.md` §2.12–§2.13, `whatsapp_otp_activation.md` and plan §0.
2. `git fetch`; work from `main`, which already holds all of this (the consolidation PR). Branch from `main` for new
   work. The old branches (§6) are history only; never merge the archive branch.
3. Confirm with the owner the Meta state: business verification, app published, WABA restriction lifted.
4. Development test: the owner creates `workpulse_login_otp` (`en`) and `workpulse_ar_login_otp` (`ar`)
   (AUTHENTICATION, copy-code, 10 minutes; since 2026-12-29) in the test WABA and gets it approved, issues a new token, enters it with
   `bin/rails credentials:edit --environment development` in the worktree, and confirms the recipient in API Setup.
5. Start the isolated cluster (`pg_ctl -D tmp/whatsapp-dev-test/pg5499 -o "-p 5499 -c listen_addresses=127.0.0.1" start`),
   `source tmp/whatsapp-dev-test/env.sh && wa_dev_test_guard && wa_cluster_guard`, run `0_verify_isolation.rb`,
   `5_meta_get_checks.rb` (GET only), then switch the isolated global switch on again with the audited task — each step
   with approval, and a pre-send report before any real message.
6. Production follows `whatsapp_otp_activation.md` step by step, each step with its own approval.

## 14. Checklist for the first session after resumption

- [ ] Resume phrase received verbatim from the owner.
- [ ] `main` contains the consolidation merge (`git log --merges --oneline -- lib/development/whatsapp_delivery.rb`);
      `git status` in the primary checkout and the worktrees; nothing lost.
- [ ] Primary checkout: the superseded copies are either still there or were removed with the owner's approval; the
      archive branch `archive/whatsapp-otp-allowlist-draft-2026-12-23` and the patch backup exist either way.
- [ ] Branch `feature/whatsapp-local-otp-testing` and its worktree exist (isolated environment of §7).
- [ ] Puma 11663 and other users' servers identified and left alone.
- [ ] Isolated cluster starts and passes both guards; the isolated switch is still OFF.
- [ ] Development token replaced (old one expired); `5_meta_get_checks.rb` shows a valid token, the test number
      CONNECTED and both templates APPROVED (`workpulse_login_otp` `en`, `workpulse_ar_login_otp` `ar`).
- [x] Decisions taken 2026-12-24: D1 (BUG-086), D2 (`131030` global), D3, D4 (global switch is the master), D5 (§3a).
- [ ] Production Meta status re-read with GET only: verification, restriction, `subscribed_apps`, templates, number.
- [ ] B1–B7 re-checked; nothing on Production changed without per-step approval.
- [ ] Pre-send report delivered and approved before the first real WhatsApp message.
