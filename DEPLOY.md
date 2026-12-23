# WorkPulse — Production Deployment Guide (Hetzner VPS / Ubuntu)

This guide walks you through deploying WorkPulse on a fresh Ubuntu 22.04/24.04 Hetzner VPS
using Docker Compose. The stack is: **Puma + Thruster (Rails 8) · PostgreSQL 16 · Docker Compose**.

> **Production server path:** the Docker Compose project directory on the production server is
> **`/root/Workpulse`**. Every `cd`, `docker compose` and `.env` path in this guide refers to it.
> (`config/deploy.yml` describes a Kamal setup that production does not use.)

---

## 1. Provision the Hetzner VPS

Recommended minimum spec: **CPX21** (3 vCPU, 4 GB RAM, 80 GB SSD).  
Choose **Ubuntu 22.04** or **24.04** as the OS image.

Enable the Hetzner Firewall and open only:
- Port 22 (SSH)
- Port 80 (HTTP — Thruster will redirect to HTTPS)
- Port 443 (HTTPS)

---

## 2. Initial Server Setup

SSH in as root, then run:

```bash
# Create a deploy user
adduser deploy
usermod -aG sudo deploy
# Copy your SSH key to the new user
rsync --archive --chown=deploy:deploy ~/.ssh /home/deploy
```

Switch to the deploy user for all remaining steps:

```bash
su - deploy
```

---

## 3. Install Docker Engine

```bash
# Remove any conflicting packages
for pkg in docker.io docker-doc docker-compose podman-docker containerd runc; do
  sudo apt-get remove -y $pkg 2>/dev/null || true
done

# Add Docker's official GPG key and repo
sudo apt-get update
sudo apt-get install -y ca-certificates curl
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
  -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc

echo "deb [arch=$(dpkg --print-architecture) \
  signed-by=/etc/apt/keyrings/docker.asc] \
  https://download.docker.com/linux/ubuntu \
  $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
  sudo tee /etc/apt/sources.list.d/docker.list > /dev/null

sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io \
  docker-buildx-plugin docker-compose-plugin

# Allow deploy user to run docker without sudo
sudo usermod -aG docker deploy
newgrp docker

# Verify
docker --version
docker compose version
```

---

## 4. Deploy the Application

### 4a. Copy code to the server

Option A — clone from Git:
```bash
git clone https://github.com/your-org/work-pulse.git /root/Workpulse
cd /root/Workpulse
```

Option B — rsync from your local machine (run locally):
```bash
rsync -avz --exclude='.git' --exclude='node_modules' --exclude='tmp' \
  . root@YOUR_SERVER_IP:/root/Workpulse/
```

### 4b. Create the .env file

```bash
cd /root/Workpulse
umask 077                     # new files private to their owner
cp .env.example .env
chmod 600 .env                # REQUIRED: owner read/write only — the file holds secrets
nano .env   # fill in real values — see comments in the file
stat -c '%a %U' .env          # must print: 600 root
```

> **`.env` must be mode `600`.** It holds `RAILS_MASTER_KEY`, database passwords and API keys (`RESEND_API_KEY`).
> Check it after every edit; an editor or copy can reset the mode. Never print it (`cat .env`, `docker compose config`
> both show the secrets) — list variable names only: `grep -oE '^[A-Z0-9_]+=' .env`.

Required values to set:

| Variable | How to get it |
|---|---|
| `POSTGRES_PASSWORD` | Choose a strong random password |
| `DATABASE_URL` | `postgresql://work_pulse:<POSTGRES_PASSWORD>@db/work_pulse_production` |
| `RAILS_MASTER_KEY` | Copy the content of `config/master.key` from your development machine |
| `APP_HOST` | The backend host name (Production: `workpulse.info`), used for the links in emails (activation, registration). It is **not** the 3asb web origin: phone sign-in trusts `https://3asb.com` from `config/phone_sign_in.yml` (see `docs/operations/canonical_origin_3asb.md`) |

> **Never commit `.env` to Git.** It is already listed in `.gitignore`.

Optional — email through Resend (`RESEND_API_KEY`, `RESEND_SMTP_USERNAME`, `RESEND_SMTP_ADDRESS`,
`RESEND_SMTP_PORT`, `RESEND_FROM_EMAIL`): see `docs/operations/resend_email_configuration.md` and
[§6b Production email readiness](#6b-production-email-readiness-configuration--smoke-test--activation). Setting
them configures SMTP only; the email channel stays off until it is approved and smoke-tested there.

Optional — Google Sign-In (`GOOGLE_SIGN_IN_CLIENT_IDS`): see
[§6c Production Google Sign-In](#6c-production-google-sign-in). Unset, Google Sign-In stays off.

> `.env.example` is not in the repository (the `/.env*` ignore rule excludes it); the tables in this guide and the
> linked documents are the list of variables.

Generate a strong random password:
```bash
openssl rand -hex 32
```

### 4c. Build and start the containers

```bash
cd /root/Workpulse

# Build the Rails image
docker compose build

# Start PostgreSQL first and wait until it is healthy
docker compose up -d db

# Create the database and load the schema — an explicit, separate step
# (containers never change the schema on start; owner decision M4)
docker compose run --rm web ./bin/migrate

# Start Rails
docker compose up -d

# Confirm both containers are running
docker compose ps

# Watch logs
docker compose logs -f web
```

`bin/migrate` lists the pending migrations, asks you to type `migrate`, then runs `rails db:prepare`, which:
1. Creates the PostgreSQL database
2. Loads the schema (all tables including solid_cache / solid_queue / solid_cable)
3. Seeds if applicable

Starting a container **never** runs migrations, and a production web server **refuses to boot** while migrations
are pending (`config/initializers/pending_migration_boot_guard.rb`), so code never runs against an older schema.

---

## 5. Configure a Reverse Proxy with SSL (Nginx + Certbot)

Thruster handles basic HTTP compression and X-Sendfile, but for production you
should terminate SSL at Nginx and proxy to Docker.

```bash
sudo apt-get install -y nginx certbot python3-certbot-nginx
```

Create `/etc/nginx/sites-available/work_pulse`:
```nginx
server {
    listen 80;
    server_name workpulse.example.com;

    location /up {
        proxy_pass http://127.0.0.1:80;
        proxy_set_header Host $host;
    }

    location / {
        return 301 https://$host$request_uri;
    }
}

server {
    listen 443 ssl;
    server_name workpulse.example.com;

    ssl_certificate     /etc/letsencrypt/live/workpulse.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/workpulse.example.com/privkey.pem;
    include             /etc/letsencrypt/options-ssl-nginx.conf;
    ssl_dhparam         /etc/letsencrypt/ssl-dhparams.pem;

    client_max_body_size 100M;

    location / {
        proxy_pass         http://127.0.0.1:80;
        proxy_set_header   Host              $host;
        proxy_set_header   X-Real-IP         $remote_addr;
        proxy_set_header   X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header   X-Forwarded-Proto $scheme;
        proxy_read_timeout 60s;
    }
}
```

```bash
sudo ln -s /etc/nginx/sites-available/work_pulse /etc/nginx/sites-enabled/
sudo nginx -t
sudo systemctl reload nginx

# Obtain a free Let's Encrypt certificate
sudo certbot --nginx -d workpulse.example.com
```

---

## 6. Manage the Application

### View logs
```bash
docker compose logs -f web     # Rails
docker compose logs -f db      # PostgreSQL
```

### Run Rails console
```bash
docker compose exec web ./bin/rails console
```

### Run a one-off task
```bash
docker compose run --rm web ./bin/migrate   # explicit, confirmed (never automatic)
docker compose exec web ./bin/rails runner "User.count"
```

### Connect to PostgreSQL directly
```bash
docker compose exec db psql -U work_pulse -d work_pulse_production
```

### Deploy a new version

```bash
cd /root/Workpulse
git pull                          # or rsync new code
docker compose build web          # rebuild the Rails image

# Only if the release contains migrations — after reviewing their SQL and impact,
# and with explicit owner approval. Additive migrations may run while the old
# version keeps serving; the new version will not boot until they are applied.
docker compose run --rm web ./bin/migrate

docker compose up -d --no-deps web  # zero-ish downtime rolling replace
```

Order of a deploy: **build → (approved) `bin/migrate` → replace web**. If you start the new web container first and
migrations are pending, it exits with "Refusing to start: N pending database migration(s)" — run `bin/migrate`, then
start it again. Replacing the web container also restarts the in-Puma Solid Queue supervisor, which picks up new
`config/recurring.yml` entries.

### Change environment values (`.env`)

Docker Compose reads `.env` when it **creates** a container. `docker compose restart web` restarts the existing
container with the environment it was created with, so it does **not** guarantee new values. Recreate it:

```bash
cd /root/Workpulse
chmod 600 .env && stat -c '%a %U' .env             # still 600 after editing
docker compose up -d --no-deps --force-recreate web  # new container, new environment
```

* Rails credentials (`config/credentials.yml.enc`, e.g. `active_record_encryption.*`) are copied into the image at
  build time: changing them needs a reviewed commit, `git pull`, `docker compose build web` and the recreate above.
* The running image can be older than the checkout (a `git pull` without `build`), and it carries no Git revision.
  Verify the running container, never the checkout, and never by printing values:
  `docker compose exec -T web sh -c 'test -n "$RESEND_API_KEY" && echo set || echo unset'`.

### 6b. Production email readiness (configuration → smoke test → activation)

Email one-time codes and email notices go out only after **three separate, separately approved stages**. Do not
combine them in one deploy. Full provider details: `docs/operations/resend_email_configuration.md`.

**Boot guards.** A production process refuses to start (message names settings only, never values) when:

| Guard | Refuses when |
|---|---|
| `Deployment::EmailReadinessGuard` | the sender (`RESEND_FROM_EMAIL`, or the default `MailDelivery::DEFAULT_SENDER`) is not an address at `3asb.com`; the email channel is `enabled` or `live` in `config/messaging.yml` while `RESEND_API_KEY` is unset or ActionMailer is not using exactly the Resend SMTP settings; email sign-in (`config/authentication.yml` `email_otp`) is on while the email channel is not live |
| `Deployment::EncryptionReadinessGuard` | API tokens, OTP flows or email sign-in are on while the encryption keys are missing (`ACTIVE_RECORD_ENCRYPTION_*` in `.env`, or `active_record_encryption.*` in the credentials); email sign-in also when the keys fail an encrypt/decrypt round trip |

Without a configured Resend transport the email channel is never live and nothing is sent (deliveries are recorded as
skipped, `channel_unconfigured`) — ActionMailer's `localhost:25` default is never used.

**Read-only readiness check** (prints no secret, writes nothing):

```bash
cd /root/Workpulse
docker compose exec -T web sh -c 'test -n "$RESEND_API_KEY" && echo "RESEND_API_KEY set" || echo "RESEND_API_KEY unset"'
docker compose exec -T web ./bin/rails runner '
  ActiveRecord::Base.while_preventing_writes do
    puts "encryption missing:         #{EncryptionReadiness.missing.inspect}"
    puts "encryption verified:        #{EncryptionReadiness.verified?}"
    puts "email transport configured: #{Messaging::Adapters::Email.delivery_configured?}"
    puts "email channel live:         #{Messaging.live?("email")}"
    puts "email sign-in enabled:      #{OrganizationAccess::Identity::SignInMethods.email_otp_enabled?}"
    puts "sender domain allowed:      #{MailDelivery.sender_domain_allowed?}"
  end'
```

**Stage 1 — configuration (no email is sent).** Each item needs its own approval.

1. Encryption keys: generated **on the server** straight into `.env`, never printed, never in Git
   (`ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY`, `ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY`,
   `ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT`; all three or none — `lib/deployment/encryption_env_keys.rb`):

   ```bash
   cd /root/Workpulse && umask 077
   install -m 600 .env ".env.bak-$(date +%Y%m%d%H%M%S)"        # private backup (never cp -p: keeps the old mode)
   if grep -qE '^ACTIVE_RECORD_ENCRYPTION_' .env; then
     echo "encryption keys already present: stop"
   else
     [ -n "$(tail -c1 .env)" ] && echo >> .env                    # end the last line first
     for v in ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT; do
       printf '%s=%s\n' "$v" "$(openssl rand -hex 32)" >> .env
     done
   fi
   chmod 600 .env && grep -oE '^ACTIVE_RECORD_ENCRYPTION_[A-Z_]+=' .env   # names only
   ```

   Fresh values — never the development or test keys. Keep a copy of `.env` in the password manager: losing the keys
   makes the encrypted rows (one-time-code destinations, registration links, API token grace payloads) unreadable.
2. Resend: a dedicated **production** API key with *Sending access* restricted to `3asb.com`, never the development
   key. Add `RESEND_API_KEY` (and only if needed the other `RESEND_*` values) to `/root/Workpulse/.env`, keep the
   file at `600`.
3. Recreate the web container (above) and run the readiness check. Expected: `encryption missing: []`,
   `encryption verified: true`, `email transport configured: true`, `email channel live: false`,
   `email sign-in enabled: false`, `sender domain allowed: true`.

**Stage 2 — smoke test (sends exactly one email, to an operator inbox).**

```bash
docker compose exec web ./bin/rails "messaging:smoke_test_email[<operator inbox>]" CONFIRM=yes
```

Record separately: SMTP accepted (task output), delivered (Resend dashboard, by the reference in the subject), in the
inbox with SPF and DKIM passing. The channel stays off.

**Stage 3 — activation (a reviewed code change, never an `.env` edit).** Set the production email channel
`enabled: true` and `live: true` in `config/messaging.yml`, and `email_otp: true` under `production:` in
`config/authentication.yml`; deploy (build + recreate); run the readiness check (all `true`) and an end-to-end
sign-in with a test account. Enabling the channel also enables the email notices that call `Messaging.deliver`
(activation invite, contact-change notice, registration approved) — review their wording first.

**Rollback.** Revert the activation change and redeploy (build + recreate). Before activation, removing
`RESEND_API_KEY` from `.env` and recreating the container is enough. **After** activation it is not: with the channel
enabled, the boot guard refuses to start the web container without the key (an outage) — revert the activation
change first. To stop sending immediately without a deploy, revoke the key in the Resend dashboard: sends then fail
as rejected, count towards the email channel's circuit breaker and stop once it opens.

```bash
```

### 6c. Production Google Sign-In

Design: `docs/architecture/google_sign_in.md`. Client guide: `docs/api/google-sign-in-integration.md`.

Production has `enabled: true` in `config/google_sign_in.yml`, but **no client id is committed**. Google Sign-In is on
only while `GOOGLE_SIGN_IN_CLIENT_IDS` is set in `/root/Workpulse/.env` (`docker-compose.yml` passes it to the web
container). Without it, every Google endpoint answers `404`. Password login and email sign-in do not depend on it.

* **The variable.** It holds the accepted Google OAuth client ids (the ID token's `aud`), comma-separated. For the 3asb
  web client:

  ```
  GOOGLE_SIGN_IN_CLIENT_IDS=914158317178-hv85hs1q0mu4qkng9o7vsocree2u0fe3.apps.googleusercontent.com
  ```

  A client id is a public identifier (it is also in the web page), not a secret. List only approved clients: every
  listed id is accepted.
* **No Google client secret** exists or is needed. The backend verifies Google's ID tokens itself, with Google's
  public keys (JWKS). It never exchanges authorization codes. Never add a secret to `.env`, the code or a client.
* **Outbound HTTPS** from the web container to `www.googleapis.com` must be allowed. That is where the public signing
  keys come from. While they cannot be fetched, sign-in answers `503` with `Retry-After: 30` and signs nobody in.
* **Scope.** Only `POST /api/v1/auth/google/session`, the browser cookie session, becomes usable for sign-in. The nonce
  endpoint and the signed-in `/api/v1/me/external_identities` endpoints work too.
  `POST /api/v1/auth/google/tokens` keeps answering `404` while API tokens are disabled. The switch is global, not
  per client: what limits it to the 3asb web app is that only that client's id is listed.

**Activation** (after the code is deployed; each step needs approval):

```bash
cd /root/Workpulse
install -m 600 .env ".env.bak-$(date +%Y%m%d%H%M%S)"     # private backup
grep -c '^GOOGLE_SIGN_IN_CLIENT_IDS=' .env               # must print 0; if not, edit that line instead
[ -n "$(tail -c1 .env)" ] && echo >> .env                 # end the last line first
echo 'GOOGLE_SIGN_IN_CLIENT_IDS=914158317178-hv85hs1q0mu4qkng9o7vsocree2u0fe3.apps.googleusercontent.com' >> .env
chmod 600 .env && stat -c '%a %U' .env                    # 600 root
docker compose up -d --no-deps --force-recreate web       # REQUIRED: see below
```

**Restart required.** The web process reads the variable from its container environment, and Compose fixes that
environment when it creates the container. After any change to `GOOGLE_SIGN_IN_CLIENT_IDS`, recreate the web
container as above. `docker compose restart web` keeps the old environment and is **not** enough.

**Readiness check** (prints no secret and no `.env` value, writes nothing; the key check makes one HTTPS request to
Google):

```bash
cd /root/Workpulse
docker compose exec -T web sh -c 'test -n "$GOOGLE_SIGN_IN_CLIENT_IDS" && echo "GOOGLE_SIGN_IN_CLIENT_IDS set" || echo "GOOGLE_SIGN_IN_CLIENT_IDS unset"'
docker compose exec -T web ./bin/rails runner '
  google = OrganizationAccess::Identity::Google
  ActiveRecord::Base.while_preventing_writes do
    puts "google sign-in enabled:   #{google.enabled?}"
    puts "client ids configured:    #{google.client_ids.size}"
    puts "3asb web client accepted: #{google.client_ids.include?("914158317178-hv85hs1q0mu4qkng9o7vsocree2u0fe3.apps.googleusercontent.com")}"
    keys = begin
      google::KeySet.new.current_keys
      "reachable"
    rescue google::Unavailable
      "UNREACHABLE"
    end
    puts "google signing keys:      #{keys}"
  end'
```

Expected: `set`, `true`, `1`, `true`, `reachable`. Then sign in at `https://3asb.com` with a test account whose
email is a Google address. Its first sign-in links automatically under the existing rules
(`docs/architecture/authentication_modernization.md` §6).

**Rollback** (no code change): remove the `GOOGLE_SIGN_IN_CLIENT_IDS` line from `.env`, keep it at `600`, recreate
the web container. The endpoints answer `404` again. Existing links are kept, and become usable again when the
variable is restored. Sessions already open stay open until logout or expiry, like a password session.

---

## 7. Automatic Container Restart

`restart: unless-stopped` is set in docker-compose.yml, so containers start
automatically after a server reboot. Verify with:

```bash
sudo reboot
# After reconnecting:
docker compose -f /root/Workpulse/docker-compose.yml ps
```

Optionally register a systemd service for a cleaner lifecycle:

```bash
sudo nano /etc/systemd/system/work_pulse.service
```
```ini
[Unit]
Description=WorkPulse Docker Compose
After=docker.service network-online.target
Requires=docker.service

[Service]
WorkingDirectory=/root/Workpulse
ExecStart=/usr/bin/docker compose up
ExecStop=/usr/bin/docker compose down
Restart=always
User=deploy

[Install]
WantedBy=multi-user.target
```
```bash
sudo systemctl daemon-reload
sudo systemctl enable --now work_pulse
```

---

## 8. Database Backups

Schedule a daily PostgreSQL dump:

```bash
# Create a backup script
cat > /home/deploy/backup_db.sh << 'EOF'
#!/bin/bash
BACKUP_DIR=/home/deploy/backups
mkdir -p "$BACKUP_DIR"
FILENAME="$BACKUP_DIR/work_pulse_$(date +%Y%m%d_%H%M%S).dump"
docker compose -f /root/Workpulse/docker-compose.yml exec -T db \
  pg_dump -U work_pulse -Fc work_pulse_production > "$FILENAME"
# Keep only the last 7 days
find "$BACKUP_DIR" -name "*.dump" -mtime +7 -delete
echo "Backup written to $FILENAME"
EOF

chmod +x /home/deploy/backup_db.sh

# Schedule via cron (runs daily at 2 AM)
(crontab -l 2>/dev/null; echo "0 2 * * * /home/deploy/backup_db.sh >> /home/deploy/backup.log 2>&1") | crontab -
```

Restore from a backup:
```bash
docker compose exec -T db \
  pg_restore -U work_pulse -d work_pulse_production < backup.dump
```

---

## 9. Security Checklist

- [ ] `.env` contains strong, random passwords — never committed to Git
- [ ] `config/master.key` never committed (already in `.gitignore`)
- [ ] Hetzner Firewall limits inbound to ports 22, 80, 443
- [ ] SSH password authentication disabled (`PasswordAuthentication no` in sshd_config)
- [ ] Certbot auto-renew active: `sudo certbot renew --dry-run`
- [ ] `RAILS_MASTER_KEY` set in `.env` (not `RAILS_ENV` — that is baked into the Docker image)
- [ ] Backups tested and stored off-server (e.g. Hetzner Object Storage / S3)
