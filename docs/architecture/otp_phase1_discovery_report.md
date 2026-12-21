# Work Pulse — Centralized OTP System
## Phase 1 Discovery Report (read-only; nothing implemented)

**Baseline:** `main` @ `4f7fa90d`, 2026-12-10. **Method:** I read the code, schema, docs and specs. I made no code, schema,
config or test changes and ran no specs, migrations or servers.
**Labels used below:** **[FACT]** = verified in the repository (file cited) · **[INFERRED]** = follows from existing
behaviour · **[REC]** = my recommendation · **[DECISION]** = needs Ahmed's approval.

---

## 1. Product vision as I understand it

Work Pulse needs **one way to prove that a person controls a phone number or email address**. Several workflows can then use
that proof, each with its own rules:

- **Activation:** an employee created by an admin proves they own the contact on file, sets a password, and can then sign in.
- **Self-registration:** a person asks to join a business. They prove they own a contact, but **only an admin's approval**
  makes them a member.
- **Forgot password:** a person proves they own a contact and gets a **narrow, short-lived right to set a new password and
  nothing more**.
- **Contact verification / change:** a contact counts as verified only after the person proves they own it, and a new contact
  replaces the old one only after it is verified.
- **Later:** step-up confirmation for sensitive actions, reusing the same engine.

The OTP engine **proves possession of a contact and nothing else**. It never decides membership, permissions, account status
or business access. Those decisions stay with the workflow that asked for the proof. Normal login stays password-only. SMS,
email and WhatsApp all go through provider-independent adapters.

> **Superseded in part (later decisions; this report is otherwise kept as the historical record of 2026-12-10).**
> "Normal login stays password-only" no longer holds for **API sign-in**: email codes (owner, 2026-12-19,
> `authentication_modernization.md`) and phone codes (owner, 2026-12-21, CG-011-D1…D5, `phone_otp_sign_in.md`, not yet
> implemented) sign an API client in without a password. The WorkPulse HTML sign-in stays password-only, and a phone
> sign-in never authenticates HTML views (owner, 2026-12-21, Phase A review Q5).

---

## 2. Required OTP use cases

| # | Use case | Who starts it | Authenticated? | What the proof unlocks | Purpose key [REC] |
|---|---|---|---|---|---|
| A | First-time account activation | Employee (after admin creates the account) | No | Set the first password on a pending account; mark that contact verified | `account_activation` |
| B | Self-registration | Prospective employee | No | Create a *pending* registration request with a verified contact | `registration` |
| C | Forgot password | Account holder | No | A password-reset grant (single use, about 10 min) | `password_recovery` |
| D1 | Verify an existing contact | Signed-in user | Yes | Set `*_verified_at` on that contact | `contact_verification` |
| D2 | Verify a new contact before it replaces the old one | Signed-in user (or admin-initiated, see §16) | Yes | Swap the contact in, already verified | `contact_change` |
| E | Step-up confirmation (future) | Signed-in user | Yes | A one-time confirmation for one named operation | `step_up:<operation>` (reserved, not built) |

---

## 3. Expected user journeys

**A. Activation (admin-created employee)**
1. An admin creates the employee in the existing employee form. The account is "Pending Registration" because it has no
   password **[FACT]** `app/views/admin/users/show.html.erb:105-108`, `ApplicationHelper` badge.
2. *(optional, [DECISION] OTP-D5)* The system sends an **activation invite**: a message with a link to the activation page. The
   link carries **no secret**, because the OTP is the proof.
3. The employee opens "Activate account" and enters their phone number or email.
4. The page offers only the channels that **this identifier type** can use (a phone number offers SMS or WhatsApp; an email
   offers email). The response is the same whether or not an account exists.
5. The employee enters the OTP. The server checks that the account is eligible (active, no password yet), marks the contact
   verified and issues a short activation grant.
6. The employee sets a password. The grant is used up, the account becomes registered, and the employee is signed in (current
   behaviour, D3 of 2026-11-15) or redirected to login ([DECISION] OTP-D9).

**B. Self-registration**
1. The person opens a **business-specific registration link or code** ([DECISION] OTP-D3). The plain `/users/sign_up` page
   cannot name a business.
2. They enter their name and phone or email, then verify it by OTP.
3. A `RegistrationRequest` is created as `pending_review`. The page says "Request submitted, your employer will review it."
   It says the same thing in every case, including when the contact already belongs to an account.
4. A business reviewer (permission: [DECISION] OTP-D4) approves, rejects or requests changes.
5. On approval, the system creates a pending account through `OrganizationAccess::Accounts.build`, with the contact recorded as
   verified at registration. The person is told by the channel they verified.
6. The person finishes setup through **flow A** (OTP plus set password). Approval therefore never depends on how old the
   original verification is (this answers "approval after verification expired"), and the password is never stored on a
   pending request.

**C. Forgot password**
1. "Forgot password?" → the person enters a phone number or email.
2. They pick SMS or WhatsApp for a phone number; email has only one channel. The choice depends only on the identifier they
   typed, never on the account (see the contradiction in §16).
3. The response is always "If an account exists, we sent a code", and the next screen is identical in every case.
4. The OTP is checked, and the server issues a **password-reset grant** bound to that user and their current password hash,
   expiring in about 10 minutes.
5. The person sets a new password. The grant is used up, an audit entry is written, every existing cookie session ends
   (Devise salt, §4), and the person is sent to login.

**D. Contact verification and change (signed in)**
- *Verify:* in Profile → Contact, choose "Verify" next to the phone or email, enter the OTP, and the contact shows as
  verified.
- *Change:* enter the new number or email, receive an OTP **at the new contact**, enter it, and the contact is swapped in
  already verified. The old contact gets a notice where one is available ([DECISION] OTP-D12). Re-entering the current
  password before the change is recommended.

---

## 4. Current authentication architecture (verified)

| Area | What exists | Evidence |
|---|---|---|
| Identity model | A single `User` model is both the account (Organization & Access, OA) and the employee profile (Workforce, WF), split by **column ownership** ("stewardship"). There is no Employee table (decision D1, 2026-10-22). | `docs/architecture/module-boundaries.md` §3.2 |
| Tenancy | Each `User` belongs to exactly one `Business` (D-1, 2026-12-08). **Email, phone and ID-card number are globally unique.** | `app/models/user.rb:32,108-113`; unique indexes in `db/schema.rb` (`index_users_on_email`, `_phone_number`); `docs/security/identity_account_review_2026-12-08.md` |
| Contact rule | At least one of phone or email is required, which already matches the approved policy. | `User#phone_or_email_present` |
| Normalization | Email is lower-cased. Phone keeps digits plus a leading `+`, but is **not stored in E.164**: an Egyptian `01…` number may be stored in national form. `PhoneNumber` matches equivalent formats (Egypt rule only, plus Arabic-Indic digits). | `user.rb` `normalizes`; `app/lib/phone_number.rb` |
| `phonelib` gem | In the Gemfile but **not used anywhere**. | `grep` of app/config/lib |
| Verification state | **None.** No `*_verified_at` columns and no confirmable module. | `db/schema.rb` users table |
| Devise | `database_authenticatable, registerable, recoverable, rememberable`. Login by email or phone (`authentication_keys [:login]`). `reset_password_within 6.hours`. Lockable and confirmable are off. | `user.rb:4`, `config/initializers/devise.rb` |
| Web login | `Users::SessionsController` is a bare Devise controller with **no rate limit** (OA-S9 is still open). | `app/controllers/users/sessions_controller.rb` |
| "Registration" today | **Not self-registration.** `POST /users` lets someone **claim a pre-created passwordless account by mobile number alone**. This is an accepted risk (owner decision 2026-11-15, reverting the OA-S6 invite link), and the code says "a future OTP step belongs between eligibility and activation". It is rate-limited per IP + hashed phone (5/15 min) and per IP (20/15 min), uses one generic error, and has a `with_lock` re-check. | `app/services/users/registration_service.rb`, `app/controllers/users/registrations_controller.rb`, `docs/architecture/organization-access-migration-readiness.md` (OA-S6 reversal) |
| Password reset | **No self-service reset.** Devise `:passwords` routes are skipped. An admin resets the password at `admin/users/:id/password` (`UserPolicy#reset_password?` → `controls_account?`), which writes directly from the controller to `UserAuditLog`. | `config/routes.rb:2-4`, `app/controllers/admin/user_passwords_controller.rb` |
| Self password change | `profile/passwords` uses `update_with_password` + `bypass_sign_in` and writes a `UserAuditLog`. | `app/controllers/profile/passwords_controller.rb` |
| Session invalidation | The Devise session stores the password salt, so **a password change ends every other cookie session**. Remember-me also uses the salt. Deactivation is enforced on every request (`ensure_active_user`, `active_for_authentication?`). | Devise behaviour (no spec locks the salt part); `application_controller.rb:47` |
| API auth | `/api/v1` uses the **same session cookie**, with CSRF skipped (F6). `POST /api/v1/auth/login` is rate-limited and returns one failure message for every cause. **There is no API for registration or password reset.** Token auth is designed in PR #223 (open, T-1…T-7 undecided); it binds tokens to a password fingerprint and lists `password_changed` revocation hooks. | `docs/api/authentication.md`, `app/controllers/api/v1/sessions_controller.rb`, `WorkPulse-token-design/docs/api/token-authentication-design.md` §4, §8 |
| Onboarding | `EmployeeDataRequest` (submitted by a manager, approved by a reviewer) creates a **passwordless** `User`. It has an append-only revision and event history, a national-ID `DuplicateGuard` (advisory lock), and the permissions `create/review/approve_employee_requests`. | `app/models/employee_data_request.rb`, `app/services/employee_data_requests/*` |
| Account write interface | `OrganizationAccess::Accounts` (`build`, `stage`, `stage_role`, `toggle_active!`, `transfer_ownership!`) owns `email`, `phone_number`, `active`. Enforced by `spec/architecture/organization_access_account_interface_boundary_spec.rb`. | `app/services/organization_access/accounts.rb` |
| Contact edit rules | `phone_number` and `email` are in `PROFILE_ATTRIBUTES`, so **the user can edit them on their own record**. An admin can edit them only if they `covers?` the target. | `app/policies/user_policy.rb:4-22,52-63` |
| Audit | `audit_logs` has **`actor_id NOT NULL` (FK to users) and `business_id NOT NULL`**, so an event with no known user (unknown-identifier request, anonymous registration) **cannot be written there**. `log_audit!` fails closed. A durable path (`Audit::DurableEntry`) exists. `user_audit_logs` allows only two actions. | `db/schema.rb`, `app/models/concerns/audit_loggable.rb`, `app/models/user_audit_log.rb` |
| Notifications | **None.** The `notifications` table is a leftover with no model; `users.notification_preferences` is unused. | module-boundaries §16, §20.1 |
| Email | **No working mailer**: no mailer class besides `ApplicationMailer` (`from@example.com`), production SMTP commented out, and Devise views only. | `app/mailers/application_mailer.rb`, `config/environments/production.rb:57-66` |
| SMS / WhatsApp / outbound HTTP | **None.** The app makes no outbound HTTP calls today. | module-boundaries §16 |
| Jobs | Solid Queue with one `"*"` worker pool (`JOB_CONCURRENCY`) and recurring jobs in `config/recurring.yml`. | `config/queue.yml`, `config/recurring.yml` |
| Rate limiting | Rails `rate_limit` with `Api::RateLimitStore` → `Rails.cache` (Solid Cache in production; **null store in test, so limits are off there**). | `app/lib/api/rate_limit_store.rb` |
| Secrets | `credentials.yml.enc` plus ENV (R2 keys, DB). `assume_ssl true`, `force_ssl false`. No `encrypts` in use yet. | `config/` |
| Platform Admin | **Not implemented.** ADR D-2 is accepted: a separate `PlatformAdmin` model, separate host and cookie, **TOTP as the mandatory second factor, no email password reset**, and its own `platform_audit_events` table. | `docs/adr_platform_admin_identity.md` §1.1, §3 |
| Domains and gate | Six domains plus Shared Kernel and Infrastructure. `script/architecture/dependency_inventory.rb` maps `app/services/(organization_access|users|approvals)/` → OA. Boundary specs live in `spec/architecture/`. | module-boundaries §2, §15-16 |
| Relevant specs | `spec/requests/users/{registrations,registration_rate_limiting,phone_sign_in}_spec.rb`, `spec/services/users/registration_service{,_concurrency}_spec.rb`, `spec/requests/api/v1/characterization/authentication_spec.rb`, `spec/requests/security/*`, `spec/architecture/*`. | `spec/` |

---

## 5. Existing capabilities to reuse

| Capability | Reuse for |
|---|---|
| `OrganizationAccess::Accounts.build` / `stage` | Creating the account when a registration is approved; swapping a contact. Extend `stage` so a contact change clears its verification. |
| `Users::RegistrationService` structure (rules first, no oracle, `with_lock` re-check, `log_audit!`) | Template for the activation and recovery services. The activation service *is* this service with an OTP grant inserted. |
| `User.find_by_phone_login` + `PhoneNumber.comparison_key` | Resolving an identifier to at most one account; building the **destination digest** key. |
| Rails `rate_limit` + `Api::RateLimitStore` | Per-IP throttles at the edge. |
| `generates_token_for` (used before for `account_claim`) or Devise `recoverable` columns | The password-reset grant (§9). |
| `AuditLoggable#log_audit!` | Audit of state changes on known users (actor = the user, as `RegistrationService` already does). |
| `EmployeeDataRequest` patterns (revisions, events, reviewer, `DuplicateGuard` advisory lock) | Shape of the `RegistrationRequest` aggregate and its review UI. |
| Solid Queue | Delivery jobs, retries, expiry sweeps. |
| ActionMailer | The email channel. The adapter *is* ActionMailer's delivery method; no custom email client. |
| Token design PR #223 (password fingerprint, `password_changed` revocation) | A password reset automatically kills future API tokens too. |
| `filter_parameter_logging` | Add `code`, `otp`, `grant`. |
| Precedents: tenant-ownership registry and architecture boundary specs | Classifying new tables and guarding the engine's boundaries. |

---

## 6. Gaps between today and the requirements

1. **No verification state on contacts.** No existing contact is verified, so a strict rule that only verified contacts can
   receive a recovery code would leave **every current user unable to recover** on day one. → [DECISION] OTP-D2.
2. **Activation proof is the phone number alone** (accepted risk). Email-only pending accounts **cannot activate at all**
   today (registration is phone-only). OTP-based activation reverses the 2026-11-15 decision and changes current behaviour.
   → [DECISION] OTP-D1.
3. **True self-registration does not exist**, and there is no public way to identify a business. A business has only a
   numeric `id`, no slug or join code.
4. **No self-service password recovery** (web or API).
5. **No delivery infrastructure at all:** no SMS, no WhatsApp, no outbound HTTP, no working email.
6. **Phones are not stored in E.164**, and the business has no country setting, so it is unclear how to address a
   national-format number (e.g. Saudi `05…`) for SMS. Only an Egyptian rule exists.
7. **Audit cannot record anonymous events** (`audit_logs.actor_id NOT NULL`).
8. **Contacts can be changed without proof**, by the user themselves (`PROFILE_ATTRIBUTES`) or by an admin.
9. **Web login and the planned OTP endpoints have no throttle** (OA-S9).
10. **No API surface** for registration or recovery, and mobile authentication still uses the session cookie (F6, PR #223
    pending).

---

## 7. Recommended domain boundaries [REC]

| Concern | Owner | Notes |
|---|---|---|
| **OTP engine** (`Verification::*`): challenge issue/verify/consume, code generation and digest, purpose policies, attempt/resend/expiry, destination throttles | **Infrastructure** (like `Audit::*`) | Knows *purposes*, *destinations* and an opaque *subject reference*. **Must not reference** `User`, `Business`, `PermissionRole` or any domain service. A boundary spec enforces this. |
| **Delivery** (`Messaging::*`): channel registry, provider adapters, delivery job, delivery records, provider callbacks | **Infrastructure** | No knowledge of OTP semantics beyond "send this text or template to this destination". Reusable later for other notifications. |
| **Account lifecycle, activation, password recovery, contact verification and change** | **Organization & Access** (`OrganizationAccess::Identity::*` or `app/services/users/*`, both already mapped to OA) | OA owns `email`, `phone_number`, `encrypted_password`, `active` (§3.2). These workflows call the engine and decide eligibility themselves. |
| **Registration requests and their review** | **Organization & Access** (account creation) with a Workforce read/write contract for profile fields | The approval writes the account through `Accounts.build`. Names and other WF-stewarded fields go through a WF-owned attribute builder, as `EmployeeDataRequests::EmployeeAttributes` does today. Alternative: feed approved registrations into the existing `EmployeeDataRequest` review ([DECISION] OTP-D4). |
| **Security auditing** | Workflows → `log_audit!` (known user) / `registration_request_events` (anonymous). The engine's own rows (challenges, deliveries) are the security record. | No change to `audit_logs` schema. |
| **Platform Admin** | `platform` domain (D-2) | Uses **TOTP** per D2-Q5 and **does not use** the OTP engine in v1. It may reuse `Messaging::*` adapters later (no identity coupling). It never shares challenge rows. |

The dependency direction is one-way: OA workflows depend on Verification, and Verification depends on Messaging. Neither
Verification nor Messaging depends on any domain.

---

## 8. Proposed architecture [REC]

```
 Web controllers (Users::*, Profile::*, Admin::RegistrationRequests)      API (api/v1/auth/*, api/v1/registration_requests)
                 │                                                               │
                 ▼                                                               ▼
   OA workflow services — decide eligibility, own state transitions, write audit
     OrganizationAccess::Identity::{ActivationFlow, PasswordRecovery, ContactVerification,
                                    ContactChange, RegistrationSubmission, RegistrationReview}
                 │ issue(purpose:, destination:, subject_ref:)  /  verify(challenge_id:, code:) → VerificationProof
                 ▼
   Verification (Infrastructure)
     Verification::Policy (per purpose: ttl, length, attempts, resends, cooldown, channels)
     Verification::Issuer / Verifier / Consumer / Throttle / CodeDigest
                 │ enqueue DeliverChallengeJob(challenge_id)    ← the code is generated and digested inside the job
                 ▼
   Messaging (Infrastructure)
     Messaging::Registry → Adapters::{Sms::<Provider>, WhatsApp::<Provider>, Email::ActionMailer, Fake, Log}
     Messaging::DeliveryRecord, DeliveryStatusWebhooks (later)
```

**Key mechanics**

- **The code never leaves the job.** Solid Queue stores job arguments in plain text, so the job receives only `challenge_id`.
  It generates the code (`SecureRandom.random_number(10**n)`, zero-padded), stores `HMAC-SHA256(otp_key, public_id ‖ code)`,
  and hands the text to the adapter. A **resend generates a new code** and replaces the digest, so the old code dies.
- **Proof object.** `verify` returns an in-memory `VerificationProof(purpose, destination_digest, subject_ref, challenge_id)`
  and marks the challenge `verified`. The workflow must **consume** it inside its own transaction (`consume!(proof, purpose:)`
  with a row lock), so one verification authorizes exactly one action.
- **Grants for multi-step flows** (activation, password reset): after `verify`, the workflow issues a short-lived, single-use
  grant (§9) instead of keeping the challenge open.
- **Purpose isolation.** A challenge verified for `contact_verification` can never be consumed by `password_recovery`. The
  purpose is checked at consume time and is part of the HMAC input.
- **Session binding (web).** The challenge `public_id` is kept in the encrypted Rails session, not in a URL. API clients
  receive an opaque `challenge_token`.

---

## 9. Proposed database design [REC — no migration written]

| Table | Owner | Key columns | Integrity |
|---|---|---|---|
| `verification_challenges` | Infrastructure | `public_id` (uuid), `purpose`, `channel`, `destination_digest` (HMAC of the normalized destination), `destination_ciphertext` (AR encryption; needed by the job; wiped at a terminal state [DECISION] retention), `destination_hint` (masked), `subject_type/subject_id` (nullable, opaque), `business_id` (nullable), `code_digest`, `code_issued_at`, `expires_at`, `attempts_count`, `sends_count`, `last_sent_at`, `status` (`pending/verified/consumed/expired/locked/cancelled/superseded`), `verified_at`, `consumed_at`, `requester_ip_digest`, `decoy` (bool, enumeration parity, never sent) | Partial unique index: one `pending` challenge per `(purpose, destination_digest)`; a new issue supersedes the old one. Attempt increment uses an atomic `UPDATE … WHERE status='pending' AND attempts_count < max RETURNING`. Rows are never deleted inside the retention window. |
| `verification_deliveries` | Infrastructure | `challenge_id`, `channel`, `provider`, `provider_message_id`, `status` (`queued/sent/delivered/failed/undeliverable`), `error_code`, `attempt_number`, timestamps | One row per attempt, append-only in effect. Never contains the code or the plain destination. |
| `users` columns: `phone_number_verified_at`, `email_verified_at` | OA (stewardship §3.2) | timestamps | **Invariant:** any change to the identifier clears its `*_verified_at`. Enforced in `Accounts.stage` and backed by a model guard. |
| `pending_contact_changes` | OA | `user_id`, `business_id`, `kind`, `new_value_ciphertext`, `new_value_digest`, `challenge_id`, `expires_at`, `status`, `initiated_by_id` | One open change per user per kind. Global uniqueness of the new value is re-checked at swap time. |
| `registration_requests` + `registration_request_events` | OA | `business_id`, `status` (`pending_review/changes_requested/approved/rejected/withdrawn/expired`), names, `phone_number`/`email` (normalized) + digests, `verified_channel`, `contact_verified_at`, `challenge_id`, `submitted_ip_digest`, `reviewed_by_id`, `reviewed_at`, `user_id` (after approval); events: `actor_id` **nullable** (anonymous submitter), `action`, `note`, `metadata` | Partial unique index: one open request per `(business_id, phone digest)` and per `(business_id, email digest)`, plus an advisory lock at approval as in `DuplicateGuard`. Events are append-only (triggers like the durable-audit tables are optional). |
| `business_registration_links` *(if OTP-D3 = link/code)* | OA | `business_id`, `token_digest`, `active`, `created_by_id`, `expires_at`, `revoked_at`, `branch_id` (optional) | Rotatable and revocable; only the digest is stored. |
| Password-reset / activation grant | OA | **No table:** `User.generates_token_for(:password_reset, expires_in: 10.minutes) { [encrypted_password.last(10), last_verified_challenge_id] }`. It is single-use because the password change invalidates it. Alternative: Devise `recoverable` columns, which already exist (`reset_password_token` digest, unique index), with `reset_password_within` shortened. | Choosing between them is an implementation detail; both reuse existing parts. |

All new tables are classified in `docs/architecture/tenant-ownership.yml`: challenges/deliveries `direct_nullable` (reason:
pre-identification requests have no business), the others `direct`.

---

## 10. Proposed service contracts [REC]

```ruby
# Infrastructure — no domain knowledge
Verification.issue(purpose:, channel:, destination:, subject: nil, business_id: nil, request_ip:, decoy: false)
  # => Result(ok:, record: ChallengeHandle(public_id, channel, destination_hint, resend_available_at, expires_at), error:)
  # errors: :channel_unavailable, :throttled (with retry_after), :invalid_destination
Verification.resend(public_id:, channel: nil, request_ip:)   # channel switch allowed if the policy permits (§16 OTP-D8)
Verification.verify(public_id:, code:, purpose:)             # => Result(record: VerificationProof) | :invalid_code / :expired / :locked
Verification.consume!(proof, purpose:)                       # inside the caller's transaction; raises if consumed or wrong purpose
Verification::Policy.for(purpose)                            # ttl, length, max_attempts, max_sends, cooldowns, allowed channels

# Messaging — no OTP knowledge
Messaging.deliver(channel:, destination:, template:, locale:, variables:, idempotency_key:)
  # => DeliveryResult(status:, provider:, provider_message_id:, error_code:, retryable:)

# OA workflows — own eligibility, transitions and audit; return the standard Result struct
OrganizationAccess::Identity::PasswordRecovery.start(identifier:, channel:, request_ip:)  # always ok (enumeration-safe)
OrganizationAccess::Identity::PasswordRecovery.verify(challenge_id:, code:)               # => grant token
OrganizationAccess::Identity::PasswordRecovery.complete(grant:, password:, password_confirmation:, request_ip:)
OrganizationAccess::Identity::ActivationFlow.start / .verify / .complete                   # replaces the phone-only claim
OrganizationAccess::Identity::ContactVerification.start(actor:, kind:) / .confirm(actor:, challenge_id:, code:)
OrganizationAccess::Identity::ContactChange.start(actor:, user_id:, kind:, new_value:) / .confirm(...)
OrganizationAccess::Identity::RegistrationSubmission.start(link_token:, ...) / .confirm(...)
OrganizationAccess::Identity::RegistrationReview.approve / reject / request_changes(request_id:, actor:, note:)
```

The services accept IDs for the aggregate they mutate (CLAUDE.md rule), load it scoped to `actor.business_id` (or to the link's
business), and audit inside the transaction.

---

## 11. Provider integration architecture [REC]

- **Adapter interface (one per channel):** `#deliver(destination:, body: | template:, locale:, idempotency_key:) →
  DeliveryResult`. Adapters are the **only** files that may name a provider. A boundary spec enforces this.
- **Adapters for v1:** `Fake` (tests, records in memory), `Log` (dev, prints a masked destination plus the code **only in
  development**), `Email::ActionMailer` (real; needs an SMTP or API provider configured, [DECISION] OTP-D11). The real SMS and
  WhatsApp adapters are chosen later. No gem is needed (`Net::HTTP`).
- **Configuration:** `config/messaging.yml` maps each environment and channel to an adapter, its enabled flag, sender ID or
  template name, and its country allow-list. Secrets live in `Rails.application.credentials.messaging.<channel>.<provider>`,
  never in ENV defaults or the database.
- **WhatsApp specifics:** Meta requires a pre-approved **authentication template** per language (en/ar). Its free-form text
  differs from SMS, so templates are keyed per channel.
- **Background processing:** a dedicated `otp` queue with its own worker thread, so OTPs never wait behind payroll or import
  jobs. `DeliverChallengeJob` is idempotent (`challenge_id` + `sends_count` as the idempotency key) and **retries only inside
  the challenge lifetime** (for example 3 tries at 0 s, 10 s and 30 s). A transient failure retries; a permanent one (invalid
  number) marks the challenge undeliverable and the UI suggests another channel.
- **Failover:** optional, a per-channel secondary provider tried on a retryable failure. Off in v1.
- **Delivery status:** recorded synchronously from the provider response. Provider webhooks (delivered or failed) come in a
  later phase with signature verification and their own rate limit.
- **Cost and abuse guard:** a per-channel daily send budget acts as a circuit breaker. Above the threshold, the channel
  disables itself and alerts.
- **Observability:** delivery counts and failure rates per provider. Logs never include the code or the full destination.

---

## 12. Proposed API design [REC]

All endpoints use the standard envelope (`standard_api_contract!`), are unauthenticated unless marked, are rate-limited, and
return enumeration-safe answers.

| Method & path | Body | Response |
|---|---|---|
| `POST /api/v1/auth/password_recovery` | `{ identifier, channel }` | `202 { challenge_token, destination_hint?, resend_available_at, expires_at }`, always the same shape |
| `POST /api/v1/auth/password_recovery/verify` | `{ challenge_token, code }` | `200 { reset_token, expires_at }` or `422 invalid_code` (generic) |
| `POST /api/v1/auth/password_recovery/complete` | `{ reset_token, password, password_confirmation }` | `200`; no automatic login ([DECISION] OTP-D9) |
| `POST /api/v1/auth/activation` · `/verify` · `/complete` | same shape | same |
| `POST /api/v1/auth/challenges/resend` | `{ challenge_token, channel? }` | `202` or `429 { retry_after }` |
| `POST /api/v1/registration_requests` · `/verify` | `{ link_token, first_name, last_name, phone?/email?, channel }` | `202` generic |
| `POST /api/v1/me/contact_verifications` *(auth)* | `{ kind }` | `202` |
| `POST /api/v1/me/contact_verifications/confirm` *(auth)* | `{ challenge_token, code }` | `200` |
| `POST /api/v1/me/contact_changes` · `/confirm` *(auth)* | `{ kind, new_value, current_password }` | `202` / `200` |

Web equivalents: `Users::PasswordRecoveriesController`, `Users::ActivationsController` (eventually replacing
`Users::RegistrationsController#create`), `Users::RegistrationRequestsController`, `Profile::ContactsController`,
`Admin::RegistrationRequestsController`. Existing `/api/v1/auth/login` and its payload stay **unchanged**, and `openapi.yaml`
plus its drift spec are updated.

---

## 13. Security and threat analysis

| Threat | Control [REC] |
|---|---|
| Brute-forcing the code | 6 digits; **5 attempts per challenge in total, never reset by a resend**; then `locked`. Per-destination daily cap (e.g. 10 challenges per day) bounds the odds at about 5×10⁻⁶ per challenge and about 5×10⁻⁵ per day. |
| Database leak exposes live codes | Keyed HMAC (key from `secret_key_base` via `key_generator`, purpose `otp`), so a leaked row cannot be brute-forced offline without the key. Codes are never stored in plain text and never put in job arguments or logs. Constant-time comparison. |
| Replay | Single use: `verified` then `consumed` under a row lock. Grants are single-use and bound to the password hash. |
| Concurrent verification | Atomic attempt update (`UPDATE … RETURNING`) plus `with_lock` at consume time. A two-connection concurrency spec follows the precedent in `registration_service_concurrency_spec.rb`. |
| Cross-purpose use | The purpose is checked at consume time and is part of the HMAC input. |
| Account enumeration | Recovery and activation answer identically. A **decoy challenge** (never sent) makes the next screen identical. Delivery is asynchronous, so response time does not depend on the account. Channels offered depend only on the identifier type. Registration always says "submitted". |
| SMS pumping / toll fraud | Country allow-list per channel, per-IP and per-destination limits, a global daily budget breaker, and optionally a CAPTCHA after N requests per IP ([DECISION] OTP-D10). |
| Message flooding a victim | Resend cooldown 60 s → 120 s → 300 s (escalating). At most 3 resends. Per-destination hourly and daily caps. |
| SIM swap / number recycling | Recovery by phone is inherently weaker. Mitigations: tell the other verified contact when the password changes, and audit it. A phone recycled from an inactive employee is the admin's to clear. |
| Admin typo puts someone else's number on an account | Activation by OTP would let the number's real owner activate the account. Mitigation: the admin sees "activated via +20••••1234 at …" in the audit trail. This is a residual risk to accept ([DECISION]). |
| Grant theft | 10-minute TTL, kept in the session (web) or returned only in the body (API), never in a URL. Bound to user and password fingerprint. |
| Session after a reset | Devise salt ends every cookie session. Future API tokens are revoked by fingerprint plus `ApiTokens::Revoker` (PR #223 §8). Lock the salt behaviour with a spec. |
| Deactivated or pending accounts | Deactivated: no OTP for any purpose, with the same generic answer. Pending (no password): recovery behaves as activation ([DECISION] OTP-D6). |
| Provider credential leak | Credentials only in encrypted credentials, adapters log no secrets, filtered parameters, webhook signature verification. |
| Logging leakage | `filter_parameters += [:code, :otp, :challenge_token, :reset_token]`. A spec asserts that no code appears in logs or job arguments. |
| Web login brute force (adjacent) | Add a `rate_limit` to `Users::SessionsController` (OA-S9). Not part of OTP, but recovery flows add new entry points next to it. |

**Evaluation of the proposed defaults** (stored as `Verification::Policy` per purpose, not hard-coded):

| Setting | Proposed | Assessment |
|---|---|---|
| Length | 6 | Keep. |
| Expiry | 5 min | Keep for SMS and WhatsApp. **Email 10 min** (delivery latency). |
| Resend cooldown | 60 s | Keep as the first step, escalating after that. |
| Max attempts | 5 | Keep, **per challenge across resends**. |
| Max resends | 3 | Keep, plus per-destination daily caps (missing from the proposal). |
| Added | — | Grant TTL 10 min; per-IP limits; per-destination 5/hour, 10/day; country allow-list; daily budget breaker. |

---

## 14. Business isolation considerations

- **The business comes from data, never from a request parameter.** Recovery and activation resolve the user (D-1 global
  identifiers → at most one account), so the business is `user.business`. Registration resolves the business from a **link
  token** (digest lookup), never from a raw `business_id`.
- **Knowing a business identifier must not let anyone join.** Registration only creates a `pending_review` request. Approval
  needs a business permission checked through `ApplicationPolicy` (`filter_by_branch_scope` if the requests are
  branch-scoped). The request is loaded with `RegistrationRequest.where(business_id: actor.business_id).find(id)`.
- **D-1 consequence (important):** phone and email are globally unique, so **a person already registered in business A cannot
  self-register in business B with the same phone or email**, and an approval would fail. Telling the applicant reveals the
  identifier exists (the F2 signal). → [DECISION] OTP-D7.
- **Challenges** carry a nullable `business_id` for reporting. They are never queried across businesses by any business
  user. The admin-facing delivery dashboard (later) is scoped to the business.
- **Provider configuration is platform-wide**, not per business, in v1 ([DECISION] if businesses ever bring their own sender
  IDs).
- **Platform Admin separation:** no shared challenges, no shared tables with `platform_*`. Only the stateless `Messaging`
  adapters may be reused later.

---

## 15. Backward-compatibility risks

| Risk | Impact | Mitigation |
|---|---|---|
| Replacing the phone-only claim at `POST /users` with OTP activation | Pending employees used to activating by number alone need a code. If SMS is not live, **nobody can activate**. | Keep the old path behind a flag until a real SMS or WhatsApp adapter is live; cut over per [DECISION] OTP-D1. Update `registrations_spec.rb` and the service specs deliberately. |
| Existing contacts are unverified | Strict recovery eligibility locks everyone out. | OTP-D2 options (grandfathering or "eligible-unverified"). |
| National-format phones (`01…`, `05…`) | SMS adapters need E.164. | A normalization service plus a business default country ([DECISION] OTP-D13). No rewrite of stored data in v1; derive E.164 at send time. |
| Contact changes now need verification | The admin employee form and the self-profile currently save the phone or email directly. | Phase it: first clear `*_verified_at` on change (non-breaking), then require verification for self-service changes (breaking, gated). Admin edits keep working and leave the contact unverified. |
| `users` gains columns | Schema-dump order drift (known), factories. | Additive, nullable columns; one migration file per PR; **not run without approval**. |
| API contract | Mobile clients. | Only additive endpoints; `auth/login` payload unchanged; drift spec. |
| Solid Queue single pool | OTPs delayed behind long jobs. | An `otp` queue in `queue.yml` needs a supervisor restart (an operational step). |
| Devise `recoverable` / `registerable` routes | BUG-051 was fixed by narrowing routes. | Keep `skip: [:passwords]` and add custom controllers. Do not turn Devise password routes back on. |
| Email channel | No SMTP in production. | Email stays disabled until a provider is configured. |
| Rate limits are off in tests (null store) | Specs could miss throttle bugs. | Use `memory_store` in the throttle specs, as the existing `registration_rate_limiting_spec.rb` does. |

---

## 16. Open product decisions, contradictions and risks

**Contradictions found**

1. **Recovery step 3 ("select an available delivery channel") conflicts with enumeration prevention.** Showing the channels an
   *account* has reveals that the account exists and what contacts it holds. **[REC]** Offer channels by *identifier type*
   only (phone → SMS or WhatsApp; email → email), and send to the identifier the user typed.
2. **"Activation invitation" conflicts with the 2026-11-15 decision** that removed invitation links. **[REC]** The invite is a
   plain message with a link to the activation page, with no token. The OTP is the proof, so invitations need no expiry.
3. **"A contact must not become verified merely because it was entered" vs "user selects an available channel"**, given that
   no contact is verified today (see OTP-D2).
4. **Project memory** says no OTP or extra verification is to be added to registration without a new owner decision. This
   project is that decision, but it needs to be stated explicitly (OTP-D1).

**Decisions that need Ahmed's approval**

| # | Decision | Options | Recommendation |
|---|---|---|---|
| OTP-D1 | Replace the phone-only account claim (accepted risk, 2026-11-15) with OTP activation? Cutover timing? | a) replace once SMS/WhatsApp is live, b) run both, c) keep phone-only | **a**, behind a flag |
| OTP-D2 | Recovery eligibility for existing, never-verified contacts | a) only verified, b) grandfather existing contacts as `legacy_unverified`, eligible for recovery, c) eligible if the account has signed in at least once | **c** for phone + email, with verification encouraged after login |
| OTP-D3 | How a self-registrant identifies the business | a) rotatable per-business join link/QR, b) short business code, c) invitation only, d) business search (rejected: enumeration) | **a** (optionally per branch) |
| OTP-D4 | Who approves registration requests; reuse the `EmployeeDataRequest` review? | a) new permission `review_registration_requests`, b) reuse `review/approve_employee_requests` and route approved registrations into the onboarding queue | **b**: one onboarding queue, existing permissions |
| OTP-D5 | Send an activation invite automatically when an admin creates an account? | auto / admin button / none | Admin button ("Send activation invite") |
| OTP-D6 | A forgot-password request for a pending (passwordless) account | treat as activation / silent no-op | Treat as activation |
| OTP-D7 | Self-registration with a phone or email already used in another business (D-1) | a) generic "submitted"; the reviewer sees "cannot approve: identifier unavailable", b) refuse at submission | **a**; it fits the Q-F2 option B audit |
| OTP-D8 | Switching channel after a delivery failure: same challenge or new? Does it count as a resend? | — | Same challenge, new code, counts as a resend; only channels valid for the identifier type |
| OTP-D9 | Sign the user in automatically after reset or activation? | yes / no | Activation: yes (current behaviour); reset: **no** |
| OTP-D10 | CAPTCHA / bot protection on public OTP endpoints | none / after N per IP | After N per IP (a third-party service, so it needs its own decision) |
| OTP-D11 | Providers: SMS, WhatsApp (Meta Cloud API or a BSP), email (SMTP or API) | — | Pick per target country (EG/SA). The adapters make this reversible. |
| OTP-D12 | Contact change: require the current password? Tell the old contact? Admin-initiated changes: verify the new contact or leave it unverified? | — | Password: yes; notify: yes; admin changes are saved unverified |
| OTP-D13 | Default country for national-format numbers | per-business setting / derived from currency / global | A per-business `phone_country` setting (needs a migration) |
| OTP-D14 | Rejected registration: can the person reapply? Cooldown? Do requests expire? | — | Reapply allowed after 7 days; unreviewed requests expire after 30 days |
| OTP-D15 | Retention of challenges, deliveries and IP digests | — | 12 months, then purge (consistent with token design T-6) |
| OTP-D16 | What happens to open challenges and grants when an account is deactivated or a contact changes | — | Invalidate immediately (status `cancelled`) |
| OTP-D17 | Confirm the final policy defaults (§13 table) | — | As in §13 |

**Already approved (from your brief or earlier decisions):** SMS, email and WhatsApp channels; phone **or** email required;
password-only login (*superseded for API sign-in only: email codes 2026-12-19, phone codes 2026-12-21 — see the "Superseded in part"
note in the scope summary; HTML sign-in stays password-only*), no mandatory 2FA; separate Platform Admin identity (D-2, TOTP); one business per account with globally
unique identifiers (D-1); admin approval required for self-registration.

**Inferred from existing behaviour:** generic failure messages everywhere; the user is the actor in their own registration
audit; deactivation blocks everything; a password change ends cookie sessions; services follow the
`Result`/ID-loading/`log_audit!` pattern.

---

## 17. Recommended implementation phases

| Phase | Content | Migration? | Behaviour change? |
|---|---|---|---|
| **0** | ADR `docs/adr_otp_verification.md` recording the decisions above; threat model; register OA-S9 linkage | No | No |
| **1** | `Messaging` infrastructure: adapter interface, registry, Fake/Log/ActionMailer adapters, `otp` queue config, boundary spec | No (config only) | No |
| **2** | `Verification` engine: challenges + deliveries tables, policy, HMAC digest, throttles, job, sweeper, concurrency specs | **Yes** | No (no consumer yet) |
| **3** | Contact verification state: `*_verified_at`, cleared on change in `Accounts.stage`; Profile "Verify" UI; admin badge | **Yes** | Small (badges) |
| **4** | Password recovery (web + API), grant, audit, session handling; web login rate limit (OA-S9) | No | **Yes, new capability** |
| **5** | OTP activation replacing the phone-only claim (flagged), activation invite button | No | **Yes** (OTP-D1) |
| **6** | Self-registration: links, `registration_requests`, review queue, approval → pending account → Phase 5 activation | **Yes** | **Yes, new capability** |
| **7** | Verified contact change (self-service), old-contact notice | **Yes** | **Yes** |
| **8** | Production SMS and WhatsApp adapters, delivery webhooks, budget breaker alerts, delivery dashboard | Maybe | Ops |

Phases 1–3 carry no user-facing risk. Phase 4 delivers the main value. A real SMS or WhatsApp adapter (part of Phase 8) must be
live **before** the Phase 5 cutover.

## 18. Suggested PR structure

One PR per phase, two where noted, with migration files committed but **not run** until approved, as the repo's rules require:
PR-0 ADR (docs) · PR-1 Messaging · PR-2a Verification schema · PR-2b engine services and specs · PR-3 contact verification ·
PR-4a recovery web · PR-4b recovery API + OpenAPI · PR-4c web login throttle · PR-5 activation · PR-6a registration schema and
links · PR-6b submission · PR-6c review · PR-7 contact change · PR-8 provider adapters (one per provider). Each PR updates the
dependency gate mapping and the tenant registry where needed, and adds en + ar keys.

## 19. Testing and acceptance criteria

- **Engine:** codes are uniformly random and zero-padded; the digest never equals the code; expiry; attempt lock at exactly
  the max; no reset on resend; cooldown and escalation; one pending challenge per purpose and destination; supersede; purpose
  mismatch is refused; consume is single-use; **two-connection concurrent verify** consumes exactly once.
- **Enumeration parity (request specs):** existing, unknown, inactive and pending identifiers return the same status, body
  shape and headers, for both recovery and activation. Registration with a duplicate contact gives the same answer.
- **Security:** no code in logs, job arguments or response bodies (`spec/requests/security/otp_*`); filtered parameters; a
  reset ends other sessions (salt) and the grant cannot be reused; a deactivated user gets nothing; cross-business: a reviewer
  in business A cannot see or approve business B's requests; a registration link from business A cannot create a request in
  business B.
- **Architecture:** `Verification`/`Messaging` reference no domain constants; only adapter files name providers; OA workflows
  call the engine only through its public API; tenant-ownership registry entries.
- **Throttles:** `memory_store`-backed specs for per-IP and per-destination limits.
- **Compatibility:** `auth/login` characterization unchanged; existing registration specs updated deliberately under OTP-D1;
  `openapi.yaml` drift spec; i18n parity spec (en/ar).
- **Acceptance (product):** a phone-only, an email-only and a dual-contact user can each recover a password through every
  channel valid for their contact; a new employee can register through a business link, be approved, activate and sign in; an
  unapproved registrant can never sign in; a contact shows as verified only after an OTP.

---

## Closing summary

**1. What I understood.** You want a reusable proof-of-contact capability, not a password-reset feature. Four workflows
consume it now (activation, self-registration with mandatory approval, forgot password, contact verification and change)
and step-up comes later. It must be provider-independent across SMS, email and WhatsApp, password login stays as it is, and
Platform Admin identity stays separate.

**2. What exists in the codebase.**
- Devise password login, with a rate limit on the API side only.
- The so-called registration is a **phone-only claim of admin-created passwordless accounts** (an accepted risk, with a
  comment marking where OTP should go).
- No self-service password reset (admin reset only) and no contact-verification state.
- **No SMS, WhatsApp, outbound HTTP or working email at all.**
- D-1 global identifiers, so a contact maps to at most one account.
- `audit_logs` cannot record anonymous events.
- Phones are not stored in E.164.
- Platform Admin is design-only (TOTP, no OTP).
- Patterns worth reusing: `OrganizationAccess::Accounts`, the `RegistrationService` design, `EmployeeDataRequest` review and
  `DuplicateGuard`, `rate_limit`, Solid Queue, and the password fingerprint in token design PR #223.

**3. Recommended architecture.**
- Two Infrastructure components: a `Verification` engine (purpose-scoped challenges, keyed-HMAC codes generated inside the
  delivery job, atomic attempts, single-use proofs) and a `Messaging` layer (per-channel adapters; ActionMailer for email).
- Organization & Access workflow services own eligibility, state changes and audit.
- Short-lived grants for password reset and activation.
- Self-registration goes through business join links into the existing onboarding review. Approval creates a pending account
  that finishes through OTP activation.

**4. Decisions for Ahmed.** OTP-D1 to OTP-D17 in §16. The most urgent:
- **D1**: retire the phone-only claim.
- **D2**: whether existing unverified contacts can be used for recovery.
- **D3**: how a self-registrant identifies the business.
- **D4**: the approval permission and queue.
- **D7**: the D-1 duplicate-identifier case.
- **D11**: the providers.
- **D13**: the default phone country.
- Also resolve the channel-selection versus enumeration contradiction (§16 item 1).

**5. Implementation sequence.** ADR → Messaging → Verification engine → contact verification state → password recovery (with
the web login throttle) → OTP activation cutover (after a real SMS or WhatsApp adapter is live) → self-registration → verified
contact change → production providers and webhooks.

**Stopping here: waiting for review and approval.**
