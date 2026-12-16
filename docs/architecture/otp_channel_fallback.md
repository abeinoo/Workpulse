# OTP channel policy: WhatsApp by default, automatic SMS fallback

Status: implemented provider-neutral, on the fake adapter (decisions CP-0…CP-E in
[`otp_decision_register.md`](otp_decision_register.md) §4c). The migration is **applied in Development only** (owner-approved, 2026-12-16), not in Production; see
[`otp_channel_fallback_migration_review.md`](otp_channel_fallback_migration_review.md).
Production is unchanged: no provider, no credentials, no webhook, every channel off.

## 1. Behaviour

| Situation | What happens |
|---|---|
| Phone OTP, no channel (or `whatsapp`) requested | WhatsApp, when the channel is available (enabled, live, breaker closed) |
| WhatsApp unavailable at the start, or the destination's country is not allowed on WhatsApp | SMS directly; only one channel is ever sent |
| `sms` / `email` requested explicitly | That channel only; no fallback |
| WhatsApp accepts the message | `delivery_state: submitted`. Nothing else happens until the provider reports an outcome |
| WhatsApp is pending or slow (no callback, or `accepted`) | **Nothing.** SMS is never sent because of a delay |
| WhatsApp rejects the message at once (definitive), or the channel became unavailable after the start | The same job sends the **same code** by SMS, after checking the caps again |
| The provider later reports a definitive WhatsApp failure (callback) | The code is **invalidated at once**. The job is re-enqueued on SMS and generates a **new** code. Same challenge |
| Transient WhatsApp failure (outcome unknown) | The existing retry on the same channel (10 s, 30 s) with a new code. Once those retries are used up, the next attempt goes by SMS |
| SMS fails too | `delivery_state: failed`, no valid code, the challenge stays pending. The user may resend (cooldown, max 3) |
| WhatsApp delivered (callback) | `delivery_state: delivered` |

Invariants:

- **One fallback per send.** A send is the first one or one user resend. This is guarded by `fallback_at` (under the
  challenge row lock) and the unique `messaging_deliveries.fallback_of_id`. A user resend starts a new send with its own
  allowance.
- **The fallback never counts as a resend.** `resends_count` and the cooldowns are unchanged by it.
- **Never two valid codes.** A later failure clears `code_digest` before the SMS job runs. An immediate failure reuses
  the one code.
- **Sequential, never simultaneous.** Fallback sends happen in the same job under the per-destination advisory lock, or
  after the WhatsApp outcome is final.
- **Unchanged limits (D17).** Validity is 5 minutes per code, with 5 attempts, 3 resends, the 30-minute challenge
  lifetime, and HMAC-only codes. Every WhatsApp and SMS attempt counts towards the 5 / hour and 10 / day per-destination
  caps (CP-C). A fallback that would exceed a cap is not sent: the challenge becomes `failed`, silently, as before.
- **Circuit breaker (TQ-9).** Recipient-specific failures (`failure_kind: recipient`, e.g. the number is not on WhatsApp)
  never count. Provider-wide (`provider`) and `transient` failures count, whether they arrive at once or in a callback.

## 2. Components

| Layer | Component | Role |
|---|---|---|
| Messaging | `Messaging.deliver(…, idempotency_key:, fallback_of_id:, fallback_reason:)` | Each key is sent at most once: a repeat returns the recorded outcome without calling the provider. The key goes to the adapter too, for provider-side deduplication |
| Messaging | `DeliveryResult#failure_kind` | `recipient`, `provider` or `transient`. Adapters classify; `definitive_failure?` / `channel_failure?` decide |
| Messaging | `Messaging::StatusCallbacks.ingest(adapter_name:, raw_body:, headers:)` | Signature check first, then records each event once (`messaging_delivery_events`, unique per provider event id), counts the breaker, notifies the listeners |
| Messaging | Adapter interface | `deliver(channel:, destination:, message:, idempotency_key:)`, `status_callbacks?`, `parse_status_callback(raw_body:, headers:)`. The latter raises `StatusCallbacks::InvalidSignature` unless authenticated |
| Verification | `Verification.issue` / `resend` | `channel` optional; `preferred_channel` and `start_channel` choose the channel |
| Verification | `DeliverCodeJob` | Generates the code, sends it, makes the immediate fallback, retries, and records `last_delivery_id` and `delivery_state` |
| Verification | `Verification::DeliveryStatus.apply` | Listener (initializer `messaging_status_listeners.rb`): sets `delivered`, or makes the later fallback, or sets `failed`. Idempotent |

Messaging still knows nothing about OTP (boundary spec): Verification subscribes to status updates by name.

## 3. Delivery state (challenge)

`delivery_state`: `queued` → `submitted` → `delivered`, or `failed`. A later fallback moves `submitted` back to
`queued`. Old challenges with no state read as `submitted` when a code digest exists, otherwise `queued`.
`delivery_channel` is the channel of the current code. `channel` stays what the user started or resent on.
`Proof#channel` is the delivery channel, so a registration verified through the fallback records `verified_channel: sms`.

**Anonymous flows (account activation, password recovery) never disclose delivery progress.** Their handles always say
`delivery_state: queued` and `delivery_channel = channel`, for real challenges and decoys alike. Otherwise "delivered",
"failed" or a switch to SMS would tell a real account from a decoy. The web page for those flows says that SMS is used
if WhatsApp cannot deliver.

## 4. Records (no code, body, destination or secret anywhere)

- `messaging_deliveries` (append-only): provider, channel, status, `failure_kind`, `error_code` (sanitized),
  `provider_message_id`, `idempotency_key`, `fallback_of_id`, `fallback_reason` (e.g. `whatsapp_recipient`),
  `created_at`.
- `messaging_delivery_events` (append-only): provider, provider event id, status, `failure_kind`, `error_code`,
  `occurred_at`, `created_at`.
- `verification_challenges`: `delivery_channel`, `delivery_state`, `last_delivery_id`, `deliveries_count`,
  `fallback_at`, `fallback_reason`.

Retention stays at 12 months (D15). Events are deleted with their delivery (`ON DELETE CASCADE`). References to a
deleted delivery become NULL.

## 5. API contract (CP-D)

- `channel` is **optional** on: `POST /api/v1/auth/activation`, `POST /api/v1/registration_requests`,
  `POST /api/v1/me/contact_verifications`, `POST /api/v1/me/contact_changes`.
- OTP responses gain `delivery_state` and `delivery_channel` (`OtpChallengeData` in OpenAPI). The TypeScript client is
  regenerated.
- **Compatibility:** additive for every existing client. Two behaviour changes:
  1. An explicit `channel: "whatsapp"` while WhatsApp is unavailable used to return `422 otp.channel_unavailable`. It now
     sends by SMS, and the response says `channel: "sms"` (CP-C).
  2. A definitive provider rejection is no longer retried on the same channel (it cannot succeed). WhatsApp falls back
     to SMS; any other channel ends in `failed`.
- Not added: a status-read endpoint. Without one, an API client sees the delivery state only in start and resend
  responses. Polling needs new public operations, which need separate approval (§7).

## 6. Webhook security requirements (for the provider approval, CP-E)

The intake is built and tested, but no HTTP route exists yet. When a provider is approved, its endpoint must:

1. pass the **raw** request body and headers to `StatusCallbacks.ingest` before any parsing;
2. authenticate with the provider's scheme in the adapter: an HMAC signature over timestamp and body, compared in
   constant time, with a replay window of at most 5 minutes (as the fake adapter does);
3. keep the signing secret only in `Rails.application.credentials.messaging.<provider>`;
4. answer 401 on `:invalid_signature`, and 2xx otherwise. Answer 5xx when `listener_errors > 0`, so that the provider
   retries; listeners are idempotent;
5. skip CSRF and session handling, be rate limited per IP, keep request bodies out of logs (filter parameters), and be
   listed in the authorization-enforcement pin.

## 7. Open items, each needing separate approval

- **Providers and credentials (CP-E):** WhatsApp Business Solution Provider (BSP) and SMS provider choice, adapters,
  approved WhatsApp templates, the public webhook route, and smoke tests before `live: true`.
- **Running the migration** in Development and then Production (CP-B).
- **Optional:** `GET` status endpoints for authenticated and registration challenges, so clients can show "delivered" or
  "failed" without a resend.

## 8. Tests

- `spec/services/verification_channel_fallback_spec.rb` covers:
  - the default channel; SMS directly when WhatsApp is unavailable; explicit SMS;
  - successful WhatsApp delivery; delayed WhatsApp delivery;
  - immediate rejection, with the same code and no resend;
  - recipient vs. provider failures and the circuit breaker;
  - a later failure: old code invalid, new SMS code;
  - duplicate callbacks, including two callbacks before the SMS job runs; out-of-order and stale callbacks;
  - idempotency, including job re-runs;
  - both channels failing, then a controlled resend;
  - transient WhatsApp failures, then SMS;
  - caps across both channels;
  - masking in anonymous flows.
- `spec/services/messaging/status_callbacks_spec.rb` covers:
  - signatures: tampered body, wrong signature, missing headers, stale timestamp, Rack header names;
  - unsupported adapters;
  - recording each event once with no secrets; unknown or malformed events;
  - the circuit breaker;
  - listener dispatch, and error reports that give the class name only.
- `spec/requests/api/v1/me/contact_verifications_spec.rb` covers the omitted channel → WhatsApp with `delivery_state`,
  and the resend after both channels fail.
