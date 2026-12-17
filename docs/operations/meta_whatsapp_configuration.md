# Meta WhatsApp Cloud API: configuration checklist (not yet approved)

Status (2026-12-17): the webhook and a **disabled** sending adapter are in the code (owner decisions D1–D5;
design: [`docs/architecture/otp_channel_fallback.md`](../architecture/otp_channel_fallback.md) §6). Nothing below has
been done. **Each step needs its own owner approval.** The integration is not live until a real, signed Meta
callback has been received and verified on the deployed server.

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
      api_version:            # e.g. "v27.0" — to be approved
      templates:
        verification_code:
          name:               # the approved AUTHENTICATION template (copy-code button) — to be approved
          language:           # its language code exactly as in Meta's template manager — to be approved
```

The template name and language must come from a template Meta has **approved**; they are not to be guessed. The
adapter sends the code as the template's body parameter and as the copy-code URL-button parameter, so the template
must be an authentication template with a copy-code button.

## 4. Selecting the adapter (separate approval, after a smoke test)

`config/messaging.yml` `channels.whatsapp`: `adapter: meta_whatsapp`, `enabled: true`, `allowed_countries: [...]`,
and `live: true` only after a successful delivery smoke test to an internal number. OTP flows stay off until enabled
separately.

## 5. Logging notes

- The application log shows `[FILTERED]` for every webhook parameter and query value, and one outcome-count line
  per notification.
- **Nginx access logs record the GET query string**, including `hub.verify_token`, during the handshake. Either
  rotate the verify token after subscribing, or exclude the query string for this path in the Nginx log format
  (an Nginx change — separate approval).

## 6. Verification after deployment

1. GET handshake from Meta's dashboard succeeds (Meta shows the callback as verified).
2. Subscribe the app to the WhatsApp Business Account `messages` field.
3. Send one test message to an internal number; confirm `messaging_delivery_events` rows for `sent` / `delivered`
   with provider `meta_whatsapp`, and that the log shows only outcome counts.
4. Only then may the integration be described as live.
