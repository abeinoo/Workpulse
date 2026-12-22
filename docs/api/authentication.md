# API Authentication Contract (current state)

**Status:** Documents the authentication behaviour that exists today. Nothing
here was changed by the API-foundation phase. Locked by
`spec/requests/api/v1/characterization/authentication_spec.rb` and
`biometric_punch_spec.rb`.

WorkPulse has two authentication realms on `/api/v1`.

## 1. Staff realm — Devise session cookie

Used by every `/api/v1` endpoint except `POST /api/v1/attendance/punch`.

| Aspect | Current behaviour |
|---|---|
| Mechanism | The **same Devise session cookie** the Rails web app uses. There are no API tokens, no refresh tokens and no JWT. |
| Login | `POST /api/v1/auth/login` with `{ "login": "<email or phone>", "password": "…" }` (JSON). The body is wrapped into `session` by Rails `wrap_parameters`; an explicit `{ "session": { … } }` also works. Email match is case-insensitive; phone is matched as normalized. |
| Login success | `200 { success: true, data: { id, first_name, last_name, email, phone_number, role, permissions, manages_area, manages_branch, business_id, self_service: {…}, checkin_branch_ids } }` and a `Set-Cookie` session cookie. `role` is `"owner"` or `"staff"`; `permissions` is the raw PermissionRole list (empty for staff with no role). `manages_area` / `manages_branch` are **always `false`** since 2026-12-06 (PR #204 removed branch / area manager assignments; branch access comes only from Permission Role branch scopes) — kept so existing clients do not break; do not use them for access decisions (locked by `spec/characterization/organization_access/api_session_permissions_spec.rb`). |
| Login failure | `401 { success: false, message: "Invalid credentials", errors: [] }` — identical for wrong password, unknown login and inactive user (no user enumeration). The **web** sign-in page deliberately differs (it reveals whether an identifier has an active account, owner decision SEC-SIGNIN-1, `docs/security/web_sign_in_identifier_branching_decision.md`); the API answer is unchanged. |
| Missing credentials | `400` (Rails `ParameterMissing`, rendered by Rails, not the API envelope). |
| Current user | `GET /api/v1/me` (standard contract, `no-store`): identity, employee data, business context (timezone, locale, currency, business-day start, today's business date), effective permissions with each scopable permission's resolved branch / warehouse reach, reachable branches, session realm and read-only feature flags. A UI convenience — every action is still authorized by Rails. |
| Logout | `DELETE /api/v1/auth/logout` → `200 { success: true, data: { message: "Logged out successfully" } }`. |
| Unauthenticated JSON request | `401 {"error": "You need to sign in or sign up before continuing."}` — Devise failure-app body, **not** the API envelope. |
| Unauthenticated non-JSON request | `302` redirect to `/users/sign_in` (Devise navigational format). Clients must send `Accept: application/json` / `Content-Type: application/json`. |
| Deactivated user with a live session | `401` on the next request (Devise `active_for_authentication?`). |
| CSRF | A cookie-authenticated write (anything but GET/HEAD) **sent by a browser** — it carries an `Origin` or `Sec-Fetch-Site` / `Sec-Fetch-Mode` header — needs the session's CSRF token (`X-CSRF-Token` header or `authenticity_token` parameter), or it is refused with `403` before the action runs (`Api::V1::BaseController#verify_browser_cookie_write`; event `api.csrf_refused`). A native client's cookie write without those headers is still accepted without a token and logged (`api.cookie_write_without_csrf`) until the mobile app uses tokens (token design T6, T-7). Bearer-token requests never need a CSRF token. The cookie keeps the default `SameSite=Lax`. |
| CSRF on login | `POST /api/v1/auth/login` **sent by a browser** (same header test) needs the CSRF token of that browser's own session (`X-CSRF-Token` header or `authenticity_token` parameter; a signed-out page such as `GET /users/sign_in` carries it in `<meta name="csrf-token">`), or it is refused with `403` (legacy envelope, message `api.errors.csrf_refused`) before any credential is read (`Api::V1::SessionsController#verify_browser_login`; event `api.login_csrf_refused`, logged without the login, password or token). The refusal still counts against the login rate limits. Native clients (no browser headers) log in without a token, unchanged. The web sign-in (`/users/sign_in`) and `POST /api/v1/auth/tokens` are not affected. |
| CSRF token endpoint | `GET /api/v1/auth/csrf` (public, standard contract, `no-store`): `{ csrf_token, header: "X-CSRF-Token", param: "authenticity_token" }` — the token of the caller's own session, for same-origin clients without a server-rendered page. Not readable cross-origin (no CORS). |
| CSRF token after login | A successful `POST /api/v1/auth/login` renews the session and **rotates its CSRF token** (as the web sign-in does): a browser client reads a fresh token (e.g. the `csrf-token` meta tag of any page) before its next write; the pre-login token is refused. A failed login changes neither. Native clients are unaffected. |
| Password reset | Not available via API (Devise password routes are skipped app-wide). |
| Rate limiting | `POST /api/v1/auth/login` is rate limited (added in this phase — see docs/api/conventions.md → "Rate limiting"). |
| Base class | `Api::V1::BaseController < ApplicationController` — therefore also subject to `allow_browser versions: :modern` (only affects clients that identify as an outdated *browser*; native HTTP clients are not blocked) and the business-timezone `around_action`. |

Standard-contract endpoints (see conventions) answer an unauthenticated request
with the standard envelope instead of the Devise body:
`401 { success: false, error: { code: "unauthenticated", … }, request_id, message, errors }`.
The deactivated-user case still goes through Devise's failure app.

## 1b. Staff realm — API access tokens (PR #223; T-1…T-7, 2026-12-10)

Opt-in for new clients (React Native). The cookie realm above is unchanged and stays until CSRF is enforced and the
mobile app has moved to tokens (T-7). Design: `docs/api/token-authentication-design.md`.

| Aspect | Behaviour |
|---|---|
| Sign in | `POST /api/v1/auth/tokens` `{ login, password, device: { name, platform, app_version, install_id } }` → `201` (standard envelope, `Cache-Control: no-store`): `access_token` (`wpa_…`, 15 min), `refresh_token` (`wpr_…`), their expiries, `session.id` (public uuid), `user` (the `/auth/login` payload). Same credential check, failure answer and limits as `/auth/login`; no cookie. |
| Use | `Authorization: Bearer wpa_…` on any staff `/api/v1` endpoint. The token wins over a cookie on the same request; an invalid or expired Bearer token is `401` and **never** falls back to the cookie. Web pages ignore tokens. |
| Refresh | `POST /api/v1/auth/tokens/refresh { refresh_token }` → a new pair (rotation). Each refresh token works once. A retry of the same token within **10 seconds** returns the **same** pair (T-2); reuse after that revokes that device's session (only that one) and writes a durable security audit entry. |
| Lifetimes | access 15 min · idle 30 days (extended on refresh) · absolute 90 days (T-1). |
| Sessions | at most 10 live per user; the 11th sign-in revokes the least recently used (T-3). A sign-in on the same `install_id` replaces that install's session. |
| Log out | `DELETE /api/v1/auth/tokens/current` (this device), `GET /api/v1/auth/sessions` (my devices), `DELETE /api/v1/auth/sessions/:id` (one of mine; another user's is 404), `DELETE /api/v1/auth/sessions` (all mine). |
| Automatic revocation | any password change (both paths, and any future path — the session is bound to the password hash), deactivation, deletion. Revoking another user's sessions follows the existing `UserPolicy#reset_password?` authority (T-4). |
| Request ceiling | 600 requests / minute per session, logged only (T-5). |
| Storage | keyed HMAC digests only; plaintext tokens exist only in the issuing response (and, for the 10-second refresh grace window, AR-encrypted on the used refresh-token row). Ended sessions are kept 1 year; their IP is erased after 90 days (T-6). |
| Client rules | keep tokens in iOS Keychain / Android Keystore; never log them; HTTPS only. |

## 1c. Google Sign-In (G-1…G-6, 2026-12-18)

Off by default (`config/google_sign_in.yml`); every endpoint answers 404 until enabled. Design:
`docs/architecture/google_sign_in.md`; client guide: `docs/api/google-sign-in-integration.md`.

| Aspect | Behaviour |
|---|---|
| Nonce | `POST /api/v1/auth/google/nonce { purpose: sign_in \| link }` → `201 { nonce, purpose, expires_at }`. Single use, 10 minutes; `link` needs a signed-in user and is bound to them. |
| Cookie sign-in | `POST /api/v1/auth/google/session { id_token, nonce }` → `200 { user: <the /auth/login payload> }`. Same Devise `sign_in`, CSRF rotation, browser login-CSRF rule and logout as `/auth/login`. |
| Token sign-in | `POST /api/v1/auth/google/tokens { id_token, nonce, device }` → `201`, the `/auth/tokens` body (same issuer, lifetimes, refresh, revocation). |
| Verification | Google ID token only (never an access token), verified by the `jwt` gem against Google's JWKS: RS256, `iss`, `aud` ∈ configured client ids, `exp`/`iat`/`nbf`, `nonce`. No client secret is used. |
| Account | An account **linked** to the token's `sub` signs in if `active_for_authentication?` and not pending activation. *Since 2026-12-19:* with no link for `sub`, the first sign-in links automatically the account whose email equals Google's verified, authoritative email (§1d). No account or workspace is ever created. |
| Failure | One `401 unauthenticated` "Invalid credentials" for every token or nonce problem. After a valid token: `422` `auth.no_account` / `auth.account_inactive` / `auth.account_pending_activation` / `auth.account_unavailable` / `google.email_unverified`, `409` `google.identity_conflict` (§1d). `503 service_unavailable` (`Retry-After: 30`) when Google's keys cannot be obtained. |
| Linking | `GET /api/v1/me/external_identities`; `POST /api/v1/me/external_identities/google { id_token, nonce, password }`; `DELETE … { password }`. Password re-entry; audited (`external_identity_linked` / `_unlinked`, fail-closed); unlinking keeps every session. |
| Rate limits | nonce 30 / 15 min / IP; sign-in 20 / 5 min / IP (each endpoint); link + unlink 10 / 15 min / user. |

## 1d. Authentication modernization (owner-approved 2026-12-19)

Design, contract, security review and migration proposal: `docs/architecture/authentication_modernization.md`.

| Sign-in method | Status |
|---|---|
| Email one-time code — `POST /api/v1/auth/email_otp`, `…/resend`, `…/session`, `…/tokens` | New. Off by default (`config/authentication.yml` `email_otp`; also needs encryption and a live email channel). Issues the existing cookie session or API tokens. |
| Continue with Google — `/auth/google/session`, `/auth/google/tokens` | First sign-in links automatically (verified, authoritative, exactly matching email). No one-time code. |
| Ordinary password login — `POST /api/v1/auth/login`, `POST /api/v1/auth/tokens` | **Deprecated.** Works unchanged while `password_login` is on (default) and answers with `Deprecation` (+ `Sunset` when configured); `403 auth.password_login_disabled` when off. |

Password **confirmation** of sensitive actions (Google link / unlink), activation (which sets the first
password), administrative password reset, the user's own password change and the HTML sign-in pages are not
affected by the `password_login` switch.

## 1e. Phone one-time code (owner-approved 2026-12-21)

Off by default. Specification: `docs/architecture/phone_otp_sign_in.md`; state:
`docs/architecture/phone_otp_implementation_plan.md` §0. All paths are under `/api/v1/auth`.

| Endpoint | Purpose |
|---|---|
| `POST /phone_otp { phone, channel? }` | `202` with a `challenge_token` and a masked number. `phone` is a complete E.164 number. The answer is the same whether or not an account exists |
| `POST /phone_otp/resend { challenge_token, channel? }` | A new code (WhatsApp or SMS) |
| `POST /phone_otp/session { challenge_token, otp_code }` | Browser sign-in: sets the phone cookie and returns the user and a `csrf_token` |
| `POST /phone_otp/tokens { challenge_token, otp_code, device }` | Native sign-in: the `/auth/tokens` body (§1b) |
| `GET /phone_otp/csrf` | The CSRF token of the current phone session |
| `DELETE /phone_otp/session` | Ends the phone session only; the HTML sign-in stays |

| Aspect | Behaviour |
|---|---|
| Cookie | `__Host-wp_phone_session`: `Secure`, `HttpOnly`, `SameSite=Strict`, host-only. Valid for the **API only**; HTML pages ignore it |
| Identity | While the cookie is sent, the API answers as the phone user even if somebody else is signed in to the HTML application. `GET /me` shows `session.realm: "api_cookie"`. The HTML session is neither read nor written |
| Realm header | The web client sends `X-WorkPulse-Auth-Realm: api_cookie` on **every** API request it makes for a phone sign-in. With the header, a missing cookie (for example after a browser restart, which removes it while the HTML "remember me" cookie stays) is `401 auth.api_session_ended`, never the HTML user. The header is not a credential; any value counts; a Bearer token is ignored on such a request; public actions and HTML pages ignore it. Without the header, only a request that carries the cookie is in the realm |
| Ended session | `401`, code `auth.api_session_ended`, cookie cleared when one was sent. Never falls back to the HTML user. Drop cached data and read `/me` again |
| Writes | Need an exact `Origin` and the `X-CSRF-Token` returned at sign-in, else `403` |
| `Origin` | Compared exactly with the one configured value. It may be missing only on `POST /phone_otp`, `/resend` and `/tokens` (native clients) |
| Lifetime | 30 days unused, 90 days at most |
| Ends early | Number changed or no longer trusted, business deactivated, phone sign-in switched off, password change, deactivation, administrator, logout. Undoing the change does not revive it |
| Failure | Every refusal after a code is `otp.invalid`, whatever the reason |

## 2. Device realm — biometric device token

Used only by `POST /api/v1/attendance/punch`.

| Aspect | Current behaviour |
|---|---|
| Mechanism | Static per-device token: `Authorization: Bearer <token>` or `X-Device-Token: <token>`. |
| Lookup | `BiometricDevice.authenticate(token)`: active device by `token_digest` = hex SHA-256 of the token (migration `20261214100000`). Until that migration has run, and for a row without a digest yet, the lookup falls back to the token column (and fills the digest in). |
| Issuing | A token is shown **once**, on the admin response that creates the device or regenerates its token (`Cache-Control: no-store`); the device page never shows it again. A lost token is replaced with *Regenerate*. |
| Business | Derived from the device (`device.business`), never from params. |
| Failure | `401 { success: false, message: "Invalid or missing device token", errors: [] }`. |
| Rate limits | 600 requests / minute per authenticated device; past 30 failed authentications / 5 min from one IP, a failed attempt is `429` (with `Retry-After`) instead of `401`. A valid token is never refused because of other failures from the same IP. |
| Web session | Ignored — the base is `ActionController::API`; a signed-in cookie does not authenticate a punch. |

## Rules for new API work

* Do **not** read `business_id`, `branch_id`, `user_id` or `employee_id` from
  params to decide *whose* data is accessed. The business always comes from
  the authenticated principal (`current_user.business` / `device.business`);
  records are loaded through `policy_scope(...)` or `current_business.<assoc>`.
* Do not add a new authentication mechanism in controllers. The token realm
  (§1b) lives in `Api::V1::BaseController` and `OrganizationAccess::ApiTokens`.

## Known gaps (documented, not changed in this phase)

1. **CSRF is enforced for browser cookie writes only.** A native client's
   cookie-authenticated write without a token is accepted and logged.
   Planned: enforce it for all cookie requests once mobile clients use bearer
   tokens (staged: log-only → browser requests (done) → all cookie requests).
2. ~~No token authentication for React Native.~~ Implemented (§1b). Enforcing
   CSRF for **all** cookie-authenticated writes (the last stage of slice T6)
   waits for the mobile migration (T-7).
3. **Unauthenticated responses use the Devise body**, not the API envelope, on
   legacy endpoints.
4. **Device tokens**: looked up by digest. The plaintext column is still written (rollback compatibility) until a separate, approved contract migration removes it.
5. **`ensure_active_user`** (inherited from ApplicationController) would answer an
   API request with an HTML redirect; in practice Devise rejects inactive users
   first, so this path is not reached.
