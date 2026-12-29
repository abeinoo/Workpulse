# Meta WhatsApp Cloud API: configuration checklist (not yet approved)

Status (2026-12-17): the webhook and a **disabled** sending adapter are in the code (owner decisions D1–D5;
design: [`docs/architecture/otp_channel_fallback.md`](../architecture/otp_channel_fallback.md) §6). Nothing below has
been done. **Each step needs its own owner approval.** The integration is not live until a real, signed Meta
callback has been received and verified on the deployed server.

**2026-12-22:** the end-to-end production activation order (backup, migrations, credentials, Meta, configuration,
smoke test, controlled test, rollback) and the blockers found by a read-only Meta check are in
[`whatsapp_otp_activation.md`](whatsapp_otp_activation.md). Operator tools:
`bin/rails messaging:whatsapp:readiness [REMOTE=yes]` (read-only) and
`bin/rails "messaging:smoke_test_whatsapp[+E164,locale]" CONFIRM=yes` (one message, owner approval).

**Code readiness is not deployment readiness.** Merging the code makes the endpoint *exist* once deployed; it does
not make it safe to register with Meta. The reverse-proxy requirements in §5 are outside the application and must be
verified on the server (§6, step 0) **before** the callback URL is entered in Meta.

## 1. Prerequisites

- Production must first be at the schema the OTP channel policy needs (migration `20261216100000`, CP-B), and the
  application release containing this webhook must be deployed. Both need separate approval.
- The callback URL must be HTTPS on the production host, path `/webhooks/meta/whatsapp`. Do not register any URL in
  Meta until the release is deployed and the GET handshake has been tested.

## 2. Secrets — Rails credentials only (D2)

Set with `bin/rails credentials:edit` (Production credentials, by the operator). Never in `config/messaging.yml`,
environment files, the repository, tickets or chat.

```yaml
messaging:
  meta_whatsapp:
    access_token:          # System User access token with whatsapp_business_messaging
    phone_number_id:       # numeric WhatsApp phone number id (Meta's id, not the phone number)
    app_secret:            # Meta App Secret — signs every POST (X-Hub-Signature-256)
    webhook_verify_token:  # a long random value chosen by us, entered once in Meta's webhook settings
    business_account_id:   # optional, for reference only — the code does not read it
```

- `webhook_verify_token`: generate a fresh random value (e.g. `ruby -rsecurerandom -e 'puts SecureRandom.hex(32)'`).
  It only answers Meta's subscription handshake; it never authenticates notifications.
- Without `app_secret` the endpoint answers 404 to every POST; without `webhook_verify_token` the handshake is refused.
- Without the access token or phone number id the adapter cannot send.

## 3. Non-secret settings — `config/messaging.yml` (left blank on purpose)

```yaml
shared:
  providers:
    meta_whatsapp:
      api_version:                        # e.g. "v27.0" — to be approved
      templates:
        verification_code:
          languages:                          # application locale → its own approved template; every locale required
            en:
              name: workpulse_login_otp       # AUTHENTICATION, copy code, 10 minutes (owner, 2026-12-29)
              language: en
            ar:
              name: workpulse_ar_login_otp    # AUTHENTICATION, copy code, 10 minutes (owner, 2026-12-29)
              language: ar
```

Each name and language must come from a template Meta has **approved** in the WhatsApp Business Account the
credentials belong to (approval does not carry over to another account); they are not to be guessed. The adapter
(`MetaWhatsapp.template_for`) picks the template from the message's locale (the user's locale; an unknown locale uses
the default, `en`) and stays not live-capable unless every application locale has a name and a language. The earlier
form, one shared `name` with a bare language code per locale (`en: en_US`), is still accepted. It sends the code as the template's body
parameter and as the copy-code URL-button parameter (`type: button`, `sub_type: url`, `index: "0"`), so the template
must be an authentication template with a copy-code button.

The expiry printed under the code is the template's `code_expiration_minutes` (10), fixed at template creation; the
send request cannot change it. `Verification::Policy::VALIDITY["whatsapp"]` is therefore 10 minutes. Changing either
needs the other changed (and the template re-approved) at the same time. When WhatsApp rejects a code at once and the
same code goes by SMS, its expiry is not changed: the SMS states the code's own 10-minute window, so the `expires_at`
already returned to the app stays exact. A new code sent by SMS (WhatsApp unavailable at the start, or a later
provider failure) follows the SMS policy: 5 minutes.

## 4. Selecting the adapter (separate approval, after a smoke test)

`config/messaging.yml` `channels.whatsapp`: `adapter: meta_whatsapp`, `enabled: true`, `allowed_countries: [...]`,
and `live: true` only after a successful delivery smoke test to an internal number. OTP flows stay off until enabled
separately.

## 5. Reverse proxy and logging requirements (deployment owner)

Request path in the shipped topology: client → **Nginx** (TLS) → `127.0.0.1:3000` → Docker → **Thruster** (no TLS)
→ Puma/Rails. The application cannot enforce any of the following itself; each must hold on the deployed server.

### 5.1 Do not log the GET query string (verify token)

Meta's subscription handshake is `GET /webhooks/meta/whatsapp?hub.mode=…&hub.verify_token=…&hub.challenge=…`. The
default Nginx `combined` format logs `$request`, which contains the query string and therefore the verify token. The
Rails log is already safe (every parameter is `[FILTERED]`, also for `//webhooks/…` and trailing-slash variants).

Requirement: for every `/webhooks/` path, the Nginx access log must use a format **without** `$request`,
`$request_uri`, `$args`, `$query_string` or `$arg_*`, logging `$uri` (the path only) instead. Suggested approach
(an Nginx change — separate approval; adapt names and paths to the server):

```nginx
# http {} context
log_format webhook_no_query '$remote_addr - [$time_local] "$request_method $uri $server_protocol" '
                            '$status $body_bytes_sent $request_length $request_time "$http_user_agent"';

# server {} context — a prefix location, so /webhooks/meta/whatsapp/ (trailing slash, which Rails also routes)
# is covered as well; do not use an exact-match (=) location
location ^~ /webhooks/ {
    access_log /var/log/nginx/access.log webhook_no_query;
    client_max_body_size 256k;            # §5.2
    # proxy_pass and proxy_set_header lines identical to `location /` (X-Forwarded-For: §5.3)
}
```

Also:
- Nginx **error log** lines quote the full request line (`request: "GET …?hub.verify_token=…"`) and that cannot be
  turned off per field. Keep error-log access restricted; if any error line was written for a handshake, generate a
  new verify token and repeat the handshake.
- **Thruster** logs every request by default (`LOG_REQUESTS`, to the container log). Confirm on the deployed release
  whether its request line includes the query string; if it does, either set `LOG_REQUESTS=false` for the web
  container or treat the container log like the Nginx error log above (a deployment change — separate approval).
- Any other log or monitoring hop in front of Nginx (CDN, load balancer, uptime tools) must meet the same rule.

### 5.2 Reject oversized bodies at the proxy

Notifications are small JSON documents. The application refuses a body over **256 KiB** (413) before any middleware
or Rails parses it (`Middleware::WebhookRequestGuard`), and Rails never parses the body before the signature check
— the only parse is the adapter's, after the HMAC matched. The controller repeats the 256 KiB check.

This does **not** protect the server from the *cost of receiving* a large body: by the time any Rails code runs, Puma
has already read the whole body. The site-wide `client_max_body_size` is large (uploads), so the reverse proxy
must refuse oversized webhook bodies itself:

- `client_max_body_size 256k;` (or stricter) in the `/webhooks/` location (§5.1 example). Nginx then answers 413
  without forwarding the request to Rails.
- Keep request buffering on (Nginx default, `proxy_request_buffering on`), so Rails receives a complete body with a
  `Content-Length`; the application answers 411 to a POST without one.

### 5.3 Real client IP and rate limits

The webhook limits are per client address, in separate buckets: GET handshake 30 per hour, POST notifications 600
per minute. The client address is resolved as follows:

- Rails trusts only loopback and private addresses as proxies (its default `ActionDispatch::RemoteIp` list; the
  application does not widen it). Thruster (loopback) and the Docker gateway (private) are therefore trusted, and
  `request.remote_ip` is the right-most `X-Forwarded-For` entry that is not a trusted proxy — the address Nginx saw.
  Entries a client writes into its own `X-Forwarded-For` end up to the left of it and are ignored.
- The webhook additionally ignores forwarded headers when the connection did not come from a trusted proxy, so a
  client reaching Rails directly can neither choose nor rotate its rate-limit bucket.
- Contradicting `Client-IP` / `X-Forwarded-For` headers are refused by Rails before the controller (an error
  response, nothing recorded) — on every path, not only this one.

Deployment requirements (cannot be established from the repository; verify on the server):

1. Nginx sets `X-Forwarded-For $proxy_add_x_forwarded_for` for `/webhooks/` (as `config/nginx/workpulse.conf` does
   for `location /`).
2. The web container is published on `127.0.0.1` only (as in `docker-compose.yml`), so Rails is reachable only
   through Nginx.
3. Thruster runs **without** TLS (it then forwards and appends `X-Forwarded-For`).
4. If anything sits **in front of** Nginx (CDN, load balancer), Nginx's `$remote_addr` is that hop, and every
   request would share its few addresses — and therefore its rate-limit buckets. In that case Nginx must restore the
   real client address with the `realip` module (`set_real_ip_from` limited to that provider's published ranges,
   `real_ip_header` as documented by the provider). Never trust `X-Forwarded-For` from arbitrary sources.
5. Check: after deployment, request the handshake with a wrong token from a known external address, plus a forged
   header (`X-Forwarded-For: 198.51.100.1`). The Rails log line `Started GET "/webhooks/meta/whatsapp?…" for <ip>`
   must show the known external address — not `198.51.100.1`, not a loopback, Docker or CDN address.

## 6. Verification after deployment

0. **Before entering the callback URL in Meta**, verify §5 on the server: §5.1 (send a handshake with a dummy
   token and confirm that neither the Nginx access log nor the Thruster/container log contains the query string),
   §5.2 (a 300 KiB POST is answered 413 by Nginx and never appears in the Rails log) and §5.3 step 5. Record the
   result with the deployment approval. Until all three pass, the webhook is code-ready but not deployment-ready.
1. GET handshake from Meta's dashboard succeeds (Meta shows the callback as verified).
2. Subscribe the app to the WhatsApp Business Account `messages` field.
3. Send one test message to an internal number; confirm `messaging_delivery_events` rows for `sent` / `delivered`
   with provider `meta_whatsapp`, and that the log shows only outcome counts.
4. Only then may the integration be described as live.
