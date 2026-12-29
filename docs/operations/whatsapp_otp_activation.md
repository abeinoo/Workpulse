# WhatsApp phone sign-in on https://3asb.com — production activation checklist

> **PAUSED (owner, 2026-12-24).** Do not run any step below until the owner resumes the work. State, blockers and
> resume steps: `docs/architecture/whatsapp_otp_pause_and_resume.md`.

Status: **prepared, not executed** (2026-12-22). Nothing here has been run on
Production. Every step that changes Production (backup restore test, migration,
configuration, credentials, switch, first real message) needs the owner's
explicit approval **for that step**. Run steps in order; stop at the first FAIL.

Related: `docs/operations/meta_whatsapp_configuration.md` (adapter, webhook, proxy
requirements §5), `docs/architecture/phone_otp_sign_in.md` (flow, decisions),
`docs/operations/canonical_origin_3asb.md` (trusted origin, Nginx).

Never print, paste or log: the Meta access token, App Secret, verify token,
`RAILS_MASTER_KEY`, the encryption keys, a one-time code, or a full phone number.
Every command below prints presence, statuses and counts only.

## 0. Blockers found on 2026-12-22 (must be cleared first)

| # | Blocker | Owner of the fix |
|---|---|---|
| B1 | `messaging.meta_whatsapp.phone_number_id` in `config/credentials.yml.enc` is **not** the id of the WhatsApp Business Account's phone number (Graph API: the id is unknown to the token; the account has one other, CONNECTED number). Every send would fail with Meta error 100. | Owner: copy the *Phone number ID* from WhatsApp Manager → API Setup into the credentials (§2). |
| B2 | No app is subscribed to the WhatsApp Business Account's webhooks (`subscribed_apps` is empty): delivery statuses (delivered / failed) never arrive. | Owner in Meta (§4). |
| B3 | `providers.meta_whatsapp.api_version` is blank: the adapter cannot send. | Owner chooses the Graph API version (§5). |
| B4 | R26: the production database role is a superuser and owns the tables, so `otp:phone_sign_in:enable` **and** a per-business override are refused in code. | Owner + operator: run the approved database-roles P0 pack, or decide R26 otherwise. |
| B5 | `config/phone_sign_in.yml` production `trusted_origin` was `https://workpulse.info` (Production keeps it until the next deploy); the SPA is served at `https://3asb.com`, so every phone request would be refused (403). | **Resolved in code:** PR #300 merged 2026-12-23 (`e20d8ccd`, origin `https://3asb.com`); takes effect with the next deploy. |
| B6 | Production is behind `main` by 14 migrations (last read 2026-12-17: `20261203100000`), including M-P1 and M-P2, which have never run on a shared database. | Owner approval for §1 + §3. |
| B7 | Production Active Record encryption keys: not verifiable from the repository (they live only in the server's `.env`). | Operator check in §2. |

Not blockers, but decide before go-live:
- WhatsApp Business Account: business verification `not_verified`, account review `PENDING`, messaging limit `TIER_250` (250 unique recipients per rolling 24 h). Keep `daily_budget` ≤ 200 (§5).
- The approved **Arabic** template has no expiry footer (English prints "Expires in 10 minutes."). Arabic users see no expiry. Adding the footer re-submits the template for review.
- No SMS provider exists: when WhatsApp cannot deliver (number not on WhatsApp, Meta outage), the user gets no code and must resend; nothing falls back to SMS.
- No scheduled database backups exist on the server (DEPLOY.md §8 describes one; it is not installed).

## 1. Database backup and restore verification (before any migration)

On the server, as the deploy user, in the compose directory:

```bash
TS=$(date +%Y%m%d%H%M%S)
install -d -m 700 /root/backups
docker compose exec -T db pg_dump -U work_pulse -Fc work_pulse_production > /root/backups/wp_pre_whatsapp_$TS.dump
chmod 600 /root/backups/wp_pre_whatsapp_$TS.dump
sha256sum /root/backups/wp_pre_whatsapp_$TS.dump        # record it
docker compose exec -T db pg_restore --list < /root/backups/wp_pre_whatsapp_$TS.dump | wc -l   # > 0
```

Restore test into a throw-away database **on the same server, never over production**:

```bash
docker compose exec -T db createdb -U work_pulse wp_restore_check_$TS
docker compose exec -T db pg_restore -U work_pulse -d wp_restore_check_$TS --no-owner < /root/backups/wp_pre_whatsapp_$TS.dump
for t in users businesses daily_reconciliations schema_migrations; do
  a=$(docker compose exec -T db psql -U work_pulse -d work_pulse_production -tAc "select count(*) from $t")
  b=$(docker compose exec -T db psql -U work_pulse -d wp_restore_check_$TS -tAc "select count(*) from $t")
  echo "$t prod=$a restore=$b"; done          # every pair equal
docker compose exec -T db dropdb -U work_pulse wp_restore_check_$TS
```

PASS when every count pair is equal. Copy the dump off the server (encrypted) before §3.

## 2. Credentials and encryption (presence only)

1. B1: edit the credentials on a trusted machine holding `config/master.key`
   (`bin/rails credentials:edit`), set `messaging.meta_whatsapp.phone_number_id`
   to the account's Phone number ID. Keys that must exist under
   `messaging.meta_whatsapp`: `access_token` (System User token, permanent,
   scopes `whatsapp_business_messaging` + `whatsapp_business_management`),
   `phone_number_id`, `business_account_id`, `app_secret`, `webhook_verify_token`.
   Note: `config/credentials.yml.enc` is shared by every environment and the
   repository is public; the file is encrypted, but anyone with `config/master.key`
   can read these values. The adapter refuses the network outside production.
2. On the server, `.env` must define (values never printed):
   `RAILS_MASTER_KEY`, `ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY`,
   `ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY`, `ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT`.
   ```bash
   for k in RAILS_MASTER_KEY ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT; do
     grep -q "^$k=." .env && echo "$k present" || echo "$k MISSING"; done
   ```
   Generating new encryption keys is DEPLOY.md §6b; never reuse development keys.

## 3. Migrations (separate owner approval)

Pending on Production (as of the last read): `20261206100000`, `20261206110000`
(retires branch manager assignments — data change, review separately),
`20261210100000`–`20261210140000` (messaging, verification, contact trust,
registration, API tokens), `20261211100000`, `20261214100000`, `20261216100000`,
`20261218100000`, `20261219100000`, **M-P1 `20261221100000`** (phone sign-in
generations, switch row, triggers), **M-P2 `20261222100000`** (unbound
challenges). M-P1/M-P2 were rehearsed only on throw-away databases. The web
container refuses to boot with pending migrations (pending-migration boot guard),
so build → migrate → start, during a quiet hour, after §1:

```bash
docker compose run --rm web ./bin/rails db:migrate:status | grep -E '^\s+down'   # review the list
docker compose run --rm web ./bin/migrate                                          # type 'migrate'
docker compose run --rm web ./bin/rails db:migrate:status | grep -cE '^\s+down'   # 0
docker compose run --rm web ./bin/rails otp:phone_sign_in:status                  # switch row present, OFF
```

Rollback: do not run `db:rollback` on M-P1/M-P2 once phone challenges or
sessions exist; restore the §1 dump instead (data written after it is lost).

## 4. Meta (owner, in Meta Business Manager / App Dashboard)

1. App Dashboard → WhatsApp → Configuration → Webhook: callback URL
   `https://workpulse.info/webhooks/meta/whatsapp` (Rails host; the 3asb.com
   Nginx forwards only `/api`), verify token = credentials `webhook_verify_token`.
   Before saving, verify `meta_whatsapp_configuration.md` §5 (query string not
   logged, body limit, real IP) — step 0 there.
2. Webhook fields: subscribe **messages** (statuses arrive in it).
3. Subscribe the app to the WhatsApp Business Account (B2) — WhatsApp Manager
   or `POST /<WABA_ID>/subscribed_apps` with the System User token.
4. Check: templates `workpulse_login_otp` (`en`) and `workpulse_ar_login_otp` (`ar`) APPROVED
   (category AUTHENTICATION, copy-code button); optional Arabic expiry footer.
5. Check: phone number CONNECTED, quality GREEN/UNKNOWN, display name approved;
   payment method attached to the WhatsApp Business Account (authentication
   messages are charged); business verification submitted (raises the 250 limit).

## 5. Production configuration (one reviewed activation PR + image rebuild)

`config/messaging.yml`, `production:` block — keys (values are owner decisions):

```yaml
production:
  providers:
    meta_whatsapp:
      api_version: "<owner-approved Graph API version, vNN.0>"
  channels:
    whatsapp:
      adapter: meta_whatsapp
      enabled: true
      live: false            # true only after the §6 smoke test passed
      daily_budget: 200      # ≤ Meta messaging limit (TIER_250)
      allowed_countries: [EG]   # owner decision
    sms:
      allowed_countries: [EG]   # must equal whatsapp's (M-1); sms stays enabled: false, live: false
```

`config/phone_sign_in.yml` production `trusted_origin: https://3asb.com` (PR #300).
`spec/architecture/messaging_boundary_spec.rb` pins whatsapp `enabled`/`live`
false in production: the activation PR updates it deliberately.
Unchanged and required: `config/otp.yml` captcha / IP limits; email and Google settings.

After deploying the image (whatsapp enabled, live false):

```bash
docker compose exec web ./bin/rails messaging:whatsapp:readiness REMOTE=yes   # read-only GETs to Meta
docker compose exec web ./bin/rails otp:phone_sign_in:status
docker compose exec web ./bin/rails messaging:status
```

Expected before the smoke test: every line PASS except `channel whatsapp live
flag` / `live (effective)` (FAIL until §6), `channel sms (fallback)` (WARN) and
any template-expiry WARN. Any other FAIL stops the activation.

## 6. Controlled real-message test (owner approval, operator's own phone)

1. Smoke test — one template message, random code valid for nothing, no DB row:
   ```bash
   docker compose exec -e CONFIRM=yes web ./bin/rails "messaging:smoke_test_whatsapp[+<operator E.164>,ar]"
   ```
   PASS: "accepted by Meta (message id wamid…)", the message arrives on the
   operator's phone, and `docker compose logs web | grep meta_whatsapp_webhook`
   shows `outcome=ok … unknown=1` within a minute (proves webhook + signature).
2. Set `live: true` for whatsapp (activation PR, rebuild); readiness: READY.
3. Enable phone sign-in for ONE test business only (requires B4 cleared). Since
   owner decision D4 (2026-12-24) the global switch is the master: an override ON
   alone never enables anything while it is OFF. So first keep every OTHER
   business out — `bin/rails "otp:flow[<business_id>,phone_sign_in,off,<owner_user_id>]"`
   for each — then `OPERATOR=… REASON=… bin/rails otp:phone_sign_in:enable`.
   `bin/rails otp:phone_sign_in:status` lists the businesses kept out; check it
   before and after. Each step needs its own owner approval.
4. On https://3asb.com, with a test account of that business whose number is
   the operator's: enter the number, receive the WhatsApp code, enter it, land
   in the app. Then: wrong code → `otp.invalid`; reused code → `otp.invalid`;
   sign-out ends only the phone session; WorkPulse HTML pages stay signed out.
5. `bin/rails messaging:status` — whatsapp breaker closed, today's attempts as expected.

## 7. Rollback (any time, in this order)

1. Stop new codes everywhere: `OPERATOR=… REASON=… bin/rails otp:phone_sign_in:disable`
   (the emergency stop since D4: ends every phone session, overrides included; the
   endpoints answer 404; 3asb falls back to password sign-in). For one business
   only: `bin/rails "otp:flow[<business_id>,phone_sign_in,off,<owner_user_id>]"`
   (`default` would follow the global switch, i.e. stay ON while it is ON).
2. If Meta misbehaves: set whatsapp `enabled: false` (rebuild) — or let the
   circuit breaker hold it (`messaging:status`; `messaging:reset[whatsapp]` reopens).
3. Remove the callback URL in Meta only if the webhook itself misbehaves.
4. Schema: restore the §1 dump only if a migration failed; never hand-edit
   the switch or generation tables (triggers enforce them).
