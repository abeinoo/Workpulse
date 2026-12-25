# OTP Verification Architecture

**Status:** Approved design (OTP-D1…D17, TQ-1…TQ-12, Q-F2: owner, 2026-12-10). Implementation in progress; see §19.
**ADR:** `docs/adr_otp_verification.md`. **Decision register:** `docs/architecture/otp_decision_register.md`.
**History:** Phase 1 discovery `docs/architecture/otp_phase1_discovery_report.md`; Phase 2 validation (2026-12-10).
**Related:** `module-boundaries.md`, `tenant-ownership.yml`, `docs/api/authentication.md`,
`docs/api/token-authentication-design.md` (PR #223, T-1…T-7), `docs/adr_platform_admin_identity.md`,
`docs/security/identity_account_review_2026-12-08.md`.

## 1. Purpose and scope

A central capability that **proves possession of a phone number or an email address**. Organization & Access uses it
for:

- first-time account activation;
- password recovery;
- contact verification;
- contact change;
- self-registration with administrator approval;
- passwordless sign-in for API clients, purpose `sign_in`: by email (`authentication_modernization.md` §4, built) and
  by phone (`phone_otp_sign_in.md`, approved 2026-12-21, **not implemented**).

Out of scope:

- ~~**Login stays password-only.**~~ **Superseded for API sign-in only.** Email codes (owner, 2026-12-19,
  `authentication_modernization.md`) and phone codes (owner, 2026-12-21, CG-011-D1…D5, `phone_otp_sign_in.md`) sign an
  API client in without a password. The WorkPulse **HTML** sign-in stays password-based and unchanged, and a phone
  sign-in **never authenticates HTML views** (owner, Phase A review Q5; `phone_otp_sign_in.md` §8), as do
  `/api/v1/auth/login`, `/api/v1/auth/tokens` and password confirmation of sensitive actions. There is still no OTP on
  every login and no mandatory 2FA.
- **Platform administrators** use TOTP on a separate identity (ADR D-2) and never use this engine.

## 2. Principles

1. The engine proves possession only. It never decides account status, membership, permissions or approval.
2. One verification authorizes exactly one action, for exactly one purpose.
3. A plaintext code is never persisted, enqueued, logged, traced, reported or returned. It exists only in the memory of
   the delivery job and inside the provider request.
4. Public responses never reveal whether an account exists. Limits that depend on the account are silent.
5. At consume time, every guarantee is checked again against current data. Stale state never grants anything.
6. Providers can be replaced without touching business logic.
7. Every user-facing flow is **off** until a live delivery channel exists **and** the flow is enabled for that
   business.

## 3. Domain placement and dependency rules

| Component | Domain | Paths | May use | Must not use |
|---|---|---|---|---|
| `Verification` | Infrastructure | `app/services/verification.rb`, `app/services/verification/`, `app/models/verification/`, `app/jobs/verification/` | `Messaging`, `ApplicationRecord`, `ApplicationJob` | `User`, `Business`, `PhoneNumber`, any domain service or constant |
| `Messaging` | Infrastructure | `app/services/messaging.rb`, `app/services/messaging/`, `app/models/messaging/`, `app/mailers/messaging/` | ActionMailer, Net::HTTP (later) | `Verification`, any domain constant, OTP vocabulary (`otp`, `verification`, `challenge`) |
| Identity workflows | Organization & Access | `app/services/organization_access/identity/`, `app/controllers/users/*`, `app/controllers/profile/contacts_controller.rb`, `app/controllers/admin/registration_*`, `app/controllers/api/v1/auth/*`, `app/controllers/api/v1/me/*`, `app/controllers/api/v1/registration_*` | `Verification`, `Messaging`, OA models, `PhoneNumber`, OA contracts | Workforce, except through the contract below |
| `RegistrationProfile` contract | Defined by OA, implemented by Workforce | `app/services/organization_access/registration_profile.rb`; implementation in `app/services/workforce/registration_profile_writer.rb`; wired in `config/initializers/organization_access_registration_profile.rb` | — | — |

The `Verification` and `Messaging` namespaces follow the existing `Audit::` precedent for Infrastructure (no
`Infrastructure::` prefix). The dependency gate (`script/architecture/dependency_inventory.rb`) maps both to INFRA.
Boundary specs:

- `spec/architecture/verification_boundary_spec.rb`
- `spec/architecture/messaging_boundary_spec.rb`
- `spec/architecture/otp_identity_boundary_spec.rb`

Together they enforce the table above.

**Platform separation.** The future `platform` domain must not reference `Verification`. Challenges and grants are
never shared with platform identities.

## 4. Components

### 4.1 Verification (Infrastructure)

The public API, which is the only set of entry points:

```ruby
Verification.issue(purpose:, channel:, destination:, locale:, subject: nil, business_id: nil, decoy: false)
  # → Result(record: Handle) | error :channel_unavailable, :invalid_destination
Verification.resend(public_id:, purpose:, channel: nil)
  # → Result(Handle) | error :cooldown (retry_after), :resend_limit, :channel_unavailable, :not_found
Verification.verify(public_id:, purpose:, otp_code:)
  # → Result(record: Proof) | error :invalid, :expired, :locked, :not_found
Verification.consume!(proof, purpose:)              # inside the caller's transaction; raises NotConsumable
Verification.cancel_for_subject!(subject, reason:)  # pending / verified challenges of a subject → cancelled
Verification.handle(public_id:, purpose:)           # current Handle, for page reloads
Verification.digest_destination(canonical)          # HMAC digest, for callers comparing destinations
Verification::Policy.for(purpose:, channel:)        # the D17 values
```

The arguments:

- **`destination`** is already canonical: E.164 for a phone, lower-case for an email. Organization & Access
  canonicalizes it because `PhoneNumber` belongs to OA.
- **`subject`** is any persisted record, stored as `subject_type` / `subject_id`. A decoy has no subject.
- **`Proof`** is an in-memory value: challenge id, public id, purpose, subject, destination digest and channel. It is
  never serialized.
- **`decoy: true`** creates a challenge that behaves exactly like a real one but is never delivered and can never be
  verified. It is used for unknown, ineligible or ambiguous identifiers.

### 4.2 Messaging (Infrastructure)

```ruby
Messaging.deliver(channel:, destination:, template:, variables:, locale:, category:, business_id: nil)
  # → Messaging::DeliveryResult(status: :sent | :failed | :skipped, retryable:, error_code:)
Messaging.available?(channel)        # enabled, not tripped
Messaging.live?(channel)             # enabled with an adapter able to reach a real person
Messaging.destination_digest(value)  # the one destination HMAC (used by Verification's caps)
Messaging::CircuitBreaker.status(channel) / .reset!(channel, reason:)
```

- **Adapters:**
  - `Messaging::Adapters::Fake` is used in development and test. It keeps rendered messages in a bounded, process-local,
    in-memory inbox. Nothing is printed, logged or persisted, and it is never "live" outside the test environment.
  - `Messaging::Adapters::Email` uses ActionMailer `deliver_now` with logging silenced.
  - Provider adapters are added in P8.
  - **There is no Log adapter** (removed by owner decision). Developers can't receive codes locally, so manual end-to-end
    testing needs a real channel in staging.
- **Templates:** callers name a template key. Messaging renders `messaging.templates.<key>.<channel>` from the locale
  files (en/ar). For WhatsApp the provider template id comes from configuration.
- **Configuration:** `config/messaging.yml` sets, per environment and channel:
  - `adapter`, `enabled`
  - `daily_budget`
  - `failure_threshold`, `failure_cooldown_seconds`
  - `allowed_countries`

  Provider secrets go in `Rails.application.credentials.messaging.<provider>.*` and are never stored in the repository.
- **Errors:** adapters return sanitized error codes (`timeout`, `rejected`, `unreachable`, `provider_error`). They never
  raise with the message body or the full destination. Messaging rescues every adapter exception and records only its
  class name.
- **Delivery log:** `messaging_deliveries` is append-only. It holds no message body and no plain destination.

### 4.3 Organization & Access identity workflows

`app/services/organization_access/identity/`:

- `ActivationFlow`
- `PasswordRecovery`
- `ContactVerification`
- `ContactChange`
- `RegistrationSubmission`
- `RegistrationReview`
- `ActivationInvite`
- `RegistrationLinks`

Each one:

1. resolves and loads data scoped to the business;
2. decides eligibility (or creates a decoy);
3. canonicalizes the destination;
4. calls Verification;
5. consumes the proof once, inside the transaction that changes state;
6. writes `log_audit!`;
7. returns the standard `Result`.

Shared helpers:

- `Identity::Destination`: phonelib plus `business.phone_country`.
- `Identity::Flags`: feature flags.
- `Identity::Grants`: `generates_token_for` purposes.
- `Identity::Captcha`: the per-IP threshold, failing closed.

## 5. Data model

Phase 2 proposed `verification_deliveries`, `pending_contact_changes` and `registration_request_events`. The model below
replaces them (justification in §18). Every table is in `docs/architecture/tenant-ownership.yml`.

### 5.1 `verification_challenges` (INFRA; tenant `direct_nullable`)

| Column | Notes |
|---|---|
| `public_id` uuid NOT NULL, unique | The only identifier given to clients (inside the encrypted session on the web, or a signed `challenge_token` in the API) |
| `purpose` NOT NULL | `account_activation`, `password_recovery`, `contact_verification`, `contact_change`, `registration` (CHECK) |
| `channel` NOT NULL | `sms`, `whatsapp`, `email` (CHECK). A channel switch updates it (D8) |
| `destination_digest` NOT NULL | `Messaging.destination_digest(canonical)` |
| `destination` text, NULL | **Active Record encrypted** (non-deterministic) canonical destination. Cleared at every terminal state. NULL for decoys |
| `destination_hint` NOT NULL | Masked, e.g. `+20•••••34`, `a•••@example.com` |
| `subject_type`, `subject_id` | NULL for decoys and for registration before submission |
| `business_id` FK, NULL | NULL before the business is known |
| `locale` NOT NULL | Message language |
| `code_digest` NULL | `HMAC-SHA256(key("verification/code/v1"), public_id ‖ purpose ‖ code)`. NULL until generated, and reset on every resend (D8) |
| `code_issued_at`, `code_expires_at` | **Validity applies per code** (TQ-4) |
| `attempts_count` NOT NULL 0 | CHECK 0…5, counted across resends |
| (hard lifetime) | A challenge ends 30 minutes after creation (all cooldowns plus the longest validity fit inside); `Verification::ExpiryJob` expires it and clears the destination |
| `resends_count` NOT NULL 0 | CHECK 0…3, includes channel switches (D8) |
| `last_sent_at` NOT NULL | Base for the resend cooldown |
| `status` NOT NULL | `pending`, `verified`, `consumed`, `expired`, `locked`, `cancelled` (CHECK). A permanent delivery failure clears the code instead of ending the challenge, so the user can resend or switch channel |
| `cancel_reason` NULL | `deactivated`, `contact_changed`, `superseded`, `password_changed` |
| `decoy` NOT NULL false | |
| `verified_at`, `consumed_at`, timestamps | |

Indexes:

- unique `public_id`;
- partial unique `(purpose, destination_digest) WHERE status = 'pending' AND decoy = false` (a new issue supersedes the
  old challenge in the same transaction);
- `(subject_type, subject_id, status)`;
- `(status, code_expires_at)`;
- `(business_id)`;
- `(created_at)` for retention.

### 5.2 `messaging_deliveries` (INFRA; tenant `direct_nullable`)

`channel`, `category` (e.g. `verification`, `notice`), `template`, `destination_digest`, `provider`, `status`
(`sent`, `failed`, `skipped`), `error_code`, `business_id` NULL, `created_at`. It is append-only and holds no body and no
plain destination.

Indexes:

- `(destination_digest, category, created_at)` for the D17 destination caps;
- `(channel, created_at)` for the daily breaker;
- `(created_at)` for retention.

### 5.3 `messaging_channel_states` (INFRA; tenant `infrastructure`)

One row per channel: `channel` unique, `state` (`closed`, `open`), `opened_at`, `reopen_at`, `reason` (`daily_budget`,
`provider_failures`, `manual`), `consecutive_failures`, `updated_at`. This is the circuit breaker (TQ-9).

### 5.4 `users` additions (OA-stewarded; TQ-1)

`phone_number_status`, `email_status` (`legacy`, `unverified`, `verified`; CHECK), `phone_number_verified_at`,
`email_verified_at`.

- **Invariant** (`User` before-save): changing a contact sets its status to `unverified` (or NULL when the value is
  removed) and clears `*_verified_at`.
- `verified` is set only by the OA identity workflows (`OrganizationAccess::Identity::ContactTrust`).
- **Backfill** (same migration): every existing non-null contact becomes `legacy`.
- A contact with a value but a NULL status (written outside the model) is treated as `unverified`.

### 5.5 `businesses.phone_country` (OA; D13)

ISO 3166-1 alpha-2, nullable, validated with phonelib. There is no default. While it is NULL, national-format numbers
are undeliverable; `+`-prefixed numbers still work.

### 5.6 `registration_requests` (OA; `direct`; TQ-2)

| Column | Notes |
|---|---|
| `business_id` FK NOT NULL | Taken from the link, never from the request |
| `registration_link_id` FK NOT NULL | |
| `status` | `pending_review`, `approved`, `rejected`, `expired` (CHECK) |
| `first_name`, `last_name` | |
| `phone_number` / `email` | Canonical. CHECK: at least one present |
| `contact_digest` NOT NULL | Digest of the verified contact |
| `verified_channel`, `contact_verified_at` | |
| `submitted_ip_digest` | |
| `reviewed_by_id`, `reviewed_at`, `decision_note` | |
| `user_id` | Set after approval |
| `expires_at` NOT NULL | Submission + 30 days (D14) |
| `redacted_at` | Set when D15 retention redacts the row |
| timestamps | |

Indexes:

- partial unique `(business_id, contact_digest) WHERE status = 'pending_review'`;
- `(business_id, status, created_at)`;
- `(business_id, contact_digest, reviewed_at)` for the D14 seven-day reapply rule.

The request row is the record of the anonymous submission. Decisions are audited with `log_audit!` (actor = the
reviewer) and expiry is a status transition, so `registration_request_events` is not needed (§18).

### 5.7 `business_registration_links` (OA; `direct`; D3)

`business_id`, `token_digest` (unique, SHA-256 of a 32-byte random token, used for lookup), `token` (Active Record
encrypted, so the link and QR can be displayed again), `created_by_id`, `revoked_by_id`,
`revoked_at`, `branch_id` NULL (reserved; branch links are deferred), timestamps.

- Partial unique `(business_id) WHERE revoked_at IS NULL AND branch_id IS NULL`: one active link per business.
- Rotation revokes the old link and creates a new one in one transaction.
- The link page shows the URL and a QR code rendered server-side from it (`rqrcode`, TQ-7), visible only to the TQ-3
  audience. The token is a bearer capability that only allows *submitting a request for review*. Rotation or revocation
  invalidates it immediately.

### 5.8 Grants (no table)

`User.generates_token_for`:

- `:password_recovery, expires_in: 10.minutes` → `[encrypted_password, active, phone_number, email]`
- `:account_activation, expires_in: 10.minutes` → `[encrypted_password, active, phone_number, email]`

Separate purposes give purpose binding. The ten-minute life is D17. Single use follows because completing the grant
changes `encrypted_password` (bcrypt re-salts). A password change, deactivation or contact change invalidates every
outstanding grant immediately (D16).

### 5.9 Contact changes (no table)

A contact change is a `contact_change` challenge whose subject is the user and whose encrypted `destination` holds
the new value. The value is cleared at the terminal state. The kind follows from the channel (email → `email`, sms or
whatsapp → `phone_number`). The partial unique pending index plus `cancel_for_subject!` give one open change at a time.

## 6. Contact trust model (D2, D12, TQ-1)

| State | Set by | Activation | Recovery | Contact verification |
|---|---|---|---|---|
| `legacy` | Backfill at launch | ✓ | ✓ (D2) | ✓ → `verified` |
| `unverified` | Any change after launch: admin form, onboarding approval, profile edit before P7 | ✓ (pending accounts only) | ✗ (D2/D12) | ✓ → `verified` |
| `verified` | A successful OTP on that exact value | ✓ | ✓ | — |

A successful recovery or activation through a contact marks **that contact only** as `verified` (D2). A newly
submitted contact never proves ownership of an existing account. Lost-contact recovery stays the exceptional,
administrator-reviewed path: the audited admin password reset (`UserPolicy#reset_password?`) plus an admin contact edit,
which leaves the new contact `unverified` (D12).

## 7. Policy: approved values (D17)

| Setting | SMS | WhatsApp | Email |
|---|---|---|---|
| Code length | 6 digits | 6 | 6 |
| Validity, per code (TQ-4) | 5 min | 5 min | 10 min |
| Resend cooldowns | 60 s → 120 s → 300 s | same | same |
| Additional resends, including channel switch (D8) | 3 | 3 | 3 |
| Attempts per challenge, across resends | 5 | 5 | 5 |
| Sends per destination | 5 / hour, 10 / day | | |
| Grant life | 10 min | | |
| Digest | HMAC-SHA256, `ActiveSupport::SecurityUtils.secure_compare`, `SecureRandom.random_number` | | |

The values live in `Verification::Policy`. Changing any of them needs owner approval.

## 8. Throttling, CAPTCHA and circuit breaker

- **Visible limits**, which never depend on the account:
  - per-IP and per-IP + typed-identifier limits on each public endpoint (Rails `rate_limit`, `Api::RateLimitStore`);
  - the challenge resend cooldown;
  - attempts exhausted (`locked`).

  Decoys are counted exactly like real challenges.
- **Silent limits**, which depend on the destination: 5 per hour and 10 per day per destination, counted from
  `messaging_deliveries` (`category: verification`). When reached, nothing is sent and the response is unchanged.
- **CAPTCHA (D10, TQ-10):**
  - The OTP start endpoints count requests per IP per hour.
  - Above `captcha.threshold`, set in `config/otp.yml`, the request needs a CAPTCHA token.
  - While `captcha.provider` is not configured, those requests get **HTTP 429** (fail closed).
  - CAPTCHA never replaces the rate limits.
- **Circuit breaker (TQ-9),** per channel:
  - It opens when today's (UTC) deliveries reach `daily_budget`, and reopens automatically at the next UTC day.
  - It also opens after `failure_threshold` consecutive provider failures, and reopens automatically after
    `failure_cooldown_seconds`.
  - Opening calls `Rails.error.report`.
  - While open, `issue` / `resend` on that channel return `:channel_unavailable`, the same for every account.
  - Manual re-enable: `bin/rails messaging:reset[channel]`. Status: `bin/rails messaging:status`.

## 9. Flows

### 9.1 Activation (D1, D5, D6, D9)

1. **Invite (D5).**
   - An administrator allowed by `UserPolicy#update?` clicks **Send activation invite** on a pending
     (passwordless, active) account and picks one of its stored contacts.
   - The invite carries the activation page URL and no secret.
   - Limit: 3 per user per day, through `messaging_deliveries`.
   - Audited as `activation_invite_sent`.
2. **Start.**
   - The person types a phone number or email and picks a channel valid for that identifier type (`user_choice`).
   - OA resolves the account: `find_by_phone_login` (an ambiguous match counts as not found) or a case-insensitive
     email match.
   - Eligibility: active, `encrypted_password` blank, the business has the activation flow enabled, and the typed value
     is the stored contact.
   - If eligible, OA issues a challenge (subject = the user, destination = the stored contact). Otherwise it issues a
     decoy.
   - The response is identical in every case.
3. **Verify.**
   - Returns a proof.
   - In one transaction: lock the user, re-check eligibility, consume the proof, check that the proof's destination
     digest equals the current contact's digest, mark that contact `verified`, and issue an `account_activation` grant.
4. **Complete.**
   - Lock the user, resolve the grant (`find_by_token_for`), set the password, `log_audit!("account_activated")`, and
     commit.
   - Then `sign_in` (D9).

**Cutover (D1).** While the business's `account_activation` flow is off, the phone-only claim
(`Users::RegistrationService`) keeps working unchanged. Once the flow is on (only possible with a live phone channel),
the claim refuses that business's accounts with its existing generic message. The sign-up page offers **Activate with a
code**. Both pages answer generically, so neither reveals which business an account belongs to.

### 9.2 Password recovery (D2, D6, D9)

1. **Start.** Same as activation, with two differences:
   - A pending (passwordless) account is answered identically and continues **as activation** (D6). The challenge
     purpose is `account_activation`, and the client is told only "a code was sent".
   - An account with a password needs the typed contact to be `legacy` or `verified`. Otherwise a decoy is issued.
2. **Verify.** Consume the proof, mark that contact `verified`, and issue a `password_recovery` grant (or an activation
   grant for D6).
3. **Complete.**
   - Lock the user, check the grant, set the password, `log_audit!("password_recovered")`, and commit.
   - Every cookie session and remember-me cookie ends, because Devise's session salt is `encrypted_password[0,29]`.
     API token sessions are revoked by the PR #223 account-change hook once token authentication exists.
4. Redirect to the login page. The user is not signed in (D9).

### 9.3 Contact verification (signed in)

1. Issue a challenge to the stored contact (subject = the user).
2. Verify, then consume. Consuming re-checks that the digest equals the current value.
3. Set the contact to `verified`.

### 9.4 Contact change (D12, D16)

**Start:**

1. Check the current password (`valid_password?`). A failure is generic and rate-limited.
2. Canonicalize the new value.
3. Check that it is free. A conflict is refused **with the same message as a wrong password or a generic failure**, and
   rate-limited per user (Q-F2).
4. Issue a `contact_change` challenge **to the new value**.

The old value stays active until confirmation. Confirmation follows the order in §10.2. Administrator edits go through
`Accounts.stage` and leave the new value `unverified` (D12).

### 9.5 Self-registration (D3, D4, D7, D14, TQ-2, TQ-3, TQ-8)

1. **Link.**
   - `GET /join?registration_token=…`: OA looks the link up by digest (it must be active) and stores the link id in the
     session.
   - Then `302` to `/join`, with `Referrer-Policy: no-referrer` on every `/join` response.
   - A revoked or unknown token renders the generic "link not valid" page.
   - The parameter name contains `token`, so it is filtered from logs. The token never appears in a path segment.
2. **Form.**
   - Fields: first name, last name, phone **or** email (at least one), and a channel.
   - Issue a challenge with no subject, the link's business, and a destination canonicalized with the business's
     `phone_country`.
3. **Verify.** One transaction:
   - consume the proof;
   - apply the D14 reapply rule (a request for the same contact rejected less than 7 days ago) and the open-duplicate
     rule;
   - create the `registration_request` (`pending_review`, `expires_at` = now + 30 days).

   The answer is always **"Request submitted"** (D7), including when no row was created.
4. **Review** (`EmployeeDataRequests::JoinRequestsController` at `/employee_data_requests/join_requests/:id`, inside
   the one Employee Add Requests list since 2026-12-25; the separate `/admin/registration_requests` page is gone and its
   GET links redirect; TQ-3):
   - **Visibility:** the owner, or holders of `view_all_employee_requests` whose scope for it is `all_branches`.
   - **Approve** (`approve_employee_requests`):
     1. Lock the request.
     2. Re-check that the identifier is free across businesses.
     3. If it is unavailable: refuse with **only** "This phone number or email cannot be used" (Q-F2) and write a
        `registration_approval_refused` audit entry with masked metadata.
     4. Otherwise: `Accounts.build(business_id:, login:)` → `RegistrationProfile.assign!` (Workforce writes the first and
        last name) → save → mark the contact `verified` → `log_audit!("registration_approved")`.
     5. After commit, send the activation-page link through the verified channel (TQ-8).
   - **Reject** (`reject_employee_requests`): a note is required. Audited. No message is sent (TQ-8).
5. **Jobs:** a daily job moves `pending_review` requests to `expired` after 30 days (D14).
6. The new account finishes through §9.1.

**Isolation from `EmployeeDataRequest` (D4).** The two remain separate aggregates, tables, policies and services; only
the permission codes are reused. Since 2026-12-25 they share **one interface**: the Employee Add Requests list
(`/employee_data_requests`) shows manager, self-service join and invite-link requests together through
`EmployeeDataRequests::UnifiedList`, a read-only union of the two relations, each already scoped by its own policy
(`EmployeeDataRequestPolicy::Scope`, `RegistrationRequestPolicy::Scope`). It never authorizes, approves or rejects: a
registration request is still decided only by `RegistrationReview` under `RegistrationRequestPolicy`. Workforce →
Organization & Access is the allowed direction; the identity workflows still never reach Workforce.

## 10. Invalidation (D16)

### 10.1 Deactivation and administrator contact edits

A `User` after-save hook, running in the saving transaction, handles both:

- `active` changed to false → `Verification.cancel_for_subject!(user, reason: :deactivated)`;
- `phone_number` or `email` changed → `cancel_for_subject!(user, reason: :contact_changed)`.

This covers every path: the toggle, the employee form, onboarding and the console. `Accounts.toggle_active!` locks the
user row. Grants self-invalidate through the token block.

### 10.2 Contact change confirmation (one transaction)

1. Lock the user row.
2. `Verification.consume!(proof, purpose: :contact_change)`:
   - lock the challenge;
   - require `verified`, a matching purpose and a matching subject;
   - read the encrypted destination;
   - set `consumed` and clear the destination.
3. Re-check that the new value is free (`PhoneNumber.stored_forms` plus E.164). The unique index is the backstop.
4. `Accounts.stage(attributes: {kind => new})`, save, then `ContactTrust.mark_verified!(user, kind)`.
5. The after-save hook cancels the user's other `pending` / `verified` challenges. The consumed one is terminal.
6. Grants are invalidated by the token block.
7. `log_audit!("contact_changed", metadata: {kind:, old_hint:, new_hint:})`.
8. **After commit:** send the notice to the old contact through Messaging (D12).

### 10.3 Backstop

Every consume re-validates the subject:

- still active;
- the proof's destination digest equals the digest of its **current** stored contact;
- the contact's trust state allows the purpose.

A challenge that a cancellation missed, for example after a raw SQL write, still cannot succeed.

## 11. Phone normalization (D13)

- `Identity::Destination` parses with `Phonelib.parse(value, business.phone_country)` and requires a valid number
  (`e164`).
- Destinations are canonicalized at send time only. Stored numbers are not rewritten in v1.
- Account lookup keeps `find_by_phone_login` and `PhoneNumber.stored_forms`.
- The countries allowed per channel come from `messaging.yml`.
- **TQ-11:** phonelib 0.10.27 (PR #51) must be merged before P4 starts.

## 12. Delivery pipeline and leakage rules

1. `issue` / `resend` save the challenge state (`code_digest` reset to NULL, counters, `last_sent_at`), then enqueue
   `Verification::DeliverCodeJob` **after commit**, with the challenge id as its only argument. Decoys are never
   enqueued.
2. The job:
   - locks the row;
   - stops if the challenge is not `pending`, is a decoy, or already has a code;
   - checks the silent destination caps;
   - generates the code, writes `code_digest`, `code_issued_at` and `code_expires_at`, and commits.
3. The job then calls `Messaging.deliver` with the code held in a local variable only.
4. On a transient failure the job clears `code_digest` (under the lock) and retries twice (10 s, 30 s) while the
   challenge is valid. Each retry generates a new code. On a permanent failure the code is cleared and the user can
   resend or switch channel.

**Leakage rules:**

- Job arguments carry ids only.
- Email is sent with `deliver_now` inside the job, with logging silenced.
- Adapters never put the body or a full destination in exceptions or logs.
- The parameter is named `otp_code` (filtered by `:otp`), and a bare `code` parameter is filtered by exact name
  (`/\Acode\z/i`). A partial `:code` match would also hide `employee_code` and change model `#inspect` output.
- Codes typed with Arabic-Indic or Eastern Arabic-Indic digits are accepted.
- Phone hints show a fixed mask and the last two digits only (`••••••78`), so a real challenge and a decoy built from a
  national-format number look the same.
- Response bodies never contain a code.
- Audit metadata carries masked hints and public ids only.

Specs enforce all of these: job arguments, the log, the database and responses are searched for the code.

## 13. API and web surface

**API.** Standard envelope (`standard_api_contract!`). Public actions skip `authenticate_user!`. If PR #221 is merged
first, they also declare `skip_api_authorization_check …, reason:`. Every public action is rate-limited.

```
POST /api/v1/auth/activation                  {identifier, channel}                  → 202 {challenge_token, destination_hint, expires_at, resend_available_at}
POST /api/v1/auth/activation/verify           {challenge_token, otp_code}            → 200 {activation_token} | 422
POST /api/v1/auth/activation/complete         {activation_token, password, password_confirmation} → 200 + session (D9)
POST /api/v1/auth/password_recovery           {identifier, channel}                  → 202 (same shape)
POST /api/v1/auth/password_recovery/verify    {challenge_token, otp_code}            → 200 {reset_token} | {activation_token} (D6)
POST /api/v1/auth/password_recovery/complete  {reset_token, password, password_confirmation} → 200, no session (D9)
POST /api/v1/auth/challenges/resend           {challenge_token, channel?}            → 202 | 429 {retry_after}
POST /api/v1/registration_links/resolve       {registration_token}                   → 200 {business_name} | 404 generic
POST /api/v1/registration_requests            {registration_token, first_name, last_name, phone_number|email, channel} → 202
POST /api/v1/registration_requests/verify     {challenge_token, otp_code}            → 202 generic
POST /api/v1/me/contact_verifications         {kind}                                  (signed in)
POST /api/v1/me/contact_verifications/confirm {challenge_token, otp_code}             (signed in)
POST /api/v1/me/contact_changes               {kind, new_value, current_password}     (signed in)
POST /api/v1/me/contact_changes/confirm       {challenge_token, otp_code}             (signed in)
```

- `challenge_token` is a signed, purpose-scoped wrapper of `public_id` (`Rails.application.message_verifier`).
- No token travels in a URL, with one exception: the registration link's `registration_token` query parameter (§9.5).
- `/api/v1/auth/login` and its payload are unchanged.

**Web:**

| Controller | Paths / purpose |
|---|---|
| `Users::ActivationsController` | `/users/activation` |
| `Users::PasswordRecoveriesController` | `/users/password_recovery` |
| `Users::RegistrationRequestsController` | `/join` |
| `Profile::ContactsController` | `/profile/contacts` |
| `EmployeeDataRequests::JoinRequestsController` | Registration review (in Employee Add Requests) |
| `Admin::RegistrationLinksController` | Registration link management |
| `admin/users` | The `send_activation_invite` action |

- Challenge ids and grants are kept in the encrypted session.
- Devise `:passwords` stays skipped.
- Every string has en and ar keys.

## 14. Audit

`log_audit!` writes the following actions. The actor is the user, or the reviewing administrator.

- `account_activated`
- `password_recovered`
- `contact_verified`
- `contact_changed`
- `activation_invite_sent`
- `registration_approved`, `registration_rejected`, `registration_approval_refused`
- `registration_link_created`, `registration_link_rotated`, `registration_link_revoked`

Metadata holds masked hints and challenge public ids only. Anonymous activity (unknown identifiers, registration
submissions) exists only as challenge and request rows, because `audit_logs.actor_id` is NOT NULL.

## 15. Retention (D15)

`OrganizationAccess::Identity::RetentionJob` runs daily (`config/recurring.yml`):

- `verification_challenges` older than 12 months are deleted;
- `messaging_deliveries` older than 12 months are deleted;
- terminal `registration_requests` older than 12 months are redacted: names, contacts and IP digest are set to NULL and
  `redacted_at` is set; the rows remain for counts.

`Verification::ExpiryJob` expires stale challenges and clears their encrypted destinations.
`RegistrationRequests::ExpiryJob` applies the D14 30-day expiry. Audit logs are never touched, which is why they hold no
personal data.

## 16. Feature flags and rollout (TQ-5, D1)

`config/otp.yml` holds the global defaults, **all off**:

- `flows.password_recovery`
- `flows.account_activation`
- `flows.registration`
- `flows.contact_verification`
- `flows.contact_change`
- `phone_sign_in` — approved 2026-12-21 (CG-011-D3), **not implemented yet**; its global value is **not** a YAML
  flow but the audited database switch `phone_sign_in_switch` (R15, `phone_otp_sign_in.md` §7.1, §8.6.3); the
  per-business override works as above; requires a live **phone** channel, and its endpoints answer 404 while it is
  offered nowhere (`phone_otp_sign_in.md` §7)
- `captcha.threshold`, `captcha.provider`

Per-business overrides live in `Business#settings["otp_flows"]`. A flow is effectively enabled for a business only when
both of these hold:

1. the business override, or the global default, is on;
2. `Messaging.live?` holds for a channel that flow can use.

No business is ever switched over implicitly. Rollout is an explicit per-business setting after a live channel passes a
delivery smoke test.

### 16.1 Phone sign-in (CG-011, owner decisions 2026-12-21)

Final, approved decisions, specified in `phone_otp_sign_in.md` (Phase A; not implemented):

- **D1** unknown and ineligible numbers get a decoy and a generic answer; no message is sent for a decoy; phone
  `sign_in` challenges never disclose delivery progress, real or decoy (masked like `UNDISCLOSED_DELIVERY_PURPOSES`,
  while email `sign_in` keeps disclosing).
- **D2** `legacy` and `verified` phone contacts are eligible, `unverified` is not; sign-in never changes the trust
  state (no `legacy` → `verified` promotion).
- **D3** global phone sign-in off by default (database switch, R15 — superseding the earlier YAML proposal);
  per-business override as above; a business with the flow off
  answers like an unknown number.
- **D4** complete E.164 input only; no account is ever chosen arbitrarily; no phone record is modified. Tightened by the
  Phase A review (Q1): any other **active** account holding the number (eligible, pending activation or `unverified`)
  makes it a shared number and gets the decoy.
- **D5** E2E in the `test` environment against the synthetic E2E database with the fake adapters; codes reach the test
  runner only through a test-only mechanism outside the application API (the one approved exception to principle 3,
  limited to that profile, with the Q6 safeguards of §14 of the spec).
- **Q5 (Phase A review)** a phone sign-in creates API tokens or an API-only browser session; it never writes the Devise
  session that HTML views use (§8 of the spec).

## 17. Testing guards

- Boundary specs (§3).
- Tenant registry.
- Enumeration-parity request specs (real vs decoy: status, body, visible limits); for phone sign-in also the SQL
  statement count at start (`phone_otp_sign_in.md` §14).
- Two-connection concurrency specs: verify/verify, consume/consume, deactivate during verification, contact change
  during verification.
- Leakage specs: database, job arguments, logs, responses.
- `MemoryStore` throttle specs.
- Breaker specs.
- Grant reuse / invalidation specs.
- Registration link replay and revocation specs.
- Approval authorization and cross-business specs.
- Q-F2 specs.
- EDR regression specs.
- OpenAPI drift.
- i18n parity.

## 18. Deviations from the Phase 2 proposal (justified)

| Proposal | Implemented | Why |
|---|---|---|
| `verification_deliveries` | `messaging_deliveries` (generic, owned by Messaging) | The breaker (TQ-9) belongs to Messaging and needs the same counts. One log serves both, with no OTP vocabulary in Messaging |
| — | `messaging_channel_states` | The breaker needs persistent state for manual re-enable and policy-based reset (TQ-9) |
| `pending_contact_changes` | A `contact_change` challenge with an encrypted destination | The challenge already carries purpose, subject, encrypted destination, expiry and single use; a second table would duplicate them |
| `registration_request_events` | The request row plus `log_audit!` for decisions | Submission is the row; reviewer decisions have a known actor and belong in the audit log; expiry is a status |
| `destination_ciphertext` | `destination` with `encrypts` | Same content (TQ-6); the Rails attribute name |
| Log adapter | Removed; Fake adapter in development and test | Owner decision: a code must never be printed or logged |

The table count stays at five new tables (`verification_challenges`, `messaging_deliveries`,
`messaging_channel_states`, `registration_requests`, `business_registration_links`), plus four `users` columns and
`businesses.phone_country`.

## 19. Implementation notes (found while implementing)

- **Decoys for undeliverable eligible accounts.** An eligible account whose stored contact cannot be delivered to
  (no `phone_country`, country not allowed) also gets a decoy, so deliverability never reveals that the account
  exists. Decoys are checked for shape only.
- **Self-registration needs both flows.** `registration` is effective only together with `account_activation`
  (approved applicants activate with a code).
- **Policy.** Only `view_all_employee_requests` is branch-scopable, so it carries the All Branches requirement;
  approve / reject need `approve_employee_requests` / `reject_employee_requests` on top (TQ-3).
- **Authorization net (#221, merged 2026-12-10).** Every public or self-service OTP API action is exempted with a
  reason and pinned in `spec/requests/api/v1/authorization_enforcement_spec.rb`.
- **Flags.** `Business#settings["otp_flows"]` is written only by `Identity::Flags.set!` (an owner of that business,
  row lock, audited) and is protected from every other settings save. Operators use `bin/rails "otp:flow[…]"` and
  `otp:status`.
- **Signed-in API tokens.** API clients carry challenges as signed, purpose-scoped `challenge_token`s (30 minutes);
  the self-registration token also carries the registrant's names between start and verify.

## 20. Pre-merge audit remediation (2026-12-11) — behaviour as merged

- **Supersede parity (H1).** Every issue cancels any pending challenge of the same purpose with the same destination
  digest **or** the same supersede key — for real and decoy challenges alike. Anonymous starts pass the typed
  identifier's lookup key (`PhoneNumber.comparison_key` / lower-cased email) on both paths, so a repeated start in any
  format supersedes identically. One pending challenge per (purpose, destination) and per (purpose, key), decoys
  included. Decoys enqueue the (no-op) delivery job too, so both paths perform the same writes; no artificial delays.
- **Destination caps.** The cap check and the delivery record run under a per-destination advisory lock, so
  concurrent jobs across purposes, resends and workers can never exceed 5 / hour and 10 / day.
- **Live channels only.** `Messaging.available?` requires a live channel (operator flag + live-capable adapter +
  country allow-list); an enabled Fake adapter never carries a flow.
- **Encryption readiness (M5).** `EncryptionReadiness` (names only, never values). `Verification.issue` and
  `Identity::Flags.enabled?` require it; a production boot is refused when an OTP flow is switched on globally (or API
  tokens are enabled) without `active_record_encryption.*` keys.
- **Shared branch IPs (M7).** The CAPTCHA gate counts distinct identifiers per IP per hour (staff behind one branch IP
  each type their own; repeats count once) and starts per identifier from any IP per hour; above either threshold a
  CAPTCHA is required and, with no provider configured, the request gets 429 (fail closed). The per-IP request limit is
  a configurable volumetric ceiling. Thresholds: `config/otp.yml`.
- **Availability signal (L2).** Only reviewers who may approve or reject receive the limited "cannot be used" signal.
- **Canonical host (L5).** Invite, approval and registration-link / QR URLs use `action_mailer.default_url_options`
  (`APP_HOST` in production), never the request Host.
- **Registration insert savepoint (L1).** A concurrent identical submission no longer rolls back the surrounding
  transaction.
- **Platform guard.** `otp_identity_boundary_spec` pins every caller of the Verification API to the Organization &
  Access identity surfaces.

## 21. Operations

**Recurring jobs (`config/recurring.yml`, all on the `background` queue; picked up when the web container — which runs
Solid Queue in Puma — is replaced):**

| Entry | Job | Schedule |
|---|---|---|
| `messaging_retention` | `Messaging::RetentionJob` (12 months) | daily 03:15 |
| `expire_verification_challenges` | `Verification::ExpiryJob` (30-minute lifetime) | every 10 minutes |
| `verification_retention` | `Verification::RetentionJob` (12 months) | daily 03:30 |
| `registration_housekeeping` | `OrganizationAccess::RegistrationHousekeepingJob` (30-day expiry, 12-month redaction) | daily 03:45 |
| `api_token_retention` | `OrganizationAccess::ApiTokenRetentionJob` (tokens, IP 90 days from collection, sessions 1 year) | daily 04:00 |
| `api_token_replay_sweep` | `OrganizationAccess::ApiTokenReplaySweepJob` (grace payloads past 10 s) | every minute |

**Code delivery.** `Verification::DeliverCodeJob` runs on the `otp` queue, served today by the single `"*"` worker
(3 threads × `JOB_CONCURRENCY`). Before a live provider is enabled, add a dedicated worker for `otp` in
`config/queue.yml` so long payroll / import jobs cannot delay codes (a supervisor restart applies it).

**Deploying (since #234).** Containers never migrate. Order: build → review the pending migrations' SQL and impact →
owner-approved `bin/migrate` → replace web. A production web server refuses to boot while migrations are pending.

## 22. Implementation status

See `docs/architecture/otp_decision_register.md` §5.
