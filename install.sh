#!/usr/bin/env bash
# =============================================================================
#  install.sh — One-shot installer for the Weglot-style Reverse Proxy Stack
#  Components: OpenResty · PowerDNS · dnsdist · Certbot
#  Tested on: Ubuntu 22.04 LTS
# =============================================================================
set -euo pipefail

# ── CONFIG — edit these before running ───────────────────────────────────────
DOMAIN="${DOMAIN:-yourdomain.com}"
SERVER_IP="${SERVER_IP:-YOUR_SERVER_IP}"
ADMIN_EMAIL="${ADMIN_EMAIL:-admin@yourdomain.com}"
PDNS_API_KEY="${PDNS_API_KEY:-$(openssl rand -hex 16)}"
DNSDIST_PASS="${DNSDIST_PASS:-$(openssl rand -hex 12)}"
ORIGIN_HOST="${ORIGIN_HOST:-origin.${DOMAIN}}"
ORIGIN_PORT="${ORIGIN_PORT:-80}"
# ─────────────────────────────────────────────────────────────────────────────

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERR]${NC}   $*"; exit 1; }

require_root() { [[ $EUID -eq 0 ]] || error "Run as root: sudo bash install.sh"; }
require_vars() {
  [[ "$SERVER_IP" == "YOUR_SERVER_IP" ]] && \
    error "Set SERVER_IP before running:\n  SERVER_IP=1.2.3.4 DOMAIN=yourdomain.com bash install.sh"
}

# ── PHASE 0: Preflight ───────────────────────────────────────────────────────
require_root
require_vars

echo ""
echo "================================================================="
echo "  Reverse Proxy Infrastructure Installer"
echo "  Domain : $DOMAIN"
echo "  IP     : $SERVER_IP"
echo "  Email  : $ADMIN_EMAIL"
echo "================================================================="
echo ""

# ── PHASE 1: System packages ─────────────────────────────────────────────────
info "Updating system packages…"
apt-get update -qq
apt-get install -y -qq \
  curl wget gnupg2 software-properties-common \
  ufw net-tools dnsutils sqlite3 snapd \
  htop git unzip build-essential

success "Base packages installed"

# ── PHASE 2: Firewall ────────────────────────────────────────────────────────
info "Configuring UFW firewall…"
ufw --force reset
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp   comment "SSH"
ufw allow 53/tcp   comment "DNS TCP"
ufw allow 53/udp   comment "DNS UDP"
ufw allow 80/tcp   comment "HTTP"
ufw allow 443/tcp  comment "HTTPS"
ufw --force enable
success "Firewall configured"

# ── PHASE 3: Disable systemd-resolved (frees port 53) ───────────────────────
info "Freeing port 53 from systemd-resolved…"
systemctl stop systemd-resolved 2>/dev/null || true
systemctl disable systemd-resolved 2>/dev/null || true
rm -f /etc/resolv.conf
echo "nameserver 8.8.8.8" > /etc/resolv.conf
echo "nameserver 1.1.1.1" >> /etc/resolv.conf
success "Port 53 freed"

# ── PHASE 4: PowerDNS ────────────────────────────────────────────────────────
info "Installing PowerDNS Authoritative Server…"

install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://repo.powerdns.com/FD380FBB-pub.asc \
  -o /etc/apt/keyrings/pdns.gpg

cat > /etc/apt/sources.list.d/pdns.list <<EOF
deb [signed-by=/etc/apt/keyrings/pdns.gpg] https://repo.powerdns.com/ubuntu jammy-auth-48 main
EOF

cat > /etc/apt/preferences.d/pdns <<EOF
Package: pdns-*
Pin: origin repo.powerdns.com
Pin-Priority: 600
EOF

apt-get update -qq
apt-get install -y -qq pdns-server pdns-backend-sqlite3
success "PowerDNS installed"

info "Configuring PowerDNS…"
mkdir -p /var/lib/powerdns
cp "$(dirname "$0")/powerdns/pdns.conf" /etc/powerdns/pdns.conf
sed -i "s/__PDNS_API_KEY__/${PDNS_API_KEY}/g" /etc/powerdns/pdns.conf

# Init SQLite schema
sqlite3 /var/lib/powerdns/pdns.sqlite3 \
  < /usr/share/doc/pdns-backend-sqlite3/schema.sqlite3.sql 2>/dev/null || \
sqlite3 /var/lib/powerdns/pdns.sqlite3 \
  < /usr/share/pdns-backend-sqlite3/schema.sqlite3.sql

chown -R pdns:pdns /var/lib/powerdns
chmod 750 /var/lib/powerdns

systemctl enable pdns
systemctl restart pdns
success "PowerDNS running on port 5300"

info "Creating DNS zone for ${DOMAIN}…"
bash "$(dirname "$0")/powerdns/setup-zone.sh" \
  "$DOMAIN" "$SERVER_IP" "$PDNS_API_KEY"
success "DNS zone created"

# ── PHASE 5: dnsdist ─────────────────────────────────────────────────────────
info "Installing dnsdist…"

curl -fsSL https://repo.powerdns.com/FD380FBB-pub.asc \
  -o /etc/apt/keyrings/dnsdist.gpg

cat > /etc/apt/sources.list.d/dnsdist.list <<EOF
deb [signed-by=/etc/apt/keyrings/dnsdist.gpg] https://repo.powerdns.com/ubuntu jammy-dnsdist-19 main
EOF

cat > /etc/apt/preferences.d/dnsdist <<EOF
Package: dnsdist
Pin: origin repo.powerdns.com
Pin-Priority: 600
EOF

apt-get update -qq
apt-get install -y -qq dnsdist
success "dnsdist installed"

info "Configuring dnsdist…"
cp "$(dirname "$0")/dnsdist/dnsdist.conf" /etc/dnsdist/dnsdist.conf
sed -i "s/__DOMAIN__/${DOMAIN}/g"            /etc/dnsdist/dnsdist.conf
sed -i "s/__DNSDIST_PASS__/${DNSDIST_PASS}/g" /etc/dnsdist/dnsdist.conf

systemctl enable dnsdist
systemctl restart dnsdist
success "dnsdist running on port 53"

# ── PHASE 6: OpenResty ───────────────────────────────────────────────────────
info "Installing OpenResty…"

wget -O - https://openresty.org/package/pub.gpg 2>/dev/null | \
  gpg --dearmor -o /etc/apt/trusted.gpg.d/openresty.gpg

echo "deb http://openresty.org/package/ubuntu $(lsb_release -sc) main" \
  > /etc/apt/sources.list.d/openresty.list

apt-get update -qq
apt-get install -y -qq openresty
success "OpenResty installed"

info "Configuring OpenResty…"
NGINX_DIR="/usr/local/openresty/nginx/conf"
mkdir -p "${NGINX_DIR}/conf.d" "${NGINX_DIR}/lua" "${NGINX_DIR}/ssl"
mkdir -p /var/log/openresty /var/cache/openresty /var/www/certbot

cp "$(dirname "$0")/openresty/nginx.conf"          "${NGINX_DIR}/nginx.conf"
cp "$(dirname "$0")/openresty/conf.d/proxy.conf"   "${NGINX_DIR}/conf.d/proxy.conf"
cp "$(dirname "$0")/openresty/conf.d/upstream.conf" "${NGINX_DIR}/conf.d/upstream.conf"
cp "$(dirname "$0")/openresty/lua/headers.lua"     "${NGINX_DIR}/lua/headers.lua"
cp "$(dirname "$0")/openresty/lua/transform.lua"   "${NGINX_DIR}/lua/transform.lua"

for f in \
  "${NGINX_DIR}/conf.d/proxy.conf" \
  "${NGINX_DIR}/conf.d/upstream.conf"; do
  sed -i "s/__DOMAIN__/${DOMAIN}/g"           "$f"
  sed -i "s/__ORIGIN_HOST__/${ORIGIN_HOST}/g" "$f"
  sed -i "s/__ORIGIN_PORT__/${ORIGIN_PORT}/g" "$f"
done

chown -R www-data:www-data /var/log/openresty /var/cache/openresty /var/www/certbot

# Start WITHOUT SSL first (certs don't exist yet)
# Temporarily comment out SSL lines to allow port 80 for Certbot ACME
cp "${NGINX_DIR}/conf.d/proxy.conf" "${NGINX_DIR}/conf.d/proxy.conf.bak"
sed -i '/ssl_/s/^/# TEMP_SSL /' "${NGINX_DIR}/conf.d/proxy.conf"
sed -i '/listen 443/s/^/# TEMP_SSL /' "${NGINX_DIR}/conf.d/proxy.conf"

systemctl enable openresty
systemctl restart openresty
success "OpenResty running on port 80 (pre-SSL)"

# ── PHASE 7: Certbot ─────────────────────────────────────────────────────────
info "Installing Certbot…"
snap install --classic certbot 2>/dev/null || apt-get install -y certbot
ln -sf /snap/bin/certbot /usr/bin/certbot 2>/dev/null || true
success "Certbot installed"

info "Obtaining SSL certificates…"
bash "$(dirname "$0")/certbot/setup-ssl.sh" \
  "$DOMAIN" "$ADMIN_EMAIL"
success "SSL certificates obtained"

# Restore full SSL config
cp "${NGINX_DIR}/conf.d/proxy.conf.bak" "${NGINX_DIR}/conf.d/proxy.conf"
sed -i "s/__DOMAIN__/${DOMAIN}/g"           "${NGINX_DIR}/conf.d/proxy.conf"
sed -i "s/__ORIGIN_HOST__/${ORIGIN_HOST}/g" "${NGINX_DIR}/conf.d/proxy.conf"
sed -i "s/__ORIGIN_PORT__/${ORIGIN_PORT}/g" "${NGINX_DIR}/conf.d/proxy.conf"

# Install renewal hook
cp "$(dirname "$0")/certbot/reload-openresty.sh" \
  /etc/letsencrypt/renewal-hooks/deploy/reload-openresty.sh
chmod +x /etc/letsencrypt/renewal-hooks/deploy/reload-openresty.sh

openresty -t && systemctl reload openresty
success "OpenResty running on port 80 + 443 with SSL"

# ── PHASE 8: Install utility scripts ─────────────────────────────────────────
info "Installing utility scripts…"
for s in status test reload; do
  cp "$(dirname "$0")/scripts/${s}.sh" /usr/local/bin/proxy-${s}
  chmod +x /usr/local/bin/proxy-${s}
  sed -i "s/__DOMAIN__/${DOMAIN}/g" /usr/local/bin/proxy-${s}
done
success "Scripts installed: proxy-status, proxy-test, proxy-reload"

# ── DONE ─────────────────────────────────────────────────────────────────────
echo ""
echo "================================================================="
echo -e "${GREEN}  Installation complete!${NC}"
echo "================================================================="
echo ""
echo "  Domain      : https://${DOMAIN}"
echo "  Proxy       : https://proxy.${DOMAIN}"
echo "  Health      : https://proxy.${DOMAIN}/health"
echo ""
echo "  PowerDNS API key : ${PDNS_API_KEY}"
echo "  dnsdist password : ${DNSDIST_PASS}"
echo ""
echo "  Saved to: /etc/reverse-proxy.env"
echo ""

cat > /etc/reverse-proxy.env <<EOF
DOMAIN=${DOMAIN}
SERVER_IP=${SERVER_IP}
PDNS_API_KEY=${PDNS_API_KEY}
DNSDIST_PASS=${DNSDIST_PASS}
ORIGIN_HOST=${ORIGIN_HOST}
ORIGIN_PORT=${ORIGIN_PORT}
EOF
chmod 600 /etc/reverse-proxy.env

echo "  Run  proxy-status  to verify all services"
echo "  Run  proxy-test    to run end-to-end tests"
echo ""
