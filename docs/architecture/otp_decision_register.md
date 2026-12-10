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
| D4 | Reuse `review_employee_requests` / `approve_employee_requests`; registration is its own aggregate and workflow | §5.6, §9.5 |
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

## 5. Implementation status

| Phase | Scope | Status |
|---|---|---|
| P0 | Architecture document, ADR, this register | Done (this PR) |
| P0.5 | Web login rate limiting (TQ-12) | See the PR list in the delivery report |
| P1 | Messaging infrastructure | See the PR list in the delivery report |
| P2 | Verification engine | See the PR list in the delivery report |
| P3 | Contact trust, `phone_country`, invalidation, contact verification | See the PR list in the delivery report |
| P4 | Password recovery | **Blocked by TQ-11 until PR #51 is merged** |
| P5 | Activation and invites | See the PR list in the delivery report |
| P6 | Self-registration | See the PR list in the delivery report |
| P7 | Contact change | See the PR list in the delivery report |
| P8 | Live provider, rollout | Needs a provider choice and credentials (D11) |
| Token authentication | T1–T6 slices of PR #223 | See the delivery report |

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
