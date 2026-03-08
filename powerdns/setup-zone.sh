#!/usr/bin/env bash
# =============================================================================
#  powerdns/setup-zone.sh
#  Creates the DNS zone and all required records via pdnsutil
#  Usage: bash setup-zone.sh <domain> <server_ip> <api_key>
# =============================================================================
set -euo pipefail

DOMAIN="${1:?Usage: $0 <domain> <ip> <api_key>}"
SERVER_IP="${2:?Missing server IP}"
API_KEY="${3:?Missing API key}"

PDNSUTIL="pdnsutil"
SERIAL=$(date +%Y%m%d01)

echo "[zone] Creating zone: ${DOMAIN}"

# ── Create zone (ignore error if already exists) ──────────────────────────────
$PDNSUTIL create-zone "${DOMAIN}" "ns1.${DOMAIN}" 2>/dev/null || \
  echo "[zone] Zone already exists, updating records…"

# ── SOA ───────────────────────────────────────────────────────────────────────
$PDNSUTIL delete-rrset "${DOMAIN}" @ SOA 2>/dev/null || true
$PDNSUTIL add-record "${DOMAIN}" @ SOA \
  "ns1.${DOMAIN}. hostmaster.${DOMAIN}. ${SERIAL} 3600 900 604800 300"

# ── NS ────────────────────────────────────────────────────────────────────────
$PDNSUTIL delete-rrset "${DOMAIN}" @ NS 2>/dev/null || true
$PDNSUTIL add-record "${DOMAIN}" @ NS "ns1.${DOMAIN}"
$PDNSUTIL add-record "${DOMAIN}" @ NS "ns2.${DOMAIN}"

# ── A Records ─────────────────────────────────────────────────────────────────
for sub in "" "ns1" "ns2" "www" "proxy" "mail"; do
  NAME="${sub:-@}"
  $PDNSUTIL delete-rrset "${DOMAIN}" "${NAME}" A 2>/dev/null || true
  $PDNSUTIL add-record "${DOMAIN}" "${NAME}" A "${SERVER_IP}"
  echo "[zone]   ${NAME}.${DOMAIN} → ${SERVER_IP}"
done

# ── MX ────────────────────────────────────────────────────────────────────────
$PDNSUTIL delete-rrset "${DOMAIN}" @ MX 2>/dev/null || true
$PDNSUTIL add-record "${DOMAIN}" @ MX "10 mail.${DOMAIN}"

# ── TXT (SPF) ─────────────────────────────────────────────────────────────────
$PDNSUTIL delete-rrset "${DOMAIN}" @ TXT 2>/dev/null || true
$PDNSUTIL add-record "${DOMAIN}" @ TXT \
  "\"v=spf1 a mx ip4:${SERVER_IP} ~all\""

# ── CNAME (optional catch-all for *.proxy) ───────────────────────────────────
$PDNSUTIL delete-rrset "${DOMAIN}" "proxy" CNAME 2>/dev/null || true

# ── Rectify and validate ──────────────────────────────────────────────────────
$PDNSUTIL rectify-zone "${DOMAIN}"
$PDNSUTIL check-zone   "${DOMAIN}"

echo "[zone] Zone ${DOMAIN} created and validated ✓"
echo ""
echo "[zone] Records summary:"
$PDNSUTIL list-zone "${DOMAIN}"
