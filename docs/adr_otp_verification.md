# ADR: Centralized OTP Verification

**Status:** Accepted. Product decisions OTP-D1…D17, technical decisions TQ-1…TQ-12 and Q-F2 were approved by the owner
on 2026-12-10.
**Date:** 2026-12-10
**Design:** `docs/architecture/otp_verification_architecture.md`
**Register:** `docs/architecture/otp_decision_register.md`
**Related:**
- D-1 (identity review, 2026-12-08)
- D-2 (`docs/adr_platform_admin_identity.md`)
- OA-S6 reversal (2026-11-15)
- OA-S9 (web login throttling)
- API token design (PR #223, T-1…T-7)

## Context

Work Pulse cannot prove that a person controls a phone number or email address:

- Activation relies on the phone number alone, an accepted risk since 2026-11-15.
- There is no self-service password recovery.
- Contacts have no verification state.
- Self-registration into a business does not exist.
- The application cannot send SMS, WhatsApp or email.
- Identifiers are globally unique (D-1).
- The modular monolith forbids Organization & Access from depending on other domains (`UPSTREAM OA => []`).

## Decision

1. **Two Infrastructure components**, neither of which depends on any domain:
   - **`Verification`:** purpose-scoped challenges; HMAC-SHA256 codes generated inside the delivery job; atomic attempt
     counting; single-use proofs; decoys for enumeration parity.
   - **`Messaging`:** provider-independent channel adapters for SMS, WhatsApp and email; an append-only delivery log; a
     per-channel circuit breaker.
2. **Organization & Access owns every workflow:** activation, recovery, contact verification and change, registration
   submission and review, invites and links.
3. **Workforce profile fields** written at registration approval go through an OA-defined, WF-implemented contract
   (`RegistrationProfile`), following the `MembershipProvider` pattern.
4. **Self-registration** is its own aggregate (`RegistrationRequest`). It reuses the onboarding permission codes and is
   never merged with `EmployeeDataRequest`.
5. **Grants** use `generates_token_for` with a 10-minute life, bound to the password hash, the account status and the
   contact values. There is no grants table, and Devise `recoverable` is not used.
6. **Each contact has a trust state:** `legacy`, `unverified` or `verified`.
7. **Phones are converted to E.164 at send time** with phonelib and `businesses.phone_country`. Stored data is not
   rewritten.
8. **Every flow is off by default.** A flow is enabled per business, only once a live channel exists. Until then the
   phone-only claim stays as it is.
9. **No Log adapter.** Development and tests use the Fake adapter. A plaintext code is never printed, logged, persisted
   or enqueued.
10. **Platform administrators do not use this engine** (TOTP per D2-Q5). They share no challenge or grant.

## Consequences

**Positive:**
- One audited, provider-independent capability.
- No plaintext code anywhere.
- Enumeration-safe responses.
- An additive schema.
- No change to the login contract.

**Negative:**
- Five new tables, four `users` columns and `businesses.phone_country`.
- Active Record encryption keys must be added to the credentials of every environment except test.
- A QR gem (`rqrcode`).
- Reviewers keep a limited "identifier unavailable" signal (Q-F2).
- Local development cannot receive codes; this is the price of having no Log adapter.

**Operational:**
- Provider accounts and WhatsApp template approval.
- Daily budgets.
- Scheduled jobs for expiry and retention.
- A per-business rollout.

## Alternatives rejected

| Alternative | Reason |
|---|---|
| Devise `confirmable` / `recoverable` | Email-centric. One token column for every purpose. A global 6-hour window. Re-opens the Devise routes that BUG-051 closed |
| Provider-hosted verify APIs | Ties OTP behaviour to one vendor (against D11). No purpose binding in our data. Harder enumeration parity |
| Storing codes reversibly | Any database or backup reader could recover live codes |
| Merging registrations into `EmployeeDataRequest` | Different submitter model (anonymous), different data, and D4 |
| Per-business identifier uniqueness | Contradicts D-1 |
| Verification inside OA | Couples a reusable primitive to one domain |
| A Log adapter for development | Owner decision: codes must never reach a log |

## Compliance (how this ADR is enforced)

- Boundary specs for `Verification`, `Messaging` and the OA identity workflows.
- Tenant registry entries.
- A contract registration spec.
- Leakage, enumeration, concurrency, invalidation and Q-F2 specs.
- Feature flags off by default, checked in `config/otp.yml` by a spec.
