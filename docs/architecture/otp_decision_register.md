# OTP & Authentication Decision Register

Every decision below is **approved by the owner (2026-12-10)**. None is pending. Changing one needs a new owner
decision.

- Design: `docs/architecture/otp_verification_architecture.md` (§ numbers below refer to it)
- ADR: `docs/adr_otp_verification.md`
- Token design: `docs/api/token-authentication-design.md` (PR #223)

## 1. Product decisions (OTP-D1…D17)

| ID | Decision | Where it is applied |
|---|---|---|
| D1 | Replace the phone-only claim with OTP activation only after live SMS or WhatsApp delivery exists; feature flags; gradual per-business cutover | §9.1 cutover, §16 |
| D2 | Existing accounts can recover through a stored (legacy) contact; a successful OTP verifies that contact; lost-contact recovery is administrator-reviewed; a new contact never proves ownership of an old account | §5.4, §6, §9.2 |
| D3 | Business-specific, rotatable, revocable registration link and QR; branch links deferred | §5.7, §9.5 |
| D4 | Reuse `review_employee_requests` / `approve_employee_requests`; registration is its own aggregate and workflow. 2026-12-25: reviewed inside the one Employee Add Requests interface (separate tables and workflows kept, no migration) | §5.6, §9.5 |
| D5 | An administrator sends the activation invite | §9.1 step 1 |
| D6 | Forgot password on a passwordless pending account routes to activation | §9.2 step 1 |
| D7 | Duplicate identifier: generic "submitted"; a reviewer cannot approve an unavailable identifier | §9.5 steps 3–4 |
| D8 | A channel switch issues a new code and counts as a resend; previous codes become invalid | §4.1, §5.1, §7 |
| D9 | Activation signs the user in; recovery returns to the login page | §9.1, §9.2 |
| D10 | CAPTCHA after a configurable per-IP threshold; provider configurable | §8 |
| D11 | Provider-independent adapters now; provider integration is separate work | §4.2, P8 |
| D12 | Self-service change: current password + OTP to the new contact + notice to the old one; administrator changes stay unverified | §9.4, §10.2 |
| D13 | `phone_country` belongs to Business | §5.5, §11 |
| D14 | Reapply 7 days after rejection; pending requests expire after 30 days | §5.6, §9.5 |
| D15 | Keep OTP and registration data 12 months, then delete or redact | §15 |
| D16 | Deactivation or a contact change immediately invalidates challenges and grants | §5.8, §10 |
| D17 | 6 digits; 5 min (SMS/WhatsApp) / 10 min (email); cooldowns 60/120/300 s; 5 attempts; 3 resends; 5/h and 10/day per destination; 10-minute grants; HMAC-SHA256; single use | §7 |

## 2. Technical decisions (TQ-1…TQ-12)

| ID | Decision | Where it is applied |
|---|---|---|
| TQ-1 | Contact trust states `legacy` / `unverified` / `verified`; existing contacts backfilled as `legacy`; administrator-edited or new contacts become `unverified` | §5.4, §6 |
| TQ-2 | Registration states `pending_review`, `approved`, `rejected`, `expired` | §5.6 |
| TQ-3 | Review visibility: owner, or `view_all_employee_requests` with an all-branches scope; approve needs `approve_employee_requests`, reject needs `reject_employee_requests` | §9.5 step 4 |
| TQ-4 | Every resend issues a fresh code with a full validity window; attempts and resends are cumulative per challenge | §5.1, §7 |
| TQ-5 | `config/otp.yml` global defaults, all off; per-business overrides in `Business#settings` | §16 |
| TQ-6 | Active Record Encryption for stored destinations; keys in Rails credentials | §5.1, §5.7 |
| TQ-7 | `rqrcode` for server-side QR codes | §5.7 |
| TQ-8 | Notify applicants on approval only; no rejection message in v1 | §9.5 |
| TQ-9 | Messaging circuit breaker: `Rails.error` alerts, operational status, policy-based automatic reset, manual re-enable | §5.3, §8 |
| TQ-10 | CAPTCHA fails closed with HTTP 429 when required and no provider is configured | §8 |
| TQ-11 | Phonelib PR #51 is a prerequisite of P4 (recovery) | §11 |
| TQ-12 | Web login rate limiting first, preserving login behaviour | P0.5 |

## 3. Security decision Q-F2 (cross-business identifier signal)

**Approved:** authorized reviewers may receive only a limited availability signal ("this phone number or email cannot
be used"). Another business's account, employee or activity details are never disclosed. Conflicting self-service
contact changes are refused with a generic response. Global identifier uniqueness (D-1) is unchanged. Enforced by
specs, see §9.4 and §9.5 of the design. This closes Q-F2 in `docs/security/identity_account_review_2026-12-08.md` for
the OTP flows.

## 4. API token authentication (T-1…T-7, from PR #223)

| ID | Decision |
|---|---|
| T-1 | Access token 15 minutes; idle timeout 30 days; absolute lifetime 90 days |
| T-2 | Refresh-token rotation. Retrying the old token within a 10-second grace period is accepted and returns the same previous result. Reuse after the grace period revokes the whole device session; other devices are not affected |
| T-3 | At most 10 active sessions per user; the 11th sign-in revokes the least recently used session |
| T-4 | Revoking another user's sessions reuses the existing `UserPolicy#reset_password?` rule; no new permission and no parallel password-reset invalidation system |
| T-5 | 600 requests per minute per session, log-only at first; expensive and sensitive operations get separate, tighter limits, set only after usage data has been reviewed |
| T-6 | Ended session records are kept for 1 year; IP addresses are erased after 90 days |
| T-7 | Keep the existing web cookie authentication until CSRF protection is enforced and the mobile app uses tokens |

These decisions authorize the design. They do not authorize disabling cookie authentication, and they do not authorize
merging PR #223.

## 4b. Pre-merge audit remediation (owner-approved, 2026-12-11)

| ID | Decision | Implemented in |
|---|---|---|
| H1 | Real and decoy challenges supersede identically (solution A): any pending challenge of the purpose with the same destination digest or the same supersede key is cancelled; anonymous starts pass the typed identifier's lookup key for both paths; one pending challenge per (purpose, destination) and per (purpose, key), decoys included; decoys enqueue the (no-op) delivery job too | #227, #229 |
| H2 | BUG-083 (#222 merged into a stale branch) re-landed from `a3537c98` | #233 |
| M2 | Token grace payload cleared on late reads and swept every minute | #232 |
| M3 | Administrative revocation of one API device session under `UserPolicy#reset_password?`, audited | #232 |
| M4 | Migrations separated from web boot: `bin/migrate` explicit step; production server refuses to boot with pending migrations | #234 |
| M5 | Encryption readiness (`EncryptionReadiness`); OTP flows and API tokens require it; API tokens behind `config/api_tokens.yml` (off) | #227, #228, #232 |
| M6 | `main` protection: PR required, required CI checks, reviewer approval, no force pushes, no deletion | repository settings |
| M7 | CAPTCHA by distinct identifiers per IP and starts per identifier (shared branch IPs), fail closed; configurable | #229, #230 |
| L2 | The limited availability signal only for reviewers who may approve or reject | #230 |
| T6 | API session IP erased 90 days after collection | #232 |
| other | Destination caps under a per-destination advisory lock; `Messaging.available?` requires a live channel; savepoint for duplicate registration inserts; canonical host for invite / approval / QR links; platform guard pins Verification callers | #226–#230 |

## 4c. Channel policy: WhatsApp default, SMS fallback (owner-approved, 2026-12-16)

Design and behaviour: [`otp_channel_fallback.md`](otp_channel_fallback.md). Migration review package:
[`otp_channel_fallback_migration_review.md`](otp_channel_fallback_migration_review.md).

| ID | Decision |
|---|---|
| CP-0 | Phone codes go by **WhatsApp by default**; **automatic SMS fallback** only on a definitive WhatsApp failure. Never on "pending" or "slow"; never both channels at once |
| CP-A | Same challenge. An immediate rejection reuses the code still in memory. A later rejection (provider callback) invalidates the previous code and the SMS carries a new one, so two codes are never valid at once. The fallback is system-initiated and does not count as a user resend. Codes stay HMAC-only (never stored in plaintext or encrypted) |
| CP-B | Migration reviewed on a disposable test database. Development execution was approved and done on 2026-12-16 (exact reviewed file verified by SHA-256; all constraints and indexes verified valid). Production execution needs its own explicit approval |
| CP-C | Every WhatsApp and SMS attempt counts towards the unchanged 5 / hour and 10 / day caps per destination. Recipient-specific failures (e.g. the number is not on WhatsApp) never count towards the WhatsApp circuit breaker; provider-wide failures do. If WhatsApp is unavailable before the start, the code goes by SMS directly |
| CP-D | `channel` is optional for phone OTP requests (default WhatsApp when available); `delivery_state` (and `delivery_channel`) are added to OTP responses; OpenAPI and the pinned TypeScript client are updated |
| CP-E | **Approved 2026-12-17 (D1–D5):** the Meta WhatsApp Cloud API webhook (`GET`/`POST /webhooks/meta/whatsapp`, verify token for GET, App Secret HMAC over the raw body for POST, no timestamp window — idempotent events instead; incoming messages acknowledged and dropped) and a Meta sending adapter that stays **disabled** (selected by no channel, not live-capable without credentials and an owner-approved template). Secrets in Rails credentials `messaging.meta_whatsapp.*`. **Not approved:** credentials, template name / language, deployment, the public callback URL, Meta app configuration, any SMS provider, real phone delivery, enabling OTP |

## 4d. Phone one-time-code sign-in (owner-approved, 2026-12-21) — Phase A CLOSED; backend written, off, not deployed

**Status: Phase A CLOSED (owner, 2026-12-21).** History: first closed on 2026-12-21; reopened the same day by the owner
review, because the SR-2 isolation design was unsafe and several technical claims were wrong; closed again after the owner
approved D-1…D-5 below. **Phase B, including writing M-P1 and rehearsing it on a disposable database, was authorized on 2026-12-21 (state: `phone_otp_implementation_plan.md` §0).** What is written,
tested and rehearsed is recorded there only. Decision record:
[`phone_otp_decision_package.md`](phone_otp_decision_package.md).

Specification: [`phone_otp_sign_in.md`](phone_otp_sign_in.md) (decision tables §2.1–§2.8, §2.11; reviews
§2.9–§2.10).
Migration package (schema approved in principle, not written or executed):
[`phone_otp_migration_proposal.md`](phone_otp_migration_proposal.md). Review:
[`phone_otp_security_review.md`](phone_otp_security_review.md). Plan and traceability:
[`phone_otp_implementation_plan.md`](phone_otp_implementation_plan.md).

| ID | Decision (summary; the specification is authoritative) |
|---|---|
| CG-011-D1…D5 | Code-only phone sign-in; ~~decoys; `legacy`/`verified` eligible~~ (D1, D2 superseded 2026-12-22 by §2.12); global switch off + per-business override; E.164 only; E2E via test-only retrieval |
| **§2.12 (2026-12-22)** | **APPROVED (owner).** Phone first, account after: a code is sent to every deliverable number whatever account holds it; only a verified code leads to sign-in (an `unverified` number is promoted to `verified`) or to an account outcome (`no_account` with Join / Create, `account_inactive`, `account_pending_activation`, `account_unavailable`). Phone ownership grants no membership; no Business is created. Needs migration M-P2 (not approved to run). Open: N1–N7 (specification §2.12) |
| **§2.13 (2026-12-22)** | **APPROVED (owner).** The canonical web origin of 3asb, including phone sign-in, is `https://3asb.com`. The production trusted origin is that literal, no longer tied to `APP_HOST` (which stays `workpulse.info`, the backend host for admin pages and email links). Exact matching, fail closed. Operator redirects `www` and HTTP to it (proposal in `docs/operations/canonical_origin_3asb.md`, not applied) |
| Q1–Q10 | Phase A review (shared numbers, channel, no status endpoint, Q4 pending, HTML never authenticated, E2E outbox safeguards, no activation signal, email rate limits, notification deferred, SQL parity in CI) |
| Option B, R1, R4–R6 | API-only cookie session; isolated coexisting identities; `api_cookie` realm; phone logout ends only the phone session; no dependency on the mobile token switch |
| O1–O10 | Lifetimes 30 d idle sliding / 90 d absolute; audited endings for phone change, business deactivation and feature off; `auth.api_session_ended`; origin ~~`https://workpulse.info`~~ → `https://3asb.com` since 2026-12-22 (§2.13; V1–V6 pending); encryption/channel loss keeps live sessions; active business required |
| R15, R18, R20 | Generation-based invalidation (global, business, user) bound at challenge issue; user generation; user event table |
| **D-1** | **APPROVED.** Request-only phone API identity; no Warden/Devise authentication calls; no HTML session-cookie writes (SR-2). The earlier snapshot-and-restore proposal is superseded and stays recorded (specification §2.8, security review §2, §4) |
| **D-2** | **APPROVED.** `__Host-` cookie prefix with `Secure`, `Path=/`, no `Domain` (SR-28). Supersedes `__Secure-` with `Path=/api/` |
| **D-3** | **APPROVED with conditions.** Exact Origin validation instead of the Rails HTML session token for the phone cookie flow (SR-35). Mandatory: (1) reject missing, `null`, malformed or untrusted `Origin`; (2) exact approved HTTPS origin, never the request `Host`; (3) every cookie-authenticated phone API operation needing CSRF protection; (4) reject before any state change; (5) CORS alone is not a CSRF defence; (6) interaction with Fetch Metadata and `SameSite` documented (specification §8.5); (7) V1–V6 complete before any production deployment or activation |
| **D-4** | **APPROVED.** Business event foreign key, `ON DELETE NO ACTION` (SR-25) |
| **D-5** | **APPROVED.** Compatibility release before the migration and the feature; never roll back below it (SR-21, SR-33) |
| **Open** | SR-26 (existing requests can restore an HTML session after logout); R25 (event retention); R26 (database privileges); R27 (future triggers); N1–N7 (§2.12); W1–W4 (job worker separation, proposal only); running M-P1 and M-P2. Questions, implications, recommendations and alternatives: [`phone_otp_sign_in.md`](phone_otp_sign_in.md) §20 (2026-12-22); none approved |
| **Pending** | Q4 (number formats); V1–V6 (origin checks); `www` redirect (operator); §15.3 timing pass before activation (results in specification §15.3.2) |
| **Not authorized** | Running M-P1 on Development, shared E2E, Staging or Production; any deployment or activation; merging the pull requests |

D-1…D-5 (with a hyphen) in this section are the phone sign-in decisions of 2026-12-21. They are not CG-011-D1…D5 and not the
platform decisions D-1 and D-2.

## 5. Implementation status (2026-12-11)

Implemented, tested and **merged** to `main`; **not deployed** (no migration has been run on Development or
Production) and **not enabled** (every OTP flow and API token authentication is off).

| Phase | Scope | PR (merge commit) | State |
|---|---|---|---|
| P0 | Architecture document, ADR, register | #224 (`7276bc17`) | Merged |
| P0.5 | Web login rate limiting (TQ-12) | #225 (`3bff07e1`) | Merged |
| P1 | Messaging (migration `20261210100000`) | #226 (`cd7b15e7`) | Merged; not deployed |
| P2 | Verification engine incl. H1 fix (migration `20261210110000`) | #227 (`39b6c4ac`) | Merged; not deployed |
| P3 | Contact trust, `phone_country`, D16, contact verification (migration `20261210120000`) | #228 (`8bcd8f51`) | Merged; not deployed; flow off |
| P4 | Password recovery | — | **Blocked: TQ-11 (phonelib PR #51 not merged)** |
| P5 | Activation, invites, shared-IP CAPTCHA | #229 (`b90beea7`) | Merged; flow off |
| P6 | Self-registration (migration `20261210130000`) | #230 (`eeb75d90`) | Merged; flow off |
| P7 | Contact change | #231 (`224b9a15`) | Merged; flow off |
| P8 | Live provider, rollout | — | Needs a provider choice and credentials (D11) |
| Token auth | T-1…T-7 incl. M2, M3, M5, T6 (migration `20261210140000`) | #232 (`1a33580f`) | Merged; disabled (`config/api_tokens.yml`) |
| Token design | Design doc | #223 (`026fed01`) | Merged |
| BUG-083 | Re-land of #222 | #233 (`f363545c`) | Merged; not deployed |
| M4 | Migrations separated from web boot | #234 (`d958eeab`) | Merged |

**Before anything is enabled:**

- Owner-approved `bin/migrate` per environment for the five migrations (the `users` backfill is one full-table
  UPDATE; plan a low-traffic window).
- `active_record_encryption.{primary_key,deterministic_key,key_derivation_salt}` in the credentials
  (`bin/rails db:encryption:init`); without them the readiness checks keep OTP and tokens off.
- A real SMS / WhatsApp adapter and credentials, per-channel country allow-lists, `live: true` after a smoke test;
  an email sender and production delivery settings; WhatsApp templates approved by the provider.
- A dedicated `otp` worker (§21 of the design).
- CAPTCHA provider (optional; without it the thresholds fail closed with 429).
- Per-business rollout: `bin/rails "otp:flow[business_id,flow,on,owner_id]"`; API tokens: `enabled: true` in
  `config/api_tokens.yml` for the environment, after the mobile client is ready.

## 6. Deferred items

| Item | Reason |
|---|---|
| Branch-specific registration links | D3 |
| `changes_requested` / `withdrawn` registration states | TQ-2: the anonymous registrant has no way to return |
| Formal assisted lost-contact recovery workflow | D2: administrator password reset + contact edit in v1 |
| Rejection messages to applicants | TQ-8 |
| Canonical (E.164) storage of existing phone numbers | Out of scope for v1; lookups stay tolerant |
| CAPTCHA provider | D10: until one is configured the threshold fails closed (TQ-10) |
| Provider adapters | D11 / P8 |
