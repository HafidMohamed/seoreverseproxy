#!/usr/bin/env bash
# =============================================================================
#  certbot/setup-ssl.sh
#  Obtain Let's Encrypt certificates for domain + proxy subdomain
#  Usage: bash setup-ssl.sh <domain> <email>
# =============================================================================
set -euo pipefail

DOMAIN="${1:?Usage: $0 <domain> <email>}"
EMAIL="${2:?Missing admin email}"
WEBROOT="/var/www/certbot"

echo "[ssl] Obtaining certificates for: ${DOMAIN}"
mkdir -p "$WEBROOT"

# ── Certificate 1: root domain + www ─────────────────────────────────────────
certbot certonly \
  --webroot \
  --webroot-path "$WEBROOT" \
  --domains "${DOMAIN},www.${DOMAIN}" \
  --email   "$EMAIL" \
  --agree-tos \
  --non-interactive \
  --keep-until-expiring \
  --expand

echo "[ssl] Root domain cert obtained ✓"

# ── Certificate 2: proxy subdomain ───────────────────────────────────────────
certbot certonly \
  --webroot \
  --webroot-path "$WEBROOT" \
  --domains "proxy.${DOMAIN}" \
  --email   "$EMAIL" \
  --agree-tos \
  --non-interactive \
  --keep-until-expiring

echo "[ssl] Proxy subdomain cert obtained ✓"

# ── Verify both certs ─────────────────────────────────────────────────────────
echo "[ssl] Certificate summary:"
certbot certificates

echo "[ssl] Testing auto-renewal (dry run):"
certbot renew --dry-run --quiet && echo "[ssl] Auto-renewal dry-run: OK ✓"
