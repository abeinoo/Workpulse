# Google Sign-In — client integration guide (React Web / React Native)

**Audience:** developers of the 3asb React Web and React Native clients.
**Backend design:** `docs/architecture/google_sign_in.md`.
**Contract:** `docs/api/openapi.yaml` (tag *Authentication*).

Google proves **who** the person is. WorkPulse still decides whether that person may sign in, and it issues its
**own** session cookie or API tokens. After a Google sign-in, everything else works exactly as after a password
sign-in: `GET /api/v1/me`, permissions, refresh, and logout.

## 1. Before you start

* The backend must have Google Sign-In enabled. While it is disabled, every endpoint below answers **404**. Treat a
  404 from `POST /auth/google/nonce` as "hide the Google button".
* Use the **web client id** that the backend lists in `GOOGLE_SIGN_IN_CLIENT_IDS`:
  * **Web:** use it as the GIS `client_id`.
  * **Android:** use it as `serverClientId` / `webClientId`.
  * **iOS:** use the iOS client id (configured on the backend too) or the web client id as `serverClientID`, whichever the backend lists.
* No client secret exists or is needed. Never put one in a client.
* Send `Accept: application/json` and `Content-Type: application/json`.
* Responses use the standard envelope: `{ success, data, meta, request_id }`, or `{ success: false, error: { code, message, details }, … }`.

## 2. The flow (sign-in)

```
client                          WorkPulse                        Google
  | POST /auth/google/nonce  -->  | (single-use, 10 min)           |
  | <-- { nonce }                 |                                |
  | ---- sign in with Google, passing `nonce` --------------------> |
  | <--------------------------------------- ID token (JWT, nonce) |
  | POST /auth/google/session or /auth/google/tokens               |
  |      { id_token, nonce } -->  | verifies token + nonce,        |
  |                               | finds the LINKED account       |
  | <-- WorkPulse session/tokens  |                                |
```

* **Always request a fresh nonce** right before opening the Google prompt. A nonce works once, for 10 minutes.
* **Send Google's ID token** (`credential` in GIS, `idToken` in native SDKs). Never send a Google access token.

### 2.1 Get a nonce

```http
POST /api/v1/auth/google/nonce
{ "purpose": "sign_in" }
```

```json
201
{ "success": true,
  "data": { "nonce": "q1Vw…43 chars…", "purpose": "sign_in", "expires_at": "2026-12-18T10:10:00Z" },
  "meta": {}, "request_id": "…" }
```

Pass `data.nonce` to Google:

* **Web:** `google.accounts.id.initialize({ client_id, nonce, callback })`.
* **Android:** Credential Manager `GetGoogleIdOption.Builder().setNonce(nonce)`.
* **iOS:** GoogleSignIn 7.1+, `signIn(withPresenting:hint:additionalScopes:nonce:)`.

### 2.2a React Web — cookie session

```http
POST /api/v1/auth/google/session
X-CSRF-Token: <token from GET /api/v1/auth/csrf>
{ "id_token": "<Google credential JWT>", "nonce": "<the nonce>" }
```

```json
200
{ "success": true,
  "data": { "user": { "id": 42, "first_name": "Sara", "last_name": "Ali", "email": "sara@example.com",
                      "phone_number": "+201000000000", "role": "staff", "permissions": ["view_attendance"],
                      "manages_area": false, "manages_branch": false, "business_id": 7,
                      "self_service": { "can_create_requests": true, "can_view_own_attendance": true,
                                        "can_view_own_payroll": true, "can_check_in": true },
                      "checkin_branch_ids": [3] } },
  "meta": {}, "request_id": "…" }
```

* `data.user` is exactly the `/api/v1/auth/login` payload.
* A session cookie is set and the **CSRF token rotates**. Call `GET /api/v1/auth/csrf` again before the next write.
* A browser request without a valid CSRF token gets `403`, the same rule as the password login.
* Log out with the existing `DELETE /api/v1/auth/logout`.

### 2.2b React Native — API tokens

```http
POST /api/v1/auth/google/tokens
{ "id_token": "<Google ID token>", "nonce": "<the nonce>",
  "device": { "name": "Pixel 8", "platform": "android", "app_version": "2.3.0", "install_id": "<stable uuid>" } }
```

```json
201
{ "success": true,
  "data": { "access_token": "wpa_…", "access_token_expires_at": "2026-12-18T10:15:00Z",
            "refresh_token": "wpr_…", "refresh_token_expires_at": "2027-01-17T10:00:00Z",
            "session": { "id": "5b0e…" }, "user": { "id": 42, "…": "the /auth/login payload" } },
  "meta": {}, "request_id": "…" }
```

* The body is identical to `POST /api/v1/auth/tokens`.
* Refresh with `POST /api/v1/auth/tokens/refresh`. Log out with `DELETE /api/v1/auth/tokens/current`, or `DELETE /api/v1/auth/sessions` for all devices.
* Store tokens in the Keychain / Keystore, and never log them.
* **404** here means API tokens are disabled on that environment.

### 2.3 Sign-in errors

| HTTP | `error.code` | Meaning | Client action |
|---|---|---|---|
| 401 | `unauthenticated` ("Invalid credentials") | Any refusal: no WorkPulse account is linked to this Google account; the account is deactivated or not activated yet; the token is invalid, expired or for another app; the nonce is used, expired or unknown. **Deliberately not distinguishable.** | Say "We couldn't sign you in with Google. If you haven't linked Google yet, sign in with your password and link it in your profile." |
| 403 | `forbidden` (CSRF) | Browser request without the session CSRF token. | Fetch `GET /api/v1/auth/csrf`, then retry. |
| 429 | `rate_limited` | Too many attempts (`Retry-After` header, in seconds). | Wait. |
| 503 | `service_unavailable`, details `google.unavailable` | WorkPulse cannot reach Google right now (`Retry-After: 30`). | Offer the password sign-in. |

**There is no sign-up through Google.** New employees use the existing registration link (with a one-time code) and
administrator approval, or their administrator's activation. Once they can sign in with a password, they link Google.

## 3. Linking Google to an account (profile screen)

The user must be signed in, by cookie or Bearer token, and must re-enter their **WorkPulse password**.

1. `POST /api/v1/auth/google/nonce` with `{ "purpose": "link" }`. This needs the signed-in session, and the nonce is bound to that user.
2. Run the Google prompt with that nonce.
3. Send the link request:

```http
POST /api/v1/me/external_identities/google
{ "id_token": "<Google ID token>", "nonce": "<link nonce>", "password": "<current WorkPulse password>" }
```

```json
201
{ "success": true,
  "data": { "provider": "google", "email": "sara.ali@gmail.com", "linked_at": "2026-12-18T10:02:11Z",
            "last_sign_in_at": null },
  "meta": {}, "request_id": "…" }
```

| HTTP | `details[0].code` | Meaning |
|---|---|---|
| 422 | `google.password_invalid` | Wrong current password. |
| 422 | `google.token_invalid` | The ID token or link nonce is invalid, expired or already used. Get a new nonce and retry. |
| 422 | `google.email_unverified` | Google has not verified that Google account's email. |
| 409 | `google.already_linked` | This Google account is linked to an account, or this account already has a Google account linked. |
| 503 | `google.unavailable` | Google is unreachable. Retry later. |
| 429 | — | 10 link / unlink attempts per 15 minutes per user. |

## 4. Listing and unlinking

```http
GET /api/v1/me/external_identities
```

```json
200 { "success": true, "data": [ { "provider": "google", "email": "sara.ali@gmail.com",
                                    "linked_at": "2026-12-18T10:02:11Z", "last_sign_in_at": "2026-12-18T11:30:00Z" } ],
      "meta": {}, "request_id": "…" }
```

```http
DELETE /api/v1/me/external_identities/google
{ "password": "<current WorkPulse password>" }
```

```json
200 { "success": true, "data": { "provider": "google", "unlinked": true }, "meta": {}, "request_id": "…" }
```

* Errors: `422 google.password_invalid`, `404 google.not_linked`, and `422 google.last_sign_in_method` (the account would have no other way to sign in; not expected in practice).
* Unlinking does **not** sign the user out anywhere. Existing sessions and devices stay valid.
* Some HTTP clients drop bodies on `DELETE`. Make sure yours sends the JSON body.

## 5. Checklist

* [ ] Hide the Google button when `POST /auth/google/nonce` answers 404.
* [ ] Request a new nonce for every Google prompt. Never reuse one.
* [ ] Send the **ID token**, never an access token.
* [ ] Web: send `X-CSRF-Token`, and refresh it after sign-in.
* [ ] Native: use `/auth/google/tokens`, store tokens securely, and keep a stable `install_id`.
* [ ] Show one generic message for every 401. Don't guess the reason.
* [ ] Offer the password sign-in on 503.
* [ ] Link and unlink from the profile screen, with the password.
