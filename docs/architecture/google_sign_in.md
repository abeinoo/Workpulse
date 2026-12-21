# Google Sign-In — architecture

**Status:** implemented on `feature/google-sign-in`. It is **off** by default (`config/google_sign_in.yml`).
**Production (2026-12-21):** `enabled: true`, with the client ids only in `GOOGLE_SIGN_IN_CLIENT_IDS` on the server, for
the 3asb web client. Without the variable it stays off (DEPLOY.md §6c).
**Owner decisions:** G-1…G-6 (2026-12-18), plus owner requirements 1–6 of the same day (§9, §11).
**Client guide:** `docs/api/google-sign-in-integration.md`.
**Amended 2026-12-19:** owner-approved authentication modernization. G-1 (linking) and G-3 (one 401) are superseded
for first sign-ins and for account outcomes after a valid token; see `docs/architecture/authentication_modernization.md` §6.

## 1. Summary

Google is an **external OpenID Connect identity provider**. WorkPulse:

* verifies Google's **ID token** itself, using the `jwt` library and Google's published keys;
* maps Google's stable `sub` to an account **that is already linked**;
* then issues its **own** existing credentials: the Devise session cookie (`/auth/google/session`) or the API
  token pair (`/auth/google/tokens`).

Google never becomes the session authority. Logout, revocation, organization and membership resolution, and
every permission check are the same code paths as for a password sign-in.

## 2. Decisions

| # | Decision |
|---|---|
| G-1 | *(Linking part superseded 2026-12-19: a first sign-in links automatically on a verified, authoritative, exactly matching email — authentication_modernization.md §6. Still true: no account or workspace is ever created through Google.)* **No account is created or linked through Google alone.** An unlinked Google account is refused like a wrong password. New people still register through the existing link → OTP → administrator-review flow, or through administrator activation. Once they can sign in, they link Google themselves. |
| G-2 | **To link:** an authenticated WorkPulse session, plus the account's current password, plus an ID token carrying a link nonce issued to that same user. |
| G-3 | **Every sign-in refusal is one identical `401 unauthenticated` "Invalid credentials"**, whatever the reason. *(Since 2026-12-19 this holds for every token and nonce problem; after a VALID token the account outcomes are explicit `auth.*` codes — authentication_modernization.md §7.)* |
| G-4 | **Provider outage:** `503 service_unavailable`, with `Retry-After: 30` and detail `google.unavailable`. |
| G-5 | **Self-service unlink** with the password. The row is soft-unlinked (`unlinked_at`, `unlinked_by_id`). Existing sessions are kept. |
| G-6 | **One global switch**, off by default. Every endpoint answers 404 until it is on **and** at least one client id is configured. |

## 3. What is never done

* No Google client secret, and no authorization-code exchange. Only ID tokens are verified.
* No lookup or linking by email on the explicit link (G-2) or on a sign-in with an existing link. *(Since
  2026-12-19 the first sign-in of an unlinked Google account may link by email — authentication_modernization.md §6.)*
* No Google access token is accepted. It is not a JWT signed by Google's OIDC keys, so verification fails.
* No ID token, nonce, password or JWKS body is ever logged.
* No change to password login, OTP, activation, registration, permissions or roles.

## 4. Data model (migration `20261218100000_create_external_identities`)

**`external_identities`** (tenant category: `direct`)

| Column | Meaning |
|---|---|
| `business_id`, `user_id` | Owner. A composite FK onto `users (id, business_id)` keeps the row's business equal to its user's business (owner requirement 3). The model validates the same rule. `ON DELETE CASCADE`: a credential, like an API session. |
| `provider` | Always `google` (check constraint). |
| `subject` | Google `sub`, at most 255 characters, never blank. |
| `email` | Display only. |
| `linked_at`, `last_sign_in_at` | When the link was made, and the last Google sign-in. |
| `unlinked_at`, `unlinked_by_id` | Soft unlink. These keep the audit trail. |

There are two partial unique indexes, both `WHERE unlinked_at IS NULL`:

* `(provider, subject)`: one live link per Google account;
* `(user_id, provider)`: one Google account per user.

These indexes are the final guard against concurrent linking.

Prerequisite index: a unique index on `users (id, business_id)`. It is additive, and `users.id` is already unique.

**`external_identity_nonces`** (tenant category: `infrastructure`)

* `nonce_digest`: keyed HMAC, unique.
* `purpose`: `sign_in` or `link`.
* `user_binding`: keyed HMAC of the user id. It must be present exactly when the purpose is `link`.
* `expires_at`, `consumed_at`.

No plaintext nonce and no user id are stored.

## 5. ID token verification (`Google::IdTokenVerifier`, `Google::KeySet`)

All cryptography and claim validation is done by **`jwt` 3.x**:

* RS256 only, so `none`, HS256 and algorithm confusion are refused;
* the key is chosen by `kid` from the JWKS;
* `iss` must be `https://accounts.google.com` or `accounts.google.com`;
* `aud` must be one of the configured client ids;
* `exp`, `nbf` and `iat` are checked with 30 seconds of clock skew;
* `sub`, `iat`, `exp`, `aud`, `iss` and `nonce` are required.

WorkPulse adds three checks:

* the `nonce` claim is compared with the issued nonce in constant time;
* `sub` must be a non-blank string of at most 255 characters;
* with several audiences, `azp` must be a configured client id. With a single audience, any `azp` is accepted, because Android tokens carry their own client id there.

**`KeySet` only downloads public keys (owner requirement 4).** Review notes:

* **Why it is custom:** `googleauth` downloads keys with `Net::HTTP` and no timeout you can configure, so a Google outage could hold Puma threads. `KeySet` uses TLS with peer verification, 2 s connect / 3 s read timeouts, a 5 s overall deadline, and a 64 KiB body cap enforced while the body streams in.
* **Outage backoff:** after a failed fetch, no new fetch is attempted for 30 seconds. During that time requests are answered at once, from stale known keys or as `Unavailable`, instead of each one waiting out a timeout behind the lock.
* **Caching:** in process, per Puma worker, for Google's `Cache-Control: max-age`, clamped to 5 min … 24 h (1 h when absent). That is about one request per worker per hour.
* **Rotation:** a `kid` that is not cached triggers at most **one refetch per minute**. A token signed with a key Google has not published fails as `invalid`.
* **Unknown keys are never accepted (owner requirement 5).** If the refetch for an unknown `kid` fails, the result is `Unavailable` (503), never a cached key. The same applies within the backoff window after any failed fetch. When a scheduled refresh fails, keys already cached stay usable for **at most 6 hours** past expiry, then the result is `Unavailable`.
* **Filtering:** only RSA keys with a `kid` are kept, with `use` = `sig` (or absent) and `alg` = `RS256` (or absent). A malformed or empty document counts as a failed fetch.
* **Maintenance cost:** roughly 150 lines. The only external contract is the JWKS URL and its JSON format, both stable OIDC standards. `spec/services/organization_access/identity/google/key_set_spec.rb` covers caching, clamping, the stale grace period, unknown-`kid` behaviour, filtering and the HTTP limits.

## 6. Nonces (`Google::Nonces`)

* A nonce is 32 random bytes, URL-safe, valid for 10 minutes, for one purpose, and usable **once**.
* It is consumed by one `UPDATE … WHERE consumed_at IS NULL AND expires_at > now`, so of two concurrent uses exactly one wins. This is the replay protection.
* A link nonce is bound to the user who requested it.
* The nonce is checked as *usable* **before** the token is verified, so a bad nonce costs no key fetch. It is consumed **after** the token verifies, so an invalid token does not burn a valid nonce.
* Expired rows older than one hour are deleted, at most 500 at a time, whenever a new nonce is issued.

## 7. Sign-in (`Google::SignIn`)

The steps run in this order:

1. The nonce is usable.
2. The token verifies.
3. The nonce is consumed.
4. A live identity exists for the `sub`.
5. The user passes `active_for_authentication?`, is not pending activation, and the identity's business equals the user's.

On success, `last_sign_in_at` is updated.

Every failure is the same `:invalid`. Only a key outage is `:unavailable`. The reason is logged as `google_sign_in.refused` with one of `nonce`, `token`, `not_linked` or `account`.

Account states:

* **Deactivated or suspended** (`active = false`): refused.
* **Pending activation** (no password): refused.
* **`pending_review`, `rejected`, `expired`:** these are `RegistrationRequest` states, and no `User` exists in them, so there is nothing to sign in to.

## 8. Linking (`Google::Link`)

The steps run in this order:

1. The password proof.
2. The link nonce is usable for this user.
3. The token verifies.
4. `email_verified` is true.
5. The nonce is consumed.
6. Under the user row lock: no live link for this user or for this `sub`. Then the row is created and the audit entry `external_identity_linked` is written. The audit write is fail-closed (`log_audit!`), so the link rolls back if it cannot be recorded.

A lost race on a unique index returns `:already_linked`. This is proven with two database connections in `link_concurrency_spec.rb`.

## 9. Unlinking (`Google::Unlink`)

The steps run in this order:

1. The password proof.
2. Under the user row lock, the live identity exists.
3. The account still has another way to sign in: a password, and an email or phone number. Otherwise the answer is `:last_sign_in_method` (owner requirement 1).
4. The row is soft-unlinked and the audit entry `external_identity_unlinked` is written. The audit write is fail-closed.

**Sessions and API tokens are untouched (owner requirement 2).** They are bound to the password, and "log out all devices" stays available.

## 10. Endpoints

All endpoints use the standard contract and send `Cache-Control: no-store`. They answer 404 while the feature is disabled.

| § | Endpoint | Auth | Rate limit |
|---|---|---|---|
| 10.1 | `POST /api/v1/auth/google/nonce` | public (`sign_in`); signed in (`link`) | 30 / 15 min / IP |
| 10.2 | `POST /api/v1/auth/google/session` | public; a browser needs its session's CSRF token | 20 / 5 min / IP |
| 10.3 | `POST /api/v1/auth/google/tokens` | public; 404 while API tokens are disabled | 20 / 5 min / IP |
| 10.4 | `GET /api/v1/me/external_identities` | signed in | — |
| 10.5 | `POST /api/v1/me/external_identities/google` | signed in, plus password | 10 / 15 min / user |
| 10.6 | `DELETE /api/v1/me/external_identities/google` | signed in, plus password | 10 / 15 min / user (shared with 10.5) |

Request and response examples are in `docs/api/google-sign-in-integration.md`.

## 11. Audit

| Event | Action | Notes |
|---|---|---|
| Link | `external_identity_linked` | Actor: the user. Auditable: the identity. Metadata: provider, identity id, user id, Google email. |
| Unlink | `external_identity_unlinked` | Same fields. The row itself is kept. |
| Token sign-in | `api_session_created` | Unchanged, written by `ApiTokens::Issuer`. |

A cookie sign-in writes no audit entry, the same as the password login. It is recorded only in `last_sign_in_at`.

## 12. Tests

All tests run without network access or Google credentials. A locally generated RSA key signs the tokens, and the process `KeySet` is given a stub fetcher (`spec/support/google_sign_in_helpers.rb`).

* `spec/services/organization_access/identity/google/*_spec.rb`: key set, verifier, nonces, sign-in, link, unlink, ownership constraints, and two-connection concurrency.
* `spec/requests/api/v1/auth/google_sign_in_spec.rb`: every endpoint, refusals, enumeration resistance, replay, outage, CSRF, rate limits, and password-login and Bearer regressions.

## 13. Operations

To enable Google Sign-In:

1. Create OAuth client ids in Google Cloud (web, iOS, Android).
2. Set `GOOGLE_SIGN_IN_CLIENT_IDS` (comma-separated) and `enabled: true` for the environment. The variable
   replaces the file's `client_ids` list. It does not change `enabled`.
3. Allow outbound HTTPS to `www.googleapis.com`.
4. Restart. Under Docker Compose, recreate the web container: `restart` keeps the old environment.

Nothing else is needed: no secret, no job, no recurring entry.

To roll back: set `enabled: false`, or remove every client id. Links are kept and become usable again when it is
switched back on.

**Production** already has `enabled: true` and commits no client id. The server's `.env` supplies
`GOOGLE_SIGN_IN_CLIENT_IDS`, and `docker-compose.yml` passes it to the web container. Activation, the readiness
check (it prints no secret) and rollback without a code change are in DEPLOY.md §6c.
