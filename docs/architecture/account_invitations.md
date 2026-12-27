# Employee account invitations

Status: implemented in the WorkPulse backend on `feature/business-join-requests` (2026-12-27). Not committed or deployed. The 3asb `/activate` page is a later phase.

An administrator invites an existing, pending employee account to activate itself. The employee opens a one-time link, proves the contact stored on the account, and the existing account is activated. An invitation never creates an account, never sets a password and never accepts a new contact.

## Owner decisions (2026-12-27)

1. An invitation is bound to the exact email and phone stored on the account when it is issued, whatever the email's trust state.
2. The email code goes only to that stored email. A replacement email is never accepted.
3. Google sign-in counts only when Google's email is verified, Google is authoritative for it, and it equals the stored email exactly.
4. A successful proof upgrades the stored email to `verified` (`ContactTrust.mark_verified!`).
5. Any change to the stored email or phone invalidates the invitation (`contact_changed`).
6. Phone-only employees stay pending until phone verification is available. Their invitation is not consumed and they are not activated.
7. The phone-only claim of an existing account at `/users/sign_up` is retired. Self-registration and join requests are unchanged.
8. The one-time-code activation endpoints and the old admin invite controls are retired.
9. Opening, contact verification, activation and sign-in are separate states.
10. Google auto-linking is unchanged. Activation never creates a Google identity; the next Google sign-in links it.

## Data model

### `users.activated_at`

`User#pending_activation?` is `activated_at.nil? && encrypted_password.blank?`. Accounts with a password (legacy) are never pending.

### `account_invitations`

The table stores digests only. Each digest is a keyed HMAC from `Rails.application.key_generator` with its own key per kind: `token`, `grant`, `contact` and `challenge`.

| Column | Meaning |
|---|---|
| `token_digest` (unique) | Digest of the link token. The token itself is shown once to the administrator and never stored. |
| `email_digest`, `phone_digest` | Contact snapshot taken at issue. It is compared with constant-time comparison before every step. |
| `expires_at` | Issue time plus 7 days. |
| `opened_at` | First opening. Informational only. |
| `email_challenge_digest` | Binds the Verification challenge started for this invitation. |
| `contact_verified_at`, `verification_method` | `email_code` or `google`. |
| `grant_digest`, `grant_expires_at` | Single-use activation grant. It lasts 10 minutes and is cleared when used or revoked. |
| `used_at` | Activation happened. Single use. |
| `revoked_at`, `revoke_reason`, `revoked_by_id` | `superseded`, `revoked`, `deactivated` or `contact_changed`. |

Database guarantees:
- At most one unfinished invitation per user, and at most one used invitation per user (partial unique indexes).
- An invitation cannot be both used and revoked.
- A revoked invitation has a reason.
- A grant or a use requires verification, and verification requires a method.
- `expires_at` is later than `created_at`.

## States

```
issued ──open──▶ opened ──email code / Google──▶ contact_verified ──activate──▶ used (account activated)
   │                │                                   │
   └────────────────┴──── revoked (superseded · revoked · deactivated · contact_changed) or expired
```

- **Opening** only records `opened_at` and returns a masked preview.
- **Verification** marks the stored email verified and issues the grant. The account stays pending.
- **Activation** re-checks every rule under row locks (user first, then invitation), then sets `users.activated_at` and `used_at` in one transaction, with the audit entry `account_activated`. The audit write is fail-closed.
- **Sign-in** is a separate step after activation. It uses the ordinary `SignInEligibility` rules and the existing Devise cookie session. `signed_in: false` is a valid outcome.

Every step re-checks the whole invitation:
- it is usable (not expired, used or revoked);
- the user belongs to the business and is active;
- the business is active;
- the account is still pending;
- the contact snapshot still matches.

Any failure is the same answer, `invitation.invalid`, so the response does not reveal why.

## Administration

`POST /admin/users/:user_id/account_invitation` generates an invitation; `DELETE` on the same path revokes it.

- Who can do it: the same authority as activating or deactivating the employee (`UserPolicy#revoke_invitation?` = `toggle_active?` within the same business). `invite?` also requires the account to be active and pending.
- What generating does: it supersedes the previous invitation. The page shows the link once, with a copy button, a WhatsApp message prepared for manual sending (`wa.me`, in the employee's locale), and a note for phone-only employees.
- What revoking does: it revokes the invitation without consuming it.
- Automatic revocation: an invitation is revoked when the account is deactivated or its email or phone changes (`User` `after_save` hook).
- Audit: `account_invitation_created` and `account_invitation_revoked` are fail-closed. Automatic revocations are fail-open, because they happen inside the save that caused them. Audit entries never contain a token.
- Pages are `no-store` and `Referrer-Policy: no-referrer`. Issuing is limited to 30 per hour per administrator.

## API contract for the 3asb `/activate` page

Link format: `<3asb origin>/activate?invitation=<token>`. The origin is set by `config/account_invitations.yml`: production `https://3asb.com`; development `ACCOUNT_INVITATION_ORIGIN`, defaulting to `http://localhost:5173`.

The page must:
1. Read `invitation` from the query, then remove it from the address bar immediately with `history.replaceState`. Keep it in memory only: no storage, no analytics, no logging, no error reports.
2. Send the token only in JSON bodies, as `invitation_token`, never in a URL.
3. Treat every response as authoritative. The backend re-checks everything at each step.

All endpoints:
- are `POST`, use the standard envelope and are sent with `Cache-Control: no-store`;
- take no authentication (`security: []`);
- have the full schemas in `docs/api/openapi.yaml`.

| Step | Endpoint | Body | Success |
|---|---|---|---|
| Open | `/api/v1/auth/invitation/open` | `invitation_token` | 200 `invitation: {business_name, first_name, expires_at, email_hint, phone_hint, methods: {email_code, google}, phone_verification, contact_verified}` |
| Send code | `/api/v1/auth/invitation/email_code` | `invitation_token` | 202 OTP challenge (`challenge_token`, resend timing) |
| Resend | `/api/v1/auth/invitation/email_code/resend` | `invitation_token`, `challenge_token` | 202 OTP challenge |
| Verify code | `/api/v1/auth/invitation/email_code/verify` | `invitation_token`, `challenge_token`, `otp_code` | 200 `{activation_token, expires_at, verification_method}` |
| Google | `/api/v1/auth/invitation/google` | `invitation_token`, `id_token`, `nonce` (from `POST /api/v1/auth/google/nonce`) | 200 `{activation_token, expires_at, verification_method}` |
| Activate | `/api/v1/auth/invitation/activate` | `invitation_token`, `activation_token` | 200 `{activated: true, signed_in, user}` |

Send the session's CSRF token (`X-CSRF-Token`) on every step, as for the other public auth endpoints.
- `activate` always requires it, exactly as `POST /api/v1/auth/login`.
- The other steps require it whenever the browser already has a signed-in session cookie (the general API rule).
- Without it the answer is 403.
- After `signed_in: true` the CSRF token is rotated, so fetch a new one.

### Showing the page

- If `methods.email_code` and `methods.google` are both false and `phone_verification == "unavailable"`, the account is phone-only (or has no usable method). Explain that activation by phone is not available yet and that the administrator will follow up. Do not offer to enter an email.
- If `contact_verified` is true, the contact was already proven. The employee proves it again to get a new grant: grants are never returned by `open`.
- Show only `email_hint` and `phone_hint`. The full contacts are never returned.

### Error detail codes

| HTTP | `details[0].code` | Meaning and what the page shows |
|---|---|---|
| 422 | `invitation.invalid` | Unknown, expired, used, revoked or superseded link; changed contact; or the account is deactivated or no longer pending. Show one message: "This link can't be used. Ask your administrator for a new one." |
| 422 | `invitation.method_unavailable` | That method is off or has no stored email. |
| 422 | `otp.*` | The usual Verification codes (wrong code, expired, attempts exhausted, resend too early). |
| 401 | `invitation.google_invalid` | The Google token or nonce is invalid. Retry Google. |
| 422 | `invitation.google_mismatch` | The Google email is not the stored email, is not authoritative, or the Google account belongs to another account. |
| 503 | `invitation.google_unavailable` | Google verification is temporarily unavailable. Honour `Retry-After`. |
| 422 | `invitation.activation_failed` | The grant is missing, expired or already used. Prove the contact again. |
| 429 | rate limited | Honour `Retry-After`. |
| 403 | CSRF | Fetch a CSRF token and retry. |

## Security properties

- **Tokens.** Tokens are 256-bit, stored as keyed digests, and compared in constant time. Lookups longer than 200 characters are refused.
- **Where tokens never appear.** `invitation`, `invitation_token`, `activation_token` and `challenge_token` are filtered from parameter logging. Rate-limit keys use a digest prefix, never the token. Tokens are never in audit metadata or error messages.
- **Grant binding.** The grant is bound to purpose, invitation, user, business and secret. It lasts 10 minutes and is used once (cleared on activation).
- **Challenge binding.** The email code is bound to the challenge started for this invitation (digest of its public id). A challenge from another flow cannot verify it.
- **Concurrency.** Single use is enforced by row locks (user then invitation) and by the unique indexes. Concurrency specs cover two connections that verify, activate, revoke, deactivate or reissue at the same time.
- **Isolation.** The administrator loads the user through `policy_scope(User)`. Policies check the same business. The API derives everything from the invitation; nothing is read from client-sent ids.
- **No new accounts.** The flow never creates accounts, never sets passwords and never accepts a new contact.

## Retired

| Retired | Now |
|---|---|
| `POST /api/v1/auth/activation`, `/resend`, `/status`, `/verify`, `/complete` | 404, `no-store`; documented as deprecated in OpenAPI |
| `/users/activation` (HTML) | Redirects to sign-in with an explanatory notice |
| `/users/sign_up` phone-only account claim | Info page (activation by invitation; join a business). `POST` answers 410 and reads nothing |
| Admin "activation invite" controls, `ActivationFlow`, `ActivationInvite`, `Users::RegistrationService` | Removed, replaced by the above |
| Sign-in "activate your account" offers | The pending next step is always `{action: "activate_account", available: false}` |
| Join-request approval notice | No longer contains a link; it says the administrator will send one |

## Known limitations

- **Self-registration still needs the `account_activation` switch.** `RegistrationSubmission.available?` still requires `SignInMethods` `account_activation`. That switch is no longer used by any activation path. It is left unchanged so the join flows keep working; separating it is an owner decision.
- **Work Pulse HTML sign-in has no email-code option.** Passwordless employees who activated by invitation sign in through 3asb (email code or Google).
- **Phone verification.** Phone-only employees stay pending until phone OTP resumes (paused; see `whatsapp_otp_pause_and_resume.md`).
