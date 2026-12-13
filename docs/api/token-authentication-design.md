# API Token Authentication — Lifecycle and Security Design

**Status:** **Approved** (owner, 2026-12-10) — decisions T-1…T-7 are recorded in §16. Slices T1–T5 are implemented
in PR #232 (not merged); T6 (CSRF enforcement for cookie-authenticated API writes) waits for the mobile migration
(T-7). Implementation notes and the one deviation from this design are in §17.
**Approved direction (owner, 2026-12-10):** hashed, database-stored, revocable access tokens with rotating refresh
tokens, integrated with Devise so `authenticate_user!` / `current_user` keep working unchanged.
**Audience:** the owner (decisions in §16) and backend developers implementing the slices in §15.
**Companion docs:** `authentication.md` (current state), `conventions.md`, `baseline.md`,
`docs/security/identity_account_review_2026-12-08.md` (F5, F6), `docs/adr_platform_admin_identity.md` (D-1, D-2).

---

## 1. Goals and non-goals

**Goals**

1. Let React Native and other non-browser clients call the existing staff API (`Api::V1::BaseController`) without
   the web session cookie.
2. Change nothing for controllers: the token resolves to the same `User`, then the existing `authenticate_user!`,
   `current_user`, Pundit policies, `BranchAccess` scopes and the authorization safety net (PR #221) apply exactly as
   for a cookie session. There is **no second authorization path**.
3. Every token can be revoked immediately and server-side, alone or together with all of a user's tokens.
4. A stolen refresh token gets detected the first time both the thief and the real client use it.
5. Token material never reaches logs, error reports, audit entries or the database in plain form.
6. Clear the way to close the CSRF gap (identity review F6): once clients can use tokens, cookie-authenticated API
   writes can require CSRF verification (separate slice, §15 T6).

**Non-goals**

- No JWT or other self-contained tokens: they cannot be revoked before they expire.
- No OAuth provider, third-party client registration or scopes. Integration and public APIs get their own realm
  later, when they exist (`conventions.md` §11).
- No change to the biometric device realm (`BiometricBaseController`). Hashing device tokens is identity review F5,
  a separate slice.
- No change to web sign-in, the cookie session or the existing `POST /api/v1/auth/login` contract.
- Platform-administrator identity (D-2) is a separate realm and does not use these tokens.
- No permission changes. Tokens carry **no** permissions or scopes. Authority is read live from the user on every
  request, so a role change takes effect on the next request.

## 2. Current state (verified in code, 2026-12-10)

| Fact | Where |
|---|---|
| Staff API authenticates with the Devise session cookie, and CSRF is skipped | `Api::V1::BaseController` (`skip_before_action :verify_authenticity_token`) |
| Devise modules: `database_authenticatable, registerable, recoverable, rememberable`, with no `timeoutable` and no `lockable` | `app/models/user.rb:4` |
| Inactive users are refused by Devise (`active_for_authentication? = super && active?`) | `app/models/user.rb:157` |
| Account status changes only through `OrganizationAccess::Accounts.toggle_active!` | `app/services/organization_access/accounts.rb:80` |
| Two password-change paths: admin reset (`admin/user_passwords`, a direct `@user.update`) and self-service (`profile/passwords`) | controllers |
| User deletion: `OrganizationAccess::DeleteUser` (row lock, then `destroy`, then `AuditLog`) | `app/services/organization_access/delete_user.rb` |
| One business per account, global login identifiers (D-1) | ADR |
| Login is rate limited per identifier (10/5 min) and per IP (60/min) through `Api::RateLimitStore` (Solid Cache in production) | `sessions_controller.rb` |
| `filter_parameters` already masks `token`, `authorization`, `secret`, `passw`, `login`… (partial match) | `config/initializers/filter_parameter_logging.rb` |
| Structured API request log: ids and timings only, never headers, params or bodies | `config/initializers/api_request_logging.rb` |
| Device realm: static plaintext device token sent as `Authorization: Bearer` / `X-Device-Token` | `biometric_base_controller.rb` |

## 3. Overview

```
Client (React Native)                         WorkPulse (Rails monolith)
─────────────────────                         ───────────────────────────────────────────────
POST /api/v1/auth/tokens  login+password ──►  Devise credential check (same as /auth/login)
                                              → ApiSession created (user, business, device)
                          ◄── access (15 min) + refresh (one-time use), both shown once

GET /api/v1/...  Authorization: Bearer wpa_… ► Warden strategy :api_token
                                              → digest lookup → session live? user active?
                                                same business? password unchanged?
                                              → success!(user)  (no cookie, no session storage)
                                              → authenticate_user! / current_user / Pundit as today

POST /api/v1/auth/tokens/refresh  wpr_… ──►   row lock on the refresh token
                                              → unused: mark used, issue a new pair (rotation)
                                              → already used: REUSE, so the whole session is revoked
                          ◄── new access + new refresh

DELETE /api/v1/auth/tokens/current ──────►   session revoked (logout on this device)
```

Three concepts:

- **API session** (a token family): one sign-in on one device. It owns every access and refresh token issued
  through that sign-in. Revoking a session kills all of its tokens at once.
- **Access token:** short-lived bearer credential sent on every API request.
- **Refresh token:** single-use credential exchanged for a new access token **and** a new refresh token.

## 4. Token format and hashing

**Format.** `<prefix>_<secret>`

| Token | Prefix | Secret |
|---|---|---|
| Access | `wpa_` | 32 bytes from `SecureRandom`, URL-safe Base64 (43 chars, 256 bits) |
| Refresh | `wpr_` | same |

- The prefix lets the strategy tell a staff token from a biometric device token (which has no prefix) sent in the
  same `Authorization` header, lets secret scanners detect leaked WorkPulse tokens, and lets log redaction match
  them (§11).
- Tokens carry no user id, business id, expiry or other data. Everything is server-side.

**Hashing.** The database stores only `HMAC-SHA256(key, token)` (hex):

- The key is derived with `Rails.application.key_generator.generate_key("api-token-digest/v1", 32)` from
  `secret_key_base`. It is never stored in the database, so a database dump alone cannot be used to check guessed
  tokens.
- A fast keyed hash is the right choice here, unlike passwords: the secret is 256-bit random, so brute force is
  infeasible and bcrypt would only add latency to every API request.
- Each row records `digest_version` (1). Rotating the key later means adding version 2: new tokens use it, and
  lookups try the current version first. Retiring version 1 is equivalent to revoking all older tokens. A
  `secret_key_base` rotation therefore invalidates every token, and the runbook must say so.
- Lookup is an equality match on a unique index of the digest. An attacker who could measure timing learns only
  about a keyed digest, not the token, so no constant-time comparison is needed for the lookup itself.
- Plaintext exists only in memory while the token is generated and in the single response that returns it.

**Password binding (defence in depth).** Each session stores
`credential_fingerprint = HMAC-SHA256(key, user.authenticatable_salt)`. Devise derives `authenticatable_salt` from
`encrypted_password`, so it changes with every password change. This is the same mechanism Devise uses to end
cookie sessions after a password change. The strategy compares fingerprints on every request, so **any** password
change through either path, present or future, ends every API session of that user, with no hook to forget.
(The sessions are also marked revoked for clarity, §8.)

## 5. Data model (proposed, no migration written)

All three tables belong to **Organization & Access** (identity / account, module-boundaries §10–§11), and all three
are **`direct`** tenant tables in `docs/architecture/tenant-ownership.yml` (NOT NULL `business_id` with a FK to
`businesses`). Mapping them in the boundary docs and the registry is part of slice T1. The least-privilege database
role design (DB-1…DB-10) must grant the application role `SELECT, INSERT, UPDATE` on them, with no `DELETE` except
for the retention job (§7.7, decision T-6).

### `api_sessions`: one row per sign-in on a device

| Column | Type | Notes |
|---|---|---|
| `id` | bigint PK | |
| `public_id` | uuid, unique, NOT NULL | the only identifier exposed to clients, logs and audit entries |
| `business_id` | FK, NOT NULL | copied from the user at issue; must equal `user.business_id` on every use |
| `user_id` | FK, NOT NULL | `on_delete: :cascade` is acceptable (pure credentials), but see the audit note in §8 |
| `credential_fingerprint` | string, NOT NULL | §4 password binding |
| `device_name` | string(100) | user-visible label sent by the client ("Front desk iPhone"), sanitized, display only |
| `device_platform` | string enum | `ios` / `android` / `web` / `other` |
| `app_version` | string(32) | display and diagnostics |
| `client_install_digest` | string | HMAC of the client's install id (§7.1); lets a re-login on the same install replace its previous session |
| `created_at` | datetime | |
| `last_used_at` | datetime | updated at most once a minute per session (write throttling) |
| `last_used_ip` | inet | the IP is personal data; retention per decision T-6 |
| `absolute_expires_at` | datetime, NOT NULL | hard end of the session (default 90 days, T-1) |
| `idle_expires_at` | datetime, NOT NULL | extended on each refresh (default 30 days, T-1) |
| `revoked_at` | datetime | NULL means live |
| `revoked_reason` | string enum | `logout`, `logout_all`, `admin_revoked`, `refresh_reuse`, `password_changed`, `deactivated`, `deleted`, `session_limit`, `replaced_by_login` |
| `revoked_by_id` | FK users, nullable | the admin, or the user themselves |

Indexes: unique `public_id`; `(user_id, revoked_at)`; `(business_id, user_id)`; unique partial
`(user_id, client_install_digest) WHERE revoked_at IS NULL`, so an install has at most one live session.

### `api_access_tokens`

| Column | Type | Notes |
|---|---|---|
| `id` | bigint PK | |
| `api_session_id` | FK, NOT NULL, cascade | |
| `business_id` | FK, NOT NULL | redundant with the session, kept for the registry and scoped queries |
| `token_digest` | string(64), unique, NOT NULL | §4 |
| `digest_version` | smallint, NOT NULL | |
| `expires_at` | datetime, NOT NULL | issue time + 15 min (T-1) |
| `created_at` | datetime | |

There is no per-access-token revocation column: an access token dies when its session is revoked or when it
expires. Short lifetime plus session revocation is the revocation model.

### `api_refresh_tokens`

| Column | Type | Notes |
|---|---|---|
| `id` | bigint PK | |
| `api_session_id` | FK, NOT NULL, cascade | |
| `business_id` | FK, NOT NULL | |
| `token_digest` | string(64), unique, NOT NULL | |
| `digest_version` | smallint, NOT NULL | |
| `generation` | integer, NOT NULL | 1 at login, then +1 per rotation |
| `expires_at` | datetime, NOT NULL | equals the session's `idle_expires_at` at issue |
| `used_at` | datetime | set once, when exchanged |
| `replaced_by_id` | FK self, nullable | the token issued in exchange (the rotation chain) |
| `created_at` | datetime | |

Unique `(api_session_id, generation)`: one refresh token per generation, so two concurrent exchanges can never
both succeed.

## 6. Lifecycle

### 6.1 Issue (sign-in)

`POST /api/v1/auth/tokens` with `{ login, password, device: { name, platform, app_version, install_id } }`.

1. Same credential check as `SessionsController#create`: same user lookup (case-insensitive email or normalized
   phone), `active?`, `valid_password?`, same single failure message (no account enumeration, identity review
   "Verified"), same rate limits (§10).
2. In one transaction (service `OrganizationAccess::ApiTokens::Issuer`, which takes `user_id` and loads the user
   itself, per CLAUDE.md):
   - if a live session exists for the same `(user, client_install_digest)`, revoke it (`replaced_by_login`);
   - if the user would exceed the live-session limit (default 10, T-3), revoke the least recently used session
     (`session_limit`);
   - create the session, an access token and a refresh token (generation 1);
   - `log_audit(actor: user, auditable: session, action: "api_session_created", metadata: { session: public_id,
     device_platform:, device_name: })`, with no tokens, digests, install id or password.
3. Response `201` (standard envelope, `Cache-Control: no-store`):
   `{ access_token, access_token_expires_at, refresh_token, refresh_token_expires_at, session: { id: public_id },
   user: <same payload as /auth/login> }`.
4. **No cookie is set** and Devise session storage is skipped.

### 6.2 Use (every API request)

Warden strategy `:api_token` (§7):

1. Valid only when `Authorization: Bearer wpa_…` is present and the path is under `/api/v1/`.
2. Look up `api_access_tokens` by digest and join the session and user. Refuse unless **all** of these hold:
   - the access token is not expired;
   - the session is not revoked, `absolute_expires_at` is in the future and `idle_expires_at` is in the future;
   - the user exists, `user.active_for_authentication?` is true (Devise re-checks this in its `after_set_user`
     hook as well);
   - `session.business_id == user.business_id` (D-1: an account belongs to one business; a mismatch means
     corruption, so refuse and report);
   - `session.credential_fingerprint` matches the user's current password (§4).
3. `success!(user)` with `store: false`, then publish the session in `request.env["workpulse.api_session"]` for
   logout, request logging (§11) and throttling.
4. Any refusal is an **opaque 401 `unauthenticated`**. The client is never told which check failed. The reason is
   recorded only as an internal counter / log tag (`expired`, `revoked`, `unknown`), never with token material.
5. A Bearer `wpa_` token that fails does **not** fall back to the cookie session: the request is unauthenticated.
   This avoids mixed identities and keeps behaviour predictable.

### 6.3 Refresh (rotation)

`POST /api/v1/auth/tokens/refresh` with `{ refresh_token }`. No access token is needed, since it may have expired.

In one transaction (service `ApiTokens::Refresher`):

1. Find the refresh token by digest and take **`lock` (`SELECT … FOR UPDATE`)** on it, then on its session, in that
   order, the only lock order for these tables. Re-read the state after locking.
2. Not found, expired, session revoked or expired, user inactive, business mismatch or fingerprint mismatch: opaque
   401.
3. `used_at` already set: **reuse detected** (§6.4).
4. Otherwise mark `used_at`, create the next refresh token (`generation + 1`, `replaced_by_id` chain), create a new
   access token, and extend `idle_expires_at` (never beyond `absolute_expires_at`).
5. Return the new pair. Older access tokens of the session stay valid until their own expiry (at most 15 min), so
   requests already in flight on the client do not fail. Revoking the session still kills them at once.

Refreshes are **not** audited individually (one every 15 minutes per device would flood the Audit Log). They
update `last_used_at`. Only lifecycle events are audited (§11.3).

### 6.4 Reuse detection

A refresh token can be exchanged once. If one that has already been used is presented again, either the client
retried, or two parties hold the token, meaning it was stolen. The server cannot tell which, so it treats reuse as
compromise:

1. Revoke the **whole session** (`revoked_reason: refresh_reuse`). Every access and refresh token of that family
   stops working, the thief's and the real client's alike. The user signs in again on that device.
2. Record a security event: `Audit::DurableEntry.record(actor: user, auditable: session,
   action: "api_session_refresh_reuse", metadata: { session: public_id, generation:, presented_generation: })`.
   It is recorded after the revoking transaction commits, since `DurableEntry` refuses to run inside a transaction
   (CLAUDE.md, "Durable audit"). A detection must never be lost silently.
3. Answer 401 `unauthenticated` (opaque, like every other refusal).
4. Mobile network retries (the response was lost and the client re-sends the same refresh token) will trigger this.
   The recommended client rule: on a refresh failure, sign in again. **Decision T-2** covers whether to allow a
   short grace window instead (trade-offs listed there).

### 6.5 Expiry

| Lifetime | Default (T-1) | Effect when reached |
|---|---|---|
| Access token | 15 min | 401; the client refreshes |
| Refresh / idle | 30 days without a refresh | session dead; sign in again |
| Session absolute | 90 days from sign-in | session dead; sign in again, even when active daily |

Expired rows are not deleted on read. Retention is a scheduled job (§7.7).

### 6.6 Logout and revocation

| Action | Endpoint / trigger | Effect |
|---|---|---|
| Log out this device | `DELETE /api/v1/auth/tokens/current` (access token) | current session revoked (`logout`) |
| Log out every device | `DELETE /api/v1/auth/sessions` | every live session of the caller revoked (`logout_all`) |
| Revoke one of my devices | `DELETE /api/v1/auth/sessions/:public_id` | that session (`logout`), only the caller's own |
| Admin revokes a user's sessions | web Employee page action (later slice) | all sessions of that user (`admin_revoked`); authorized by the **existing** `UserPolicy#reset_password?` rule (the same authority that can already reset that user's password), with no new permission (T-4) |
| Password changed (either path) | automatic (§4 fingerprint) + explicit revoke (§8) | `password_changed` |
| Account deactivated | automatic (`active_for_authentication?`) + explicit revoke in `Accounts.toggle_active!` | `deactivated` |
| Account deleted | `DeleteUser` revokes inside its transaction before `destroy` | rows cascade with the user (§8 audit note) |
| Role / permission change | **no revocation needed** | permissions are read live on every request |

Every revocation is idempotent (revoking a revoked session is a no-op success), audited with `log_audit` (§11.3),
and takes effect on the very next request, because there is no cache in front of the session check.

## 7. Integration details

### 7.1 Device association

- `install_id` is generated by the app once per installation (random UUID kept in secure storage) and sent at
  sign-in only. The server stores only its HMAC (`client_install_digest`). It lets a re-login on the same install
  replace the old session, preventing session pile-up, and lets "my devices" show one row per install.
- `device_name`, `device_platform` and `app_version` are self-declared and **never used for security decisions**:
  display and diagnostics only. Names are length-limited and rendered escaped.
- There is no device fingerprinting and no IP pinning: mobile IPs change constantly. `last_used_ip` is informational
  (shown in "my devices" and to admins).

### 7.2 Business and user association

- `business_id` is copied from `user.business_id` at issue, **never from a request parameter**, and re-checked
  against the user on every request and refresh (§6.2). Under D-1 an account never changes business, so a mismatch
  is refused and reported as an integrity error.
- Every admin read or revoke of sessions goes through Pundit (`UserPolicy`) and `policy_scope(User)`, so it is
  business- and scope-bound like every other employee action. A user lists and revokes only their own sessions.
- The token itself grants nothing beyond "this request is that user". Business, branch and permission decisions
  stay in `BranchAccess` / Pundit.

### 7.3 Devise / Warden

- A `Devise::Strategies::Authenticatable` subclass, `ApiTokenAuthenticatable`, registered in
  `config/initializers/devise.rb`:
  `config.warden { |m| m.strategies.add(:api_token, ...); m.default_strategies(scope: :user).unshift(:api_token) }`.
- `valid?` is true only for `/api/v1/` paths carrying `Bearer wpa_…`. Web routes **never** accept tokens, so a
  token cannot drive a CSRF-free web session.
- `store?` is false: nothing is written to the cookie session.
- `authenticate_user!` / `current_user` / `user_signed_in?` work unchanged in every API controller, including the
  standard-contract 401 envelope (`Api::ErrorHandling#authenticate_user!`) and the safety net.
- The existing cookie flow (`POST /api/v1/auth/login` + cookie) keeps working unchanged for the current clients.

### 7.4 Biometric device realm

Unchanged. `BiometricBaseController` does not run Warden strategies. Its tokens have no `wpa_` prefix, so the staff
strategy ignores them. Hashing device tokens (F5) is a separate slice that can reuse the digest helper from §4.

### 7.5 CSRF (identity review F6)

Token-authenticated requests carry no cookie, so CSRF does not apply to them. Once clients have migrated, slice T6
re-enables CSRF verification for **cookie-authenticated** API writes in stages (log-only, then enforce for browser
requests, then for all cookie requests), as already planned in `authentication.md`.

**Status (2026-12-13):** the browser stage is implemented — a cookie-authenticated write sent by a browser needs the
CSRF token; a native client's cookie write is accepted and logged (`authentication.md` §1). Enforcing it for all
cookie requests waits for the mobile migration (T-7).

### 7.6 Platform administration (D-2)

Platform administrators are a separate identity realm (ADR D-2). These tokens are staff-realm only: the strategy
resolves `User` in scope `:user` and nothing else.

### 7.7 Retention

A daily job `OrganizationAccess::ApiTokens::RetentionJob` (Solid Queue, `config/recurring.yml`):

- deletes access tokens 1 day after expiry and refresh tokens 30 days after their session ended (pure credential
  rows; lifecycle evidence is in the Audit Log);
- keeps `api_sessions` rows for the period in decision T-6 (default 1 year after they end) so "who was signed in
  where" stays answerable, then deletes them, or nulls `last_used_ip` first if T-6 says so.

## 8. Account-change hooks (explicit revocation)

The fingerprint and `active_for_authentication?` already make tokens fail after a password change or deactivation.
The hooks below also mark sessions revoked so that "my devices", admin views and the Audit Log tell the truth:

| Change | Hook (inside the existing transaction) |
|---|---|
| Admin password reset (`admin/user_passwords`, currently a direct update in the controller) | `ApiTokens::Revoker.revoke_all!(user_id:, reason: :password_changed, actor:)` |
| Self-service password change (`profile/passwords`) | same |
| `Accounts.toggle_active!` to inactive | same, `reason: :deactivated` |
| `DeleteUser` | same, `reason: :deleted`, before `destroy`. The session rows then cascade away with the user; the Audit Log keeps the evidence (`DeleteUser` already writes its own entry) |

The revoker is an Organization & Access service used by OA's own flows. Every caller listed is in OA (module
boundaries §5), so no new cross-domain dependency arises.

## 9. Endpoints (proposed contract, all standard envelope)

| Method & path | Auth | Purpose |
|---|---|---|
| `POST /api/v1/auth/tokens` | credentials | sign in, receive tokens (§6.1) |
| `POST /api/v1/auth/tokens/refresh` | refresh token | rotate (§6.3) |
| `DELETE /api/v1/auth/tokens/current` | access token | log out this device |
| `GET /api/v1/auth/sessions` | access token or cookie | my live sessions: `public_id, device_name, device_platform, app_version, created_at, last_used_at, current` |
| `DELETE /api/v1/auth/sessions/:public_id` | access token or cookie | revoke one of my sessions |
| `DELETE /api/v1/auth/sessions` | access token or cookie | revoke all my sessions |

Existing `POST /api/v1/auth/login` and `DELETE /api/v1/auth/logout` are unchanged. Token responses always send
`Cache-Control: no-store` and `Pragma: no-cache`. The token endpoints join the authorization safety net's pinned
exemption list as authentication flows. The session endpoints act only on `current_user`'s own rows, also exempt
with that reason, or covered by a `UserPolicy` check (implementation choice in T3).

## 10. Rate limiting and abuse

Through the existing `rate_limit … store: Api::RateLimitStore` and `render_rate_limited`:

| Endpoint | Limit (proposal) | Key |
|---|---|---|
| `POST /auth/tokens` | 10 / 5 min and 60 / min | identical to `/auth/login`: IP + SHA-256 of the identifier; IP |
| `POST /auth/tokens/refresh` | 30 / 5 min | IP + SHA-256 of the presented token's digest |
| Every token-authenticated request | per-session ceiling, e.g. 600 / min (T-5) | `api_session.public_id` |

Repeated invalid Bearer tokens from one IP (e.g. > 100 / 5 min) are throttled by IP before any database lookup.

## 11. Log, error-report and audit protection

### 11.1 Never recorded anywhere

Access tokens, refresh tokens, their digests, the install id or its digest, passwords, and the `Authorization`
header.

### 11.2 Controls

| Channel | Control |
|---|---|
| Rails request log (params) | `filter_parameters` already masks `token` (partial match: `access_token`, `refresh_token`), `authorization`, `passw`, `login`. Add `install_id`. A spec asserts each is filtered. |
| Headers | Rails does not log headers; the API JSON log (`api_request_logging.rb`) records only ids and timings. Add `api_session_id` (the public uuid) and `auth_realm` (`cookie` / `token`) to that line. A spec asserts no token string appears in the log output. |
| Exceptions / `Rails.error` | services never interpolate tokens into messages; `api_error_context` carries request id, controller and action only; `Audit::SafeReporting` conventions apply. |
| Responses | plaintext tokens appear only in the 201/200 bodies of `/auth/tokens` and `/refresh`, with `no-store`. Errors never echo the presented token. |
| Database | digests only (§4). `public_id` is the only identifier shown outside the tables. |
| Audit Log | §11.3 events with `public_id`, platform and device name, never token data. |
| Secret scanning | the `wpa_` / `wpr_` prefixes are documented so CI or GitHub secret scanning can match leaked tokens. |
| Client guidance (`authentication.md`) | store tokens in iOS Keychain / Android Keystore, never in logs or crash reports; send them only over HTTPS. |

### 11.3 Audit events

| Event | Mechanism |
|---|---|
| `api_session_created` | `log_audit` in the issuing transaction |
| `api_session_revoked` (with reason, actor) | `log_audit` in the revoking transaction |
| `api_sessions_revoked_all` (with count, reason, actor) | `log_audit` |
| `api_session_refresh_reuse` | `Audit::DurableEntry.record` after commit (§6.4); never lost silently |
| Refresh, normal use | not audited; `last_used_at` only |

## 12. Concurrency

- Refresh: `FOR UPDATE` on the refresh-token row, then on the session row, inside one transaction; state re-checked
  after locking; unique `(api_session_id, generation)` as the database backstop. Two concurrent refreshes with the
  same token yield one success and one reuse detection.
- Revocation: `UPDATE api_sessions SET revoked_at … WHERE id = … AND revoked_at IS NULL`, an atomic, idempotent,
  single-row write with no lock held across a loop. "Revoke all" is one set-based `UPDATE … WHERE user_id = …`, not
  per-row locks (the F-A7 deadlock precedent).
- `last_used_at`: conditional update (`WHERE last_used_at < now() - 1 minute`), so hot request paths do not contend.

## 13. Threat model

| Threat | Mitigation |
|---|---|
| Database dump leaked | only keyed digests; the key lives in `secret_key_base`, not the database |
| Access token stolen (device, proxy log) | lives at most 15 min; session revocable; never logged by WorkPulse |
| Refresh token stolen | single use; the first double use revokes the family (§6.4); durable audit alert |
| Password compromised, then changed | fingerprint ends every session at once (§4) |
| Employee leaves (deactivated or deleted) | `active_for_authentication?` on every request + explicit revocation |
| Cross-business access | no business parameter; `business_id` re-checked against the user; Pundit / BranchAccess unchanged |
| Brute-forcing tokens | 256-bit secrets; IP throttle before lookup |
| Credential stuffing on `/auth/tokens` | same limits and the same non-enumerating failure as `/auth/login` |
| Token used on web pages | the strategy is valid only on `/api/v1/` |
| CSRF | tokens are not cookies; cookie-authenticated writes are closed by T6 |
| Session pile-up on one install | one live session per install digest; 10 sessions per user |
| Privilege drift after a role change | none: permissions read live on every request |

## 14. Test strategy

- **Strategy specs:** valid token signs in; each refusal condition is a 401 (expired access, revoked, idle- or
  absolute-expired session, inactive user, business mismatch, changed password, unknown token, `wpr_` token used as
  an access token, device token in the staff realm); no cookie set; no fallback to the cookie when a Bearer token is
  invalid; web routes ignore Bearer tokens.
- **Lifecycle request specs:** issue, use, refresh, reuse (whole family revoked plus a durable audit entry), logout,
  logout all, per-session revoke (only one's own; another user's `public_id` is a 404), session limit, re-login on
  the same install.
- **Concurrency spec (two connections):** two simultaneous refreshes yield exactly one success and one reuse
  revocation (BUG-024 connection hygiene).
- **Account-hook specs:** both password paths, deactivation and deletion revoke and audit.
- **Cross-business specs:** a business A admin cannot list or revoke business B sessions; a token of user A never
  reaches B's data (existing security suite re-run with token auth).
- **Log-protection specs:** filtered params; the API log line contains `api_session_id` and no token string; an
  error report contains no token.
- **Regression:** the whole existing API suite run once with cookie auth (unchanged) and once through a token-auth
  helper.
- Architecture: dependency gate, tenant-ownership registry, safety-net register (new exemptions pinned).

## 15. Implementation slices (each its own PR, after approval of this design)

| Slice | Content | Needs |
|---|---|---|
| **T1** | Migration **file** for the three tables + models + digest helper + boundary / registry mappings | approval to write the migration; **running it on Development needs separate approval** |
| **T2** | `Issuer`, `Refresher`, `Revoker` services + Warden strategy (no routes yet) | T1 applied in the test database |
| **T3** | Endpoints (§9), rate limits, OpenAPI, `authentication.md` update, safety-net exemptions | T2 |
| **T4** | Account-change hooks (§8) | T2 |
| **T5** | Retention job + "my devices" / admin revoke UI (web) | T3 |
| **T6** | Staged CSRF enforcement for cookie-authenticated API writes | clients migrated to tokens |

## 16. Decisions (approved by the owner, 2026-12-10)

| ID | Decision |
|---|---|
| **T-1** | Access token 15 minutes · idle timeout 30 days · absolute lifetime 90 days |
| **T-2** | Refresh-token rotation. Retrying the **old** refresh token within a **10-second grace period** is accepted and returns **the same previous result** (the same new token pair). Reuse after the grace period revokes the **whole device session** (that token family) without affecting the user's other devices. |
| **T-3** | At most 10 live sessions per user; the 11th sign-in revokes the least recently used session |
| **T-4** | Revoking another user's sessions uses the existing `UserPolicy#reset_password?` authority — no new permission and no parallel password-reset invalidation system (sessions are bound to the password hash, §4) |
| **T-5** | 600 requests / minute per session, log-only at first. Tighter limits for expensive or sensitive operations are set only after usage data has been reviewed |
| **T-6** | Ended session records are kept 1 year; their IP address is erased after 90 days |
| **T-7** | Keep the existing cookie login until CSRF protection for cookie-authenticated API writes is enforced (T6) **and** the mobile app uses tokens; only then decide on retiring it |

These decisions authorize the design and its implementation slices; they do not authorize disabling cookie
authentication or merging.

## 17. Implementation notes (PR #232)

- **T-2 grace replay.** Returning the same result requires the server to reproduce the pair it issued. The refresh
  that marks a token used stores the issued pair **Active-Record-encrypted** (`api_refresh_tokens.replay_payload`). It
  is returned for a retry of the same token within 10 seconds. Because it contains the session's live refresh token, it
  must not outlive that window (pre-merge audit M2): it is cleared (a) at the next rotation of the session, (b) on any
  reuse, (c) when the same token is presented after the window, and (d) by `OrganizationAccess::ApiTokenReplaySweepJob`,
  which runs **every minute** (`config/recurring.yml`) and clears every payload whose window has passed. The worst-case
  lifetime at rest is therefore about one minute plus queue latency, not the daily retention job's cadence.
- **Authentication hook (deviation).** Instead of a Warden strategy, `Api::V1::BaseController` authenticates
  `Bearer wpa_…` in a prepended `before_action` with `warden.set_user(user, store: false)`. The properties of §6.2
  and §7.3 hold — `/api/v1` only, nothing written to the cookie session, `authenticate_user!` / `current_user`
  unchanged, an invalid Bearer token is 401 and never falls back to the cookie. In addition, a valid token always wins
  over a cookie on the same request, which a Warden strategy would not guarantee (Warden serves a session user before
  running strategies). The dependency gate records this as the classified exception `X-INFRA-API-TOKEN`.
- **Account-change hooks (§8).** A `User` after-save hook revokes every session on any password change or
  deactivation (so future paths, such as OTP recovery, are covered without a new hook); callers name the acting
  administrator for the audit entry. `DeleteUser` revokes before `destroy`.
- **Activation and credentials (audit M5).** Token authentication ships **off**: `config/api_tokens.yml`
  `enabled: false` outside test. Until an operator enables it *and* `active_record_encryption.*` keys exist in the
  credentials (`bin/rails db:encryption:init`), the token endpoints answer 404 and Bearer tokens are refused; a
  production process refuses to boot with tokens enabled but keys missing (names only, never values). Tests use fixed
  test-only keys.
- **Administrative revocation (T-4, audit M3).** The employee page lists the employee's live API devices to whoever
  may reset that employee's password (`UserPolicy#reset_password?`) and signs out one selected session
  (`admin_revoked`, audited with the actor and the session's public id). No token or digest is ever displayed.
- **IP retention (T-6).** An IP is erased 90 days after it was **collected** (`last_used_at`, written together with
  `last_used_ip`), whether or not the session is still live; ended session rows are deleted one year after they end.
