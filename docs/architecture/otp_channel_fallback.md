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
- **Only to an available SMS channel.** Every fallback (immediate, after exhausted retries, after a callback) needs SMS
  to be available (enabled, live, breaker closed) and the destination's country allowed; otherwise `delivery_state:
  failed` and no valid code. A merely enabled channel (the Fake adapter in development) never receives one (BUG-086,
  owner decision D1, 2026-12-24).
- **Never two valid codes.** A later failure clears `code_digest` before the SMS job runs. An immediate failure reuses
  the one code.
- **Sequential, never simultaneous.** Fallback sends happen in the same job under the per-destination advisory lock, or
  after the WhatsApp outcome is final.
- **Unchanged limits (D17).** Validity is 5 minutes per SMS code and 10 minutes per WhatsApp code (2026-12-21, to
  match the approved template's printed expiry; an SMS fallback reusing a WhatsApp code keeps its 10 minutes and
  says so), with 5 attempts, 3 resends, the 30-minute challenge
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
- **Status reads (owner-approved 2026-12-21).** A code's expiry can change after the start answer: a late WhatsApp
  failure or exhausted WhatsApp retries replace the code by a NEW SMS code valid 5 minutes from its generation (same
  challenge and token), which can be earlier than the 10-minute WhatsApp expiry first answered. Read-only status
  operations return the current state:

  | Operation | Authentication |
  |---|---|
  | `POST /api/v1/auth/activation/status` | the activation challenge token (anonymous) |
  | `POST /api/v1/registration_requests/status` | the registration challenge token (anonymous) |
  | `POST /api/v1/me/contact_verifications/status` | signed in + the user's own challenge token |
  | `POST /api/v1/me/contact_changes/status` | signed in + the user's own challenge token |

  - Body `{ challenge_token }`; `POST` keeps the token out of URLs and access logs (it is a filtered parameter). The
    caller's token is returned as is — none is minted and nothing is extended. `Cache-Control: no-store`.
  - **Read-only**: one `SELECT` (`Verification.status`) — no lock, write, code, delivery, resend or job; a challenge
    lifetime that is over is reported, never recorded.
  - Data: `OtpChallengeData`. `expires_at` is the stored expiry of the current code — authoritative — and `null` while
    no code is usable (being sent after a failure, retried, or failed).
  - Errors: the same codes as the other steps — `otp.not_found` (unknown, forged, other-purpose or expired token, another
    user's challenge, or no longer pending: superseded, cancelled, verified, consumed) and `otp.locked`.
  - Rate limit: 60 per 15 minutes per IP (anonymous) or per user (signed in), separate from the verify/resend budgets.
  - **Account activation and password recovery never disclose account existence.** Real and decoy challenges answer
    identically: `delivery_state` is always `queued`, `delivery_channel` equals `channel`, and `expires_at` is
    account-independent — the last send time plus the shortest validity of the channel kind (phone 5 minutes, email
    10). This also applies to start and resend answers: the stored expiry differs between real and decoy challenges (a
    decoy is never delivered: the job or a fallback never touch it). The answer is never later than
    the real code's expiry; a WhatsApp code works up to 10 minutes. Activation answers do not change between sends, so
    activation clients need not poll. Password recovery has no API.
  - **One phone allow-list (M-1, security audit 2026-12-21).** `channels.sms.allowed_countries` and
    `channels.whatsapp.allowed_countries` must be identical (compared as sets); `Messaging::Config.validate!`
    refuses any other `config/messaging.yml` on every load and at boot. With different lists a real anonymous start
    or resend to a country allowed on only one channel would take an extra circuit-breaker check (and could answer
    `otp.channel_unavailable`) where a decoy does not — a timing and outcome side channel.
  - Email sign-in (`/auth/email_otp`) has no status operation: email has no fallback, so its expiry never changes after
    the code is generated.
- **Client integration (required; mobile/web API clients are outside this repository).** After a start or resend, poll
  the flow's status every 5–10 seconds while `delivery_state` is `queued` or `submitted`, for at most 2 minutes; stop at
  `delivered` or `failed`, or when the user submits the code. On every answer, REPLACE the displayed expiry (and
  channel) with the new values — never extend or recompute it locally; on `expires_at: null` show "code on its way"
  rather than a countdown. When the displayed expiry passes, stop treating the code as usable and offer a resend once
  `resend_available_at` has passed (`resends_remaining` > 0); the resend answer carries the new expiry. Treat
  `otp.not_found` / `otp.locked` / `otp.expired` as the end of the challenge: stop polling and start again.
  Every status answer, errors included (400, 401, 422, 429), is sent with `Cache-Control: no-store`.

## 6. Webhook security (CP-E; Meta WhatsApp, owner decisions D1–D5, 2026-12-17)

The first provider endpoint is the **Meta WhatsApp Cloud API** webhook (`Webhooks::MetaWhatsappController`, outside
`/api`, D5). It is implemented and tested but **not live**: no credentials exist, nothing is deployed, and no Meta
callback URL is configured. Owner configuration steps: [`docs/operations/meta_whatsapp_configuration.md`](../operations/meta_whatsapp_configuration.md).

| Route | Authentication | Answers |
|---|---|---|
| `GET /webhooks/meta/whatsapp` | Subscription handshake only: `hub.mode=subscribe` and `hub.verify_token` equal, in constant time, to `messaging.meta_whatsapp.webhook_verify_token`; `hub.challenge` must be 1–128 of `[A-Za-z0-9_-]` | 200 with the challenge as `text/plain`; 400 when a parameter is missing; 403 otherwise (including when no token is configured) |
| `POST /webhooks/meta/whatsapp` | `X-Hub-Signature-256: sha256=<hex>`, HMAC-SHA256 of the **raw** body keyed with the Meta App Secret (`messaging.meta_whatsapp.app_secret`), compared in constant time **before** the body is parsed | 401 invalid or missing signature · 404 no App Secret configured · 413 body over 256 KiB · 415 not `application/json` · 411 no `Content-Length` · 500 when a listener failed (Meta retries; listeners are idempotent) · 200 otherwise. Every response body is empty |

The verify token never authenticates a POST, and the App Secret never authenticates the GET. IP addresses are not
used as authentication.

**Replay protection (D3).** Meta signs the body only; its webhook carries no signed timestamp, and Meta retries an
unacknowledged notification for up to 7 days. A timestamp window would therefore be fictitious and is deliberately
**not** implemented (this replaces the earlier "replay window of at most 5 minutes" requirement, which still applies
to the fake adapter). Replay safety comes from idempotency instead: every status becomes one event with
`provider_event_id = "<wamid>:<status>"`, recorded once under the unique index on `(provider, provider_event_id)`;
a replayed or retried notification records nothing new, and `Verification::DeliveryStatus` is idempotent and ignores
out-of-order or superseded updates.

**Status mapping.** Meta `sent` → `accepted` (never a reason to fall back), `delivered`, `read`, `failed`. A failure is
classified by Meta's numeric error code: recipient-specific codes (130403, 131021, 131026, 131047, 131049, 131050,
131056) never count towards the WhatsApp circuit breaker; temporary codes (2, 4, 80007, 130429, 131000, 131016,
131057, 133004) are transient; every other or missing code is provider-wide. Only `meta:<numeric code>` is
recorded — never Meta's message text or details.

**Incoming user messages (D4)** are acknowledged with 200 and dropped: not stored, not answered. Other webhook fields,
other objects, unknown statuses, and an authentic body that is malformed or nested deeper than 20 levels are
acknowledged without recording anything.

**Hardening.** `ActionController::API` (no session, cookie, CSRF token, Devise or Pundit); no parameter wrapping;
rate limits per client IP in separate buckets (GET 30 / hour, POST 600 / minute, via `Api::RateLimitStore`; forwarded
headers count only from a trusted proxy); `Middleware::WebhookRequestGuard`, at the front of the middleware stack,
answers 413 / 411 / 400 for a body over 256 KiB, a POST without `Content-Length` or a malformed one, and keeps Rails
from parsing the body at all, so the adapter's parse after the HMAC check is the only one; `Middleware::WebhookParameterFilter`
replaces the parameter filter for `/webhooks/*` (router-normalized path) so the Rails request log shows every
parameter value — and the query string in the logged path — as `[FILTERED]`. The reverse proxy must still limit the
body size, keep the query string out of its logs and pass the real client address
(`docs/operations/meta_whatsapp_configuration.md` §5). The controller writes one line, with outcome counts only. The
webhook is outside `/api`, so it is not in the API authorization-enforcement register; its two actions and their
authentication are pinned in `spec/requests/webhooks/meta_whatsapp_spec.rb`.

**Sending adapter (D1).** `Messaging::Adapters::MetaWhatsapp#deliver` posts an approved WhatsApp *authentication*
template (code as the body parameter and the copy-code button parameter). It is **disabled**: it is live-capable only
when the access token, phone number id, API version, template name and template language are all configured, and no
channel in `config/messaging.yml` selects it. Its HTTP transport refuses to run in the test environment.

Secrets live only in `Rails.application.credentials.messaging.meta_whatsapp` (D2); non-secret settings (API version,
template name and language) in `config/messaging.yml` `providers.meta_whatsapp`, left blank until the owner approves
them.

## 7. Open items, each needing separate approval

- **Providers and credentials (CP-E):** the Meta WhatsApp webhook and a disabled sending adapter are implemented
  (§6). Still to approve separately: Meta credentials, the authentication template name and language, the API
  version, deploying the webhook, the public callback URL and its registration in Meta, the SMS provider, smoke tests,
  and selecting the adapter / `live: true`.
- **Running the migration** in Development and then Production (CP-B).
- ~~Optional: status endpoints~~ — done as read-only `POST …/status` operations (§5, 2026-12-21).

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
- `spec/requests/webhooks/meta_whatsapp_spec.rb` (Meta webhook) covers:
  - the GET handshake: valid token, wrong token, wrong mode, malformed challenge, missing parameters, no token
    configured, rate limit, no cookie, nothing in the logs;
  - POST signatures: missing, malformed, wrong secret, tampered body; malformed JSON with an invalid (401) and a
    valid (200) signature; 404 without an App Secret; 413, 415; 500 on a listener error;
  - duplicate (retried) notifications recorded once; sent / delivered / read in any order; unknown message ids;
    incoming user messages dropped; other fields and unexpected shapes acknowledged;
  - no secret, signature, payload value, wamid or phone number in any log line;
  - the circuit breaker: recipient vs. provider failures;
  - end to end with WhatsApp routed through the Meta adapter (configuration and HTTP stubbed): delivered → no SMS;
    `sent` only → no fallback; a late failure → old code invalid, one new SMS code, no resend, even when Meta retries
    the notification; a failure after delivery → ignored.
- `spec/services/messaging/adapters/meta_whatsapp_spec.rb` covers the disabled default (registered, selected by no
  channel, not live-capable, blank settings, no network in test), the template request, error-code classification,
  network failures, and the status parser.
- `spec/lib/middleware/webhook_parameter_filter_spec.rb` covers the log filter for `/webhooks/*` only.
