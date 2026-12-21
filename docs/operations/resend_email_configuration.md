# Resend email delivery (production): configuration and activation checklist

**Status:** merged (PR #285); readiness guards added 2026-12-21 (DEPLOY.md §6b). **Not active.** Approved 2026-12-19
for production only; development and test keep the fake adapter and never send real email.
**Provider:** Resend, SMTP. **Domain:** `3asb.com` (verified in Resend). **Sender:** `3asb <no-reply@3asb.com>`
(`MailDelivery::DEFAULT_SENDER` in `lib/mail_delivery/sender.rb`, the one source of the sender; changed from
`3asb Authentication <…>` on 2026-12-19).

## 1. How it fits

One email path exists: `Messaging::Adapters::Email` → Action Mailer (`Messaging::Mailer`), synchronous, mail log
silenced. Resend only supplies Action Mailer's SMTP settings in production. No new gem, adapter, table or migration.

| Piece | File | Behaviour |
|---|---|---|
| SMTP settings | `lib/mail_delivery/resend_smtp.rb`, `config/environments/production.rb` | only when `RESEND_API_KEY` is set: SMTP to Resend, `raise_delivery_errors = true`. Without it the email adapter is not configured (`delivery_configured?` false): never live, deliveries skipped as `channel_unconfigured`, ActionMailer's localhost:25 default never used |
| Container variables | `docker-compose.yml` | references only (`${RESEND_API_KEY:-}` …); values live in the server's `.env` |
| Email channel | `config/messaging.yml` `production` | adapter `email`, sender from `RESEND_FROM_EMAIL`, **`enabled: false`, `live: false`** |
| Error classification | `app/services/messaging/adapters/email.rb` | a rejected key (`Net::SMTPAuthenticationError`) is a permanent provider failure: counts towards the circuit breaker, never retried with a fresh code |
| Operator check | `lib/tasks/messaging.rake`, `app/services/messaging/smoke_test.rb` | `messaging:smoke_test_email` (§5) |

Keeping the channel `enabled: false` as well as `live: false` means nothing in the application can send email in
production until both are switched on: OTP flows need a live channel, and the few notices that call
`Messaging.deliver` directly are skipped while the channel is disabled.

## 2. Production environment variables (server `.env` only)

| Variable | Value | Secret |
|---|---|---|
| `RESEND_API_KEY` | Resend API key with **Sending access** restricted to `3asb.com` | **yes** — never in Git, logs, tickets or chat |
| `RESEND_SMTP_USERNAME` | `resend` (default) | no |
| `RESEND_SMTP_ADDRESS` | `smtp.resend.com` (default) | no |
| `RESEND_SMTP_PORT` | `587` (STARTTLS, default); `465` implicit TLS; `2587` / `2465` alternatives | no |
| `RESEND_FROM_EMAIL` | optional override — leave unset to send as `3asb <no-reply@3asb.com>`; if set, quote it; must be an address at `3asb.com` (production refuses to boot otherwise) | no |

With the key set, a port outside the list stops the application at boot with a message naming the variable
(never a value); an unset `RESEND_FROM_EMAIL` means the default sender. Without the key, none of this applies.

## 3. Prerequisites

1. **Domain:** `3asb.com` verified in Resend; keep the DKIM TXT (`resend._domainkey`) and the SPF MX + TXT records on
   the `send` subdomain exactly as Resend lists them. Add DMARC (`_dmarc.3asb.com`, start with `p=none`) if absent.
2. **Outbound port:** the server's provider commonly blocks outbound 25 and 465 by default; use 587. Check from the
   server first: `nc -vz smtp.resend.com 587`.
3. **Production blockers for email sign-in (separate from Resend, not part of this change):**
   * Active Record encryption keys are not configured (the credentials hold only `messaging` and `secret_key_base`).
     They must be generated (`bin/rails db:encryption:init`) and added to production credentials under a separate
     approval; email one-time codes cannot be stored without them.
   * The production database is behind on migrations (incident of 2026-12-17) and also needs
     `20261219100000_allow_sign_in_verification_purpose`; each under its own approval.
   * Email sign-in itself stays off (`config/authentication.yml`) until separately approved.
4. **Wording:** done 2026-12-19 — the one-time-code email (subject and body, English and Arabic) uses the brand
   3asb / عصب (`config/locales/messaging.*.yml`, `verification_code.email`). The SMS / WhatsApp texts and the other
   email notices (activation invite, registration approved, contact changed) still say Work Pulse / نبض العمل.

## 4. Configure (operator, on the server — requires owner approval)

1. Add the variables to `/root/Workpulse/.env` and keep it `chmod 600` (DEPLOY.md §4b).
2. Recreate the web container so the variables are read: `docker compose up -d --no-deps --force-recreate web` (a `restart` keeps the old environment; DEPLOY.md §6).
3. The channel is still disabled and not live: nothing is sent yet.

## 5. Smoke test (operator only, before any activation)

```bash
docker compose exec web ./bin/rails "messaging:smoke_test_email[operator-inbox@example.com]" CONFIRM=yes
```

* Requires shell access to the server (no web, API or job entry point) and `CONFIRM=yes`.
* Sends **one fixed message**: subject `3asb email delivery test (ref XXXXXXXX)`, a body with no code, no account
  data and no caller-supplied text. One recipient per run.
* Works while the channel is disabled / not live; writes no database row; does not touch the circuit breaker.
* Prints only `accepted …(reference …)`, `failed: <error class>` or `refused: <reason>` — never the recipient, the
  content, the key or the SMTP reply. Action Mailer's logger is held at WARN during the send.
* Refuses an invalid recipient, a missing sender, and SMTP without `RESEND_API_KEY` (so it can never fall back to
  another mail server).

Record three separate facts — they are not the same thing:

1. **SMTP accepted** — the task printed `accepted` (Resend took the message).
2. **Delivered** — the Resend dashboard shows the message (find it by the reference in the subject) as delivered.
3. **In the inbox** — the operator sees it in the inbox (not spam), from `3asb <no-reply@3asb.com>`,
   with SPF and DKIM passing in the message headers.

Failure check: run once with a deliberately wrong key — expect `failed: rejected:Net::SMTPAuthenticationError` and
nothing sensitive in `docker compose logs web`.

Note: the shell history keeps the recipient address typed in the command; use an operator mailbox.

## 6. Activation (NOT approved — a separate owner decision)

Only after §5 succeeded and the §3 blockers are resolved: set the production email channel `enabled: true` and
`live: true` in `config/messaging.yml` through a reviewed change, deploy, then decide separately on email sign-in.

## 7. Rollback

Before activation: remove `RESEND_API_KEY` from the server `.env` and recreate the web container; the email adapter is then unconfigured and
the channel stays off. After activation the boot guard refuses to start without the key: revert the activation change instead (DEPLOY.md §6b). No data or schema is involved.

## 8. Log safety

`Messaging::Adapters::Email` holds Action Mailer's logger at WARN for every send (2026-12-19; previously INFO). Action
Mailer writes the whole mail at DEBUG and a "Failed delivery … error_message=…" line, quoting the SMTP server's reply,
at INFO. Rails 8.1 emits that delivery event only when the logger is at DEBUG, so INFO already hid it; WARN keeps the
recipient, the content (codes) and the SMTP reply out of the log even if that gating changes.
`spec/services/messaging/email_log_safety_spec.rb` checks every log (application, Active Record, Active Job, Action
Mailer, all at DEBUG) for the recipient, the code, the content, the SMTP reply and a credential, on success, on an
SMTP failure through Action Mailer's real delivery path, and for an email one-time code end to end. With the silencing
removed, all of its examples fail.

## 9. Development (real email, opt-in; owner request 2026-12-19)

Development stays on the fake adapter unless the developer opts in explicitly. Test and production are unaffected.

* File (Git-ignored by `/.env*`, loaded by `dotenv-rails` 3.2.0 in development only, first in its list):
  `.env.development.local` in the root of the checkout that runs the development server
  ```
  DEVELOPMENT_EMAIL_DELIVERY=resend
  RESEND_API_KEY=<the "3asb Development Mail" key — never in Git, chat or logs>
  # optional override; leave unset for the default 3asb <no-reply@3asb.com>
  ```
* `DEVELOPMENT_EMAIL_DELIVERY=resend` selects Resend SMTP (`smtp.resend.com:587`, STARTTLS, user `resend`) through
  `lib/mail_delivery/development_delivery.rb` → `MailDelivery::ResendSmtp`, the real email adapter, a live email
  channel and the email sign-in switch. Without a key the boot stops with a message naming the variable; any value
  other than blank or `resend` stops it too.
* Email one-time codes additionally need Active Record encryption keys in development and a database that has
  migration `20261219100000` — both separate decisions (they are not part of this switch).
* Smoke test: `CONFIRM=yes bin/rails "messaging:smoke_test_email[<your inbox>]"` from the worktree.

## 10. Sender avatar in Gmail (BIMI) — findings 2026-12-19, nothing changed

The logo inside the email body never becomes the Gmail sender avatar. Gmail shows a brand logo next to a message only
through **BIMI**, and only with a certificate.

**DNS today** (read over DNS-over-HTTPS from Google Public DNS; plain DNS from the development network returned
unreliable answers):

| Record | Value | BIMI |
|---|---|---|
| `_dmarc.3asb.com` | `v=DMARC1; p=quarantine; adkim=r; aspf=r; rua=mailto:dmarc_rua@onsecureserver.net` | meets the policy requirement (`quarantine` or `reject`, applied to 100% by default, no `sp=none`) |
| `resend._domainkey.3asb.com` | DKIM key present | aligned DKIM (`d=3asb.com`) lets DMARC pass |
| `send.3asb.com` | MX + `v=spf1 include:_spf.forge.rmta.net ~all` | SPF for Resend's return path (relaxed alignment) |
| `default._bimi.3asb.com` | none | **missing** |

**Logo:** the logo system is a v1.0 *release candidate* (3asb-web `docs/brand/identity/logo-v1/`, 2026-12-15) and is
**not approved**; its Arabic reading is not yet validated. The natural BIMI candidate is the app icon
(`svg/app-icon.svg`: ink square tile, saffron mark, 652 bytes, vector only, square viewBox, `<title>`, no scripts or
external references). For BIMI it still needs the SVG Tiny Portable/Secure profile (`version="1.2"
baseProfile="tiny-ps"`) and a full-square solid background (it has rounded, transparent corners; mail apps crop the
image themselves). That is a format conversion of the approved asset, to be done only after the logo is approved.

**Certificate:** Gmail displays a BIMI logo only with a mark certificate — a **Verified Mark Certificate** (needs the
logo as a registered trademark) or a **Common Mark Certificate** (needs evidence the logo has been publicly used for at
least 12 months). Neither is possible yet: no trademark search or registration exists, and the logo is new and
unapproved. Check the certificate authorities' current rules before buying.

**Remaining steps (each needs owner approval; none taken):** approve the logo → produce the Tiny PS square SVG →
trademark registration (VMC) or 12 months of public use (CMC) → buy the certificate → host the SVG and the certificate
PEM over HTTPS → publish `default._bimi.3asb.com TXT "v=BIMI1; l=<svg url>; a=<pem url>"`. Keep DMARC at
`quarantine`/`reject` throughout.
