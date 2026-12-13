# SEC-SIGNIN-1 — Web sign-in reveals whether an identifier has an active account

**Status:** Accepted by the owner, 2026-12-12 (explicit product decision; accepted risk).
**Scope:** the web sign-in page only (`/users/sign_in`, `Users::SessionsController`).
**Supersedes:** for that page only, the rule that a sign-in screen answers identically for every identifier.

## Decision

The web sign-in is two steps, styled after Fresha's login:

1. The person types a mobile number with a country code (Egypt +20, the default, or Saudi Arabia +966; no other
   country) or, after **Continue with email**, an email, and presses Continue. No password is asked for.
2. The answer depends on the account:
   - **A. Active account that can sign in** (`User#active_for_authentication?` and a password is set): the password
     screen. It shows the typed identifier with a "Change" link, the password field and "Keep me signed in". The form
     posts to the unchanged Devise `POST /users/sign_in`.
   - **B. Anything else** (unknown identifier, deactivated account, account still pending registration, ambiguous
     phone match): the "New to Work Pulse" screen with two choices, *Join an existing business* (ask the employer for
     the invitation link or QR code; administrator approval stays mandatory) and *Create a new business* (Contact Us
     placeholder; no business-creation workflow exists).

The owner accepted that step 2 reveals, to an anonymous visitor, **whether an identifier belongs to an active Work Pulse
account**. This is intentional and is not to be reverted to a generic answer without a new owner decision.

## What is disclosed, and what is not

| Disclosed to an anonymous visitor | Never disclosed |
|---|---|
| One bit per identifier: "active account that can sign in" vs "not" | Whether a "not" is unknown, deactivated, pending or ambiguous (all get screen B) |
| | Names, business, branch, role, the account's other contact, any account detail |
| | Whether the password is right before Devise checks it (unchanged) |

Because pending accounts land on screen B like unknown ones, the activation and registration flows keep their
enumeration parity for pending accounts. What those flows protect is still hidden.

## Abuse controls (the identifier step, `POST /users/sign_in/identifier`)

- 10 lookups per IP + typed identifier per 5 minutes, and 60 per IP per minute (the login limits, separate buckets).
  Above them, HTTP 429 with the same message for every identifier.
- **Sweep guard:** more than 30 *distinct* identifiers from one IP in an hour (repeats count once; a branch's staff
  each type their own) stops the branching for that IP. Every identifier then goes to the password screen, so a sweep
  learns nothing and nobody is locked out of signing in. Counters hold digests only.
- The login throttles on `POST /users/sign_in` are unchanged and still run before Devise authenticates.
- No CAPTCHA was added. The OTP CAPTCHA gate (fail closed, TQ-10) is unchanged and does not share counters with this
  step, so sign-in can never be blocked by the missing CAPTCHA provider.

## Unchanged (each needs its own decision to change)

- `POST /users/sign_in`: Devise strategy, callbacks, the single "Invalid login or password" answer, remember-me,
  deactivation check after the password, session handling.
- API login (`/api/v1/auth/login`, `/api/v1/auth/tokens`): one failure answer for every cause
  (`docs/api/authentication.md`, `docs/api/token-authentication-design.md` §5).
- OTP activation, recovery and registration: decoys and identical answers
  (`docs/adr_otp_verification.md`, `docs/architecture/otp_verification_architecture.md` §9).
- Account claim `POST /users`: one generic error (OA-S6 reversal, `organization-access-migration-readiness.md` §615).
- Global identifier uniqueness (D-1); no account, membership or business is created by the lookup.

## Documents and specs that assume identical web responses

| Location | Assumption | Effect of this decision |
|---|---|---|
| `docs/architecture/organization-access-migration-readiness.md` OA-S9 | Throttling against enumeration via web forms | Still true for login and sign-up. The identifier step is a deliberate disclosure; pointer added |
| `spec/requests/users/sign_in_rate_limiting_spec.rb` ("same throttled answer… no enumeration") | Throttled login answer is identical | Unchanged and still passing; the identifier step has the same property for its 429 |
| `spec/characterization/organization_access/web_session_spec.rb` | Wrong password / inactive / pending are refused | Unchanged (Devise `create` untouched) |
| `spec/requests/security/organization_access_security_spec.rb` (registration "same answer") | Account claim answers generically | Unchanged |
| `spec/requests/users/activations_spec.rb`, `spec/services/organization_access/identity/activation_flow_spec.rb` | OTP decoy parity | Unchanged |
| `spec/requests/api/v1/characterization/authentication_spec.rb`, `docs/api/authentication.md` | API login non-enumerating | Unchanged; the doc notes the web difference |
| `docs/adr_otp_verification.md`, `docs/architecture/otp_verification_architecture.md` §9 | Enumeration-safe OTP starts | Unchanged |
| `docs/security/identity_account_review_2026-12-08.md` (F2) | Cross-business identifier signal limited to reviewers | Active-account existence is now visible on web sign-in; business and details still never are |

## Implementation

- `OrganizationAccess::Identity::SignInIdentifier`: step 1's input → identifier. The national number is combined with
  the chosen code (+20 / +966 only); candidates are the international form and the national 0-form, so numbers stored
  in either form are found. Stored numbers are never rewritten.
- `OrganizationAccess::Identity::SignInResolution`: `AccountLookup.find` over the candidates; exactly one account or
  nobody (an ambiguous phone, or two forms finding different accounts → nobody); eligibility; sweep guard. Read-only.
  The password form posts the candidate that found the account, so Devise authenticates that same account.
- `Users::SessionsController#identify` / `#password` / `#new_to_work_pulse`; the typed identifier lives in the
  encrypted session, never in a URL.
- Specs: `spec/services/organization_access/identity/sign_in_resolution_spec.rb`,
  `spec/services/organization_access/identity/sign_in_identifier_spec.rb`,
  `spec/requests/users/sign_in_identifier_spec.rb`, `spec/system/sign_in_flow_spec.rb`.
