# ⚡ Weglot-Style Reverse Proxy Infrastructure

> **OpenResty · PowerDNS · dnsdist · Certbot** — Ubuntu 22.04 LTS  
> Full server-side reverse proxy with DNS interception, Lua transforms, and automated TLS.  
> No backend application required.

---

## Table of Contents

1. [Architecture](#architecture)
2. [File Structure](#file-structure)
3. [Prerequisites](#prerequisites)
4. [Quick Deploy](#quick-deploy)
5. [Manual Step-by-Step](#manual-step-by-step)
   - [Step 1 — System Prep](#step-1--system-prep)
   - [Step 2 — PowerDNS](#step-2--powerdns)
   - [Step 3 — dnsdist](#step-3--dnsdist)
   - [Step 4 — OpenResty](#step-4--openresty)
   - [Step 5 — Certbot SSL](#step-5--certbot-ssl)
6. [Domain Registrar Setup](#domain-registrar-setup)
7. [Testing](#testing)
8. [Customising the Lua Transforms](#customising-the-lua-transforms)
9. [Utility Scripts](#utility-scripts)
10. [Troubleshooting](#troubleshooting)

---

## Architecture

```
Browser
  │
  ▼  DNS query: proxy.yourdomain.com
┌──────────────────────────────────────┐
│  dnsdist  :53                        │  Rate-limiting, routing, health-checks
│  → forwards to PowerDNS on :5300    │
└──────────────────┬───────────────────┘
                   │  Authoritative answer: 203.0.113.10
┌──────────────────▼───────────────────┐
│  PowerDNS Authoritative  :5300       │  Zone: yourdomain.com
│  SQLite backend                      │  Returns A record → your IP
└──────────────────────────────────────┘
  │
  ▼  HTTP/S request hits your server IP
┌──────────────────────────────────────┐
│  OpenResty (Nginx + LuaJIT)  :80/443 │
│  ┌──────────────────────────────┐    │
│  │ headers.lua  (rewrite phase) │    │  Inject X-headers, detect lang, rate-limit
│  │ transform.lua (body filter)  │    │  Inject <script>, rewrite URLs
│  └──────────────────────────────┘    │
└──────────────────┬───────────────────┘
                   │  proxy_pass
          ┌────────▼────────┐
          │  Origin Server  │  Your actual website / app
          └─────────────────┘
```

**Why this mirrors Weglot:**

| Weglot component | This stack |
|---|---|
| Edge DNS interception | PowerDNS + dnsdist |
| Traffic routing | dnsdist routing rules |
| Script injection | `transform.lua` body_filter |
| Request enrichment | `headers.lua` rewrite_by_lua |
| SSL termination | Certbot + OpenResty |
| Origin forwarding | `proxy_pass` upstream pool |

---

## File Structure

```
reverse-proxy/
├── install.sh                      ← One-shot installer (run this)
│
├── powerdns/
│   ├── pdns.conf                   ← PowerDNS server config
│   └── setup-zone.sh               ← Creates DNS zone + all records
│
├── dnsdist/
│   └── dnsdist.conf                ← DNS router config (rules, rate-limits)
│
├── openresty/
│   ├── nginx.conf                  ← Main Nginx/OpenResty config
│   ├── conf.d/
│   │   ├── proxy.conf              ← Virtual hosts + SSL + proxy_pass
│   │   └── upstream.conf           ← Origin backend pool
│   └── lua/
│       ├── headers.lua             ← REQUEST transformer (Lua)
│       └── transform.lua           ← RESPONSE body transformer (Lua)
│
├── certbot/
│   ├── setup-ssl.sh                ← Obtains Let's Encrypt certs
│   └── reload-openresty.sh         ← Auto-reload hook post-renewal
│
└── scripts/
    ├── status.sh                   ← Health check dashboard
    ├── test.sh                     ← Full end-to-end test suite
    └── reload.sh                   ← Zero-downtime service reload
```

---

## Prerequisites

- **Ubuntu 22.04 LTS** server (fresh install recommended)
- **Public static IPv4** address — e.g. `203.0.113.10`
- **A real registered domain** — e.g. `yourdomain.com`
- Access to your **domain registrar** to change nameservers
- Ports `22`, `53/udp`, `53/tcp`, `80`, `443` open on your firewall/security group

---

## Quick Deploy

```bash
# 1. Clone / upload this folder to your server
scp -r reverse-proxy/ root@203.0.113.10:~/

# 2. SSH into server
ssh root@203.0.113.10

# 3. Run installer with your values
SERVER_IP=203.0.113.10 \
DOMAIN=yourdomain.com \
ADMIN_EMAIL=admin@yourdomain.com \
ORIGIN_HOST=origin.yourdomain.com \
ORIGIN_PORT=80 \
bash ~/reverse-proxy/install.sh
```

The installer runs all phases automatically. At the end it prints your API keys and saves them to `/etc/reverse-proxy.env`.

> ⚠️ **Before running:** Change nameservers at your registrar first (see [Domain Registrar Setup](#domain-registrar-setup)) and wait for DNS propagation. Certbot needs HTTP-01 challenge to work.

---

## Manual Step-by-Step

Follow this if you prefer to understand and control each phase individually.

---

### Step 1 — System Prep

```bash
# Update
sudo apt update && sudo apt upgrade -y

# Install dependencies
sudo apt install -y curl wget gnupg2 software-properties-common \
  ufw net-tools dnsutils sqlite3 snapd htop git unzip

# Configure UFW firewall
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp   # SSH
sudo ufw allow 53/tcp   # DNS
sudo ufw allow 53/udp   # DNS
sudo ufw allow 80/tcp   # HTTP
sudo ufw allow 443/tcp  # HTTPS
sudo ufw --force enable

# Free port 53 (systemd-resolved occupies it by default)
sudo systemctl stop systemd-resolved
sudo systemctl disable systemd-resolved
sudo rm /etc/resolv.conf
echo -e "nameserver 8.8.8.8\nnameserver 1.1.1.1" | sudo tee /etc/resolv.conf
```

---

### Step 2 — PowerDNS

**Install:**

```bash
sudo install -d -m 0755 /etc/apt/keyrings
sudo curl -fsSL https://repo.powerdns.com/FD380FBB-pub.asc \
  -o /etc/apt/keyrings/pdns.gpg

echo "deb [signed-by=/etc/apt/keyrings/pdns.gpg] \
  https://repo.powerdns.com/ubuntu jammy-auth-48 main" \
  | sudo tee /etc/apt/sources.list.d/pdns.list

sudo apt update
sudo apt install -y pdns-server pdns-backend-sqlite3
```

**Deploy config:**

```bash
# Copy config (replace __PDNS_API_KEY__ with a real random string)
sudo cp powerdns/pdns.conf /etc/powerdns/pdns.conf
sudo sed -i 's/__PDNS_API_KEY__/YOUR_RANDOM_32CHAR_KEY/g' /etc/powerdns/pdns.conf

# Initialize SQLite database
sudo mkdir -p /var/lib/powerdns
sudo sqlite3 /var/lib/powerdns/pdns.sqlite3 \
  < /usr/share/doc/pdns-backend-sqlite3/schema.sqlite3.sql
sudo chown -R pdns:pdns /var/lib/powerdns

# Start
sudo systemctl enable pdns
sudo systemctl start pdns
```

**Create DNS zone:**

```bash
# Creates all records: @, ns1, ns2, www, proxy, mail
sudo bash powerdns/setup-zone.sh yourdomain.com 203.0.113.10 YOUR_RANDOM_32CHAR_KEY

# Verify
dig @127.0.0.1 -p 5300 yourdomain.com A +short
# Expected: 203.0.113.10
```

---

### Step 3 — dnsdist

**Install:**

```bash
sudo curl -fsSL https://repo.powerdns.com/FD380FBB-pub.asc \
  -o /etc/apt/keyrings/dnsdist.gpg

echo "deb [signed-by=/etc/apt/keyrings/dnsdist.gpg] \
  https://repo.powerdns.com/ubuntu jammy-dnsdist-19 main" \
  | sudo tee /etc/apt/sources.list.d/dnsdist.list

sudo apt update
sudo apt install -y dnsdist
```

**Deploy config:**

```bash
# Replace tokens
sudo cp dnsdist/dnsdist.conf /etc/dnsdist/dnsdist.conf
sudo sed -i 's/__DOMAIN__/yourdomain.com/g'        /etc/dnsdist/dnsdist.conf
sudo sed -i 's/__DNSDIST_PASS__/YOUR_PASS_HERE/g'  /etc/dnsdist/dnsdist.conf

# Start
sudo systemctl enable dnsdist
sudo systemctl start dnsdist
```

**Verify:**

```bash
# Test DNS through dnsdist on port 53
dig @127.0.0.1 yourdomain.com A +short
# Expected: 203.0.113.10

# Check backends are healthy
sudo dnsdist -c
> showServers()
# Should show powerdns-primary as UP
> quit()
```

---

### Step 4 — OpenResty

**Install:**

```bash
wget -O - https://openresty.org/package/pub.gpg 2>/dev/null | \
  sudo gpg --dearmor -o /etc/apt/trusted.gpg.d/openresty.gpg

echo "deb http://openresty.org/package/ubuntu $(lsb_release -sc) main" \
  | sudo tee /etc/apt/sources.list.d/openresty.list

sudo apt update
sudo apt install -y openresty
```

**Deploy config:**

```bash
NGINX_DIR="/usr/local/openresty/nginx/conf"

# Create directories
sudo mkdir -p ${NGINX_DIR}/{conf.d,lua,ssl}
sudo mkdir -p /var/log/openresty /var/cache/openresty /var/www/certbot

# Copy all configs and Lua files
sudo cp openresty/nginx.conf            ${NGINX_DIR}/nginx.conf
sudo cp openresty/conf.d/proxy.conf     ${NGINX_DIR}/conf.d/proxy.conf
sudo cp openresty/conf.d/upstream.conf  ${NGINX_DIR}/conf.d/upstream.conf
sudo cp openresty/lua/headers.lua       ${NGINX_DIR}/lua/headers.lua
sudo cp openresty/lua/transform.lua     ${NGINX_DIR}/lua/transform.lua

# Replace tokens
for f in ${NGINX_DIR}/conf.d/proxy.conf ${NGINX_DIR}/conf.d/upstream.conf; do
  sudo sed -i 's/__DOMAIN__/yourdomain.com/g'               "$f"
  sudo sed -i 's/__ORIGIN_HOST__/origin.yourdomain.com/g'   "$f"
  sudo sed -i 's/__ORIGIN_PORT__/80/g'                       "$f"
done

sudo chown -R www-data:www-data /var/log/openresty /var/cache/openresty /var/www/certbot

# Test + start
sudo openresty -t
sudo systemctl enable openresty
sudo systemctl start openresty
```

---

### Step 5 — Certbot SSL

> ⚠️ **DNS must be propagated** before this step. Verify with `dig @8.8.8.8 yourdomain.com A`.

```bash
# Install Certbot
sudo snap install --classic certbot
sudo ln -sf /snap/bin/certbot /usr/bin/certbot

# Obtain certificates
sudo bash certbot/setup-ssl.sh yourdomain.com admin@yourdomain.com

# Install auto-renewal hook
sudo cp certbot/reload-openresty.sh \
  /etc/letsencrypt/renewal-hooks/deploy/reload-openresty.sh
sudo chmod +x /etc/letsencrypt/renewal-hooks/deploy/reload-openresty.sh

# Reload OpenResty with SSL enabled
sudo openresty -t && sudo systemctl reload openresty
```

---

## Domain Registrar Setup

### 1. Create Glue Records (host records)

In your registrar's control panel, add these **glue records** (also called "registered nameservers" or "host records"):

| Hostname | IP Address |
|---|---|
| `ns1.yourdomain.com` | `203.0.113.10` |
| `ns2.yourdomain.com` | `203.0.113.10` |

> For true redundancy, use two different server IPs. For a single-server setup, both can point to the same IP.

### 2. Set Nameservers

Change your domain's nameservers to:

```
ns1.yourdomain.com
ns2.yourdomain.com
```

### 3. Wait for Propagation

DNS propagation takes **10 minutes to 48 hours**. Monitor it:

```bash
# Watch global propagation
watch -n 30 'dig @8.8.8.8 yourdomain.com NS +short'

# Or use https://dnschecker.org
```

### 4. Confirm Your Server is Authoritative

```bash
# Trace the full delegation chain
dig +trace yourdomain.com A

# Should end with your server answering:
# yourdomain.com.  300  IN  A  203.0.113.10
# ;; SERVER: 203.0.113.10#53
```

---

## Testing

### Run the Automated Test Suite

```bash
sudo proxy-test
```

This runs 10 test categories and prints a pass/fail summary.

### Manual Tests

**DNS layer:**

```bash
# Local resolution via dnsdist
dig @127.0.0.1 yourdomain.com A +short        # → 203.0.113.10
dig @127.0.0.1 proxy.yourdomain.com A +short  # → 203.0.113.10

# Public resolution
dig @8.8.8.8 yourdomain.com A +short          # → 203.0.113.10

# Security: ANY should be refused
dig @127.0.0.1 yourdomain.com ANY             # → REFUSED

# Security: external domain should be refused
dig @127.0.0.1 google.com A                   # → REFUSED
```

**HTTP/HTTPS:**

```bash
# HTTP must redirect to HTTPS
curl -I http://yourdomain.com/
# → HTTP/1.1 301 Moved Permanently
# → Location: https://yourdomain.com/

# Health check on proxy subdomain
curl -s https://proxy.yourdomain.com/health
# → {"status":"ok","proxy":"openresty","domain":"proxy.yourdomain.com"}

# Debug info endpoint
curl -s https://proxy.yourdomain.com/proxy-info
# → {"ip":"...","host":"proxy.yourdomain.com","scheme":"https","ua":"..."}
```

**TLS:**

```bash
# Check certificate details
openssl s_client -connect proxy.yourdomain.com:443 -brief 2>/dev/null | head -8

# Check expiry dates
echo | openssl s_client -connect proxy.yourdomain.com:443 2>/dev/null \
  | openssl x509 -noout -dates

# Verify TLS 1.3 works
openssl s_client -connect proxy.yourdomain.com:443 -tls1_3 -brief 2>/dev/null
```

**Lua injection:**

```bash
# Fetch a proxied HTML page and look for injected script
curl -s https://proxy.yourdomain.com/ | grep -A3 "openresty-rp"

# Verify non-HTML is NOT modified
curl -sI https://proxy.yourdomain.com/style.css | grep Content-Type
# → Content-Type: text/css  (no injection)
```

**Security headers:**

```bash
curl -sI https://proxy.yourdomain.com/ | grep -E "X-Frame|X-Content|Referrer|Permissions"
```

**Certbot auto-renewal:**

```bash
sudo certbot renew --dry-run
# → Simulating renewal of an existing certificate...
# → Congratulations, all simulated renewals succeeded.
```

---

## Customising the Lua Transforms

### `headers.lua` — What runs on every REQUEST

| What to change | Where |
|---|---|
| Add/remove forwarded headers | `ngx.req.set_header(...)` section |
| Locale detection logic | Section 3 — regex on Accept-Language |
| GeoIP country detection | Section 4 — uncomment MaxMind block |
| Block specific user agents | Section 5 — `bad_agents` table |
| Adjust per-IP rate limit | Section 6 — `limit` and `window` vars |

### `transform.lua` — What runs on every HTML RESPONSE

| What to change | Where |
|---|---|
| Injected `<script>` tag | `INJECT_SCRIPT` variable at top |
| Injection point (default: `</head>`) | `INJECT_BEFORE` variable |
| URL rewriting | Section B — `string.gsub` origin→proxy |
| Skip large bodies | `MAX_BODY_SIZE` variable (default 1MB) |
| Strip/add response headers | After body transform, before `ngx.arg[1] = body` |

**Example: inject Weglot translation widget**

Edit `INJECT_SCRIPT` in `transform.lua`:

```lua
local INJECT_SCRIPT = [[
<script type="text/javascript" src="https://cdn.weglot.com/weglot.min.js"></script>
<script>
  Weglot.initialize({ api_key: 'YOUR_WEGLOT_KEY' });
</script>
]]
```

After editing, reload without downtime:

```bash
sudo proxy-reload
```

---

## Utility Scripts

After installation, three commands are available system-wide:

| Command | What it does |
|---|---|
| `sudo proxy-status` | Shows service health, DNS test, SSL expiry, port check |
| `sudo proxy-test` | Runs 10-category end-to-end test suite |
| `sudo proxy-reload` | Zero-downtime config reload for all services |

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `dig` hangs or times out | Port 53 not open or dnsdist not running | `sudo systemctl status dnsdist` and check UFW |
| `Address already in use :53` | systemd-resolved still running | `sudo systemctl disable --now systemd-resolved` |
| PowerDNS starts but returns SERVFAIL | Schema not applied to SQLite | Re-run `sqlite3 /var/lib/powerdns/pdns.sqlite3 < schema.sql` |
| OpenResty 502 Bad Gateway | Origin unreachable | `curl http://__ORIGIN_HOST__/` — check upstream.conf IP/port |
| Certbot `Connection refused` on port 80 | OpenResty not running or port blocked | `sudo systemctl start openresty` |
| Certbot `DNS problem` | DNS not propagated yet | Wait + verify: `dig @8.8.8.8 yourdomain.com A` |
| SSL cert not found error in OpenResty | Path mismatch | `sudo certbot certificates` — match path to `ssl_certificate` in proxy.conf |
| Lua `attempt to index nil value` | Shared dict not defined in nginx.conf | Check `lua_shared_dict` blocks in nginx.conf |
| `body_filter_by_lua` not transforming | Response not buffered / not HTML | Check `proxy_buffering on` and Content-Type is `text/html` |
| dnsdist refuses all queries | `SuffixMatchNodeRule` blocking your domain | Check `__DOMAIN__` was replaced correctly in dnsdist.conf |
| External DNS doesn't resolve | Glue records / NS not set at registrar | Re-check registrar NS + glue records, run `dig +trace yourdomain.com` |

---

## Service Management

```bash
# Start all
sudo systemctl start pdns dnsdist openresty

# Stop all
sudo systemctl stop pdns dnsdist openresty

# Reload configs (no downtime) — or just use:
sudo proxy-reload

# View logs live
sudo tail -f /var/log/openresty/access.log
sudo journalctl -u pdns -f
sudo journalctl -u dnsdist -f

# dnsdist interactive console
sudo dnsdist -c
> showServers()
> topQueries(10)
> topClients(5)
> showRules()
> quit()

# PowerDNS zone management
sudo pdnsutil list-zone yourdomain.com
sudo pdnsutil add-record yourdomain.com newhost A 203.0.113.10
sudo pdnsutil rectify-zone yourdomain.com
```

---

## Key File Paths Reference

| Path | Purpose |
|---|---|
| `/etc/powerdns/pdns.conf` | PowerDNS config |
| `/var/lib/powerdns/pdns.sqlite3` | DNS zone database |
| `/etc/dnsdist/dnsdist.conf` | dnsdist routing rules |
| `/usr/local/openresty/nginx/conf/nginx.conf` | OpenResty main config |
| `/usr/local/openresty/nginx/conf/conf.d/proxy.conf` | Virtual hosts |
| `/usr/local/openresty/nginx/conf/conf.d/upstream.conf` | Origin pool |
| `/usr/local/openresty/nginx/conf/lua/headers.lua` | Request transformer |
| `/usr/local/openresty/nginx/conf/lua/transform.lua` | Response transformer |
| `/etc/letsencrypt/live/<domain>/` | TLS certificates |
| `/etc/letsencrypt/renewal-hooks/deploy/` | Post-renewal hooks |
| `/var/log/openresty/access.log` | Proxy request log |
| `/var/log/openresty/error.log` | Proxy error log |
| `/etc/reverse-proxy.env` | Credentials (created by install.sh) |
