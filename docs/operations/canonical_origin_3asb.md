# Canonical web origin `https://3asb.com` — operator note

**Status:** owner-approved 2026-12-22 (specification `docs/architecture/phone_otp_sign_in.md` §2.13). The application
change is in the repository. **Nothing on the server has been changed.** The Nginx configuration below is a
**proposal for review**; it must not be applied without the owner's approval.

## 1. What is decided

| Name | Role |
|---|---|
| `https://3asb.com` | **Canonical** origin of the 3asb web app. The only origin Work Pulse trusts for the phone sign-in cookie (`config/phone_sign_in.yml`, exact match) |
| `https://www.3asb.com`, `http://3asb.com`, `http://www.3asb.com` | Redirect (`301`) to `https://3asb.com` with the same path and query. Never trusted |
| `https://workpulse.info` | Backend host (`APP_HOST`): Rails HTML and admin pages, the links in emails. Not trusted for phone sign-in |

## 2. Why

Browsers on the 3asb web app send `Origin: https://3asb.com`. Work Pulse used to trust only `https://workpulse.info`
(and only while `APP_HOST` matched it), so every phone sign-in from the real web app would have been refused with `403`
(found by the production readiness audit of 2026-12-22). Email and Google sign-in were unaffected: they do not use
the phone origin check.

## 3. Responsibilities

| Part | Responsibility |
|---|---|
| Work Pulse | One trusted origin, compared byte for byte; never from `Host` or `X-Forwarded-*`; a production value that is not a plain `https` origin keeps phone sign-in off (reported at boot). `APP_HOST` only for backend links |
| 3asb web | Calls `/api` on its own origin (`window.location.origin`); never sets `Origin`; never names a backend host |
| Host Nginx (operator) | Serves the SPA; passes `/api/` to Work Pulse **without** setting, rewriting or removing `Origin`, `Sec-Fetch-*` or `Set-Cookie`; redirects `www` and HTTP to `https://3asb.com` |

## 4. Environment

| Setting | Value | Change? |
|---|---|---|
| `APP_HOST` (server `.env`, compose) | `workpulse.info` | **No change** |
| `config/phone_sign_in.yml` production `trusted_origin` | `https://3asb.com` | In the image (code); no environment variable |
| `PHONE_SIGN_IN_ORIGIN` | development and test only | Not used in production |

## 5. Proposed Nginx configuration (NOT APPLIED)

The current 3asb.com server block lives only on the host (`/etc/nginx/sites-enabled/`, managed with Certbot); it is not in
either repository. Compare first (`nginx -T`), keep any security headers it already sets, and change only what is
needed. Paths below follow `deploy-3asb.sh` (`/var/www/3asb/current`) and the Work Pulse web container on
`127.0.0.1:3000`. Certificate paths are Certbot's defaults and must match what the host actually has.

```nginx
# HTTP: both names → https://3asb.com (same path and query).
server {
    listen 80;
    listen [::]:80;
    server_name 3asb.com www.3asb.com;
    location /.well-known/acme-challenge/ { root /var/www/letsencrypt; }  # keep whatever Certbot uses today
    location / { return 301 https://3asb.com$request_uri; }
}

# HTTPS www → apex. Needs a certificate that covers www.3asb.com (check V5).
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    http2 on;
    server_name www.3asb.com;
    ssl_certificate     /etc/letsencrypt/live/3asb.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/3asb.com/privkey.pem;
    include /etc/letsencrypt/options-ssl-nginx.conf;
    ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem;
    return 301 https://3asb.com$request_uri;
}

# The canonical origin.
server {
    listen 443 ssl;
    listen [::]:443 ssl;
    http2 on;
    server_name 3asb.com;
    ssl_certificate     /etc/letsencrypt/live/3asb.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/3asb.com/privkey.pem;
    include /etc/letsencrypt/options-ssl-nginx.conf;
    ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem;

    # Keep the security headers the current block sets. If it sets none, these are the minimum:
    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;

    client_max_body_size 100M;

    # Work Pulse API. Origin, Sec-Fetch-*, Cookie and Set-Cookie pass through untouched:
    # no proxy_set_header Origin, no proxy_hide_header, no proxy_cookie_domain / proxy_cookie_path.
    location /api/ {
        proxy_pass         http://127.0.0.1:3000;
        proxy_http_version 1.1;
        proxy_set_header   Host              $host;
        proxy_set_header   X-Real-IP         $remote_addr;
        proxy_set_header   X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header   X-Forwarded-Proto https;
        proxy_read_timeout    60s;
        proxy_connect_timeout 10s;
        proxy_send_timeout    60s;
    }

    # The SPA.
    root /var/www/3asb/current;
    location /assets/ { try_files $uri =404; add_header Cache-Control "public, max-age=31536000, immutable"; }
    location = /index.html { add_header Cache-Control "no-cache"; }
    location / { try_files $uri /index.html; }
}
```

Notes:

- `add_header` inside a `location` replaces the server-level headers for that location; if the current block relies on
  server-level security headers, repeat them in the `/assets/` and `/index.html` locations.
- Work Pulse's `/up` health check stays on `workpulse.info`; nothing else of Rails is served on 3asb.com.
- `workpulse.info` and `www.workpulse.info` stay exactly as they are (owner, 2026-12-23): the earlier `www.workpulse.info`
  → `https://workpulse.info` redirect recommendation (O9) is withdrawn.

## 6. Verification (read-only, after the operator's change)

```sh
curl -sI https://3asb.com/ | head -1                          # 200
curl -sI https://www.3asb.com/x?y=1 | grep -iE '^(HTTP|location)' # 301, location: https://3asb.com/x?y=1
curl -sI http://3asb.com/x | grep -iE '^(HTTP|location)'          # 301, location: https://3asb.com/x
curl -sI http://www.3asb.com/x | grep -iE '^(HTTP|location)'      # 301, location: https://3asb.com/x
curl -s https://3asb.com/api/v1/me                              # JSON 401 with request_id (Work Pulse)
for h in 3asb.com www.3asb.com; do echo | openssl s_client -servername $h -connect $h:443 2>/dev/null \
  | openssl x509 -noout -ext subjectAltName; done                # both names covered
nginx -T 2>/dev/null | grep -nE 'server_name|return 301|proxy_pass|proxy_set_header|proxy_cookie|proxy_hide_header'
```

After Work Pulse `main` is deployed: `bin/rails otp:phone_sign_in:status` prints `trusted web origin: https://3asb.com`.
With phone sign-in off, `POST https://3asb.com/api/v1/auth/phone_otp` still answers `404`.

## 7. Rollback

- **Nginx:** restore the saved previous server block (`cp` before editing), `nginx -t`, `systemctl reload nginx`.
  The redirects are independent of the application.
- **Application:** the trusted origin is part of the image. Going back to `https://workpulse.info` would need a code
  change and an owner decision; it would again refuse every phone request from 3asb.com. Phone sign-in is off, so no
  session depends on the value today. If it is ever changed after activation, existing phone cookies keep working only
  from the new origin (the cookie is bound to the host that set it).
