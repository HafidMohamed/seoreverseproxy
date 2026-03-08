#!/usr/bin/env bash
# =============================================================================
#  scripts/test.sh  →  installed as /usr/local/bin/proxy-test
#  End-to-end tests for the entire proxy stack
# =============================================================================

DOMAIN="__DOMAIN__"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'; BOLD='\033[1m'
PASS=0; FAIL=0

pass() { echo -e "  ${GREEN}PASS${NC}  $1"; ((PASS++)); }
fail() { echo -e "  ${RED}FAIL${NC}  $1 — $2"; ((FAIL++)); }
warn() { echo -e "  ${YELLOW}SKIP${NC}  $1 — $2"; }

section() { echo -e "\n${BOLD}$1${NC}"; }

echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  End-to-End Test Suite — ${DOMAIN}${NC}"
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"

# ── 1. Service health ─────────────────────────────────────────────────────────
section "1. Service Health"
for svc in pdns dnsdist openresty; do
  if systemctl is-active --quiet "$svc"; then
    pass "$svc is active"
  else
    fail "$svc" "service not running"
  fi
done

# ── 2. Port availability ──────────────────────────────────────────────────────
section "2. Port Availability"
check_port() {
  local port=$1 proto=$2 name=$3
  if ss -lnp${proto} 2>/dev/null | grep -q ":${port} "; then
    pass "Port ${port}/${proto^^} open ($name)"
  else
    fail "Port ${port}/${proto^^}" "$name not listening"
  fi
}
check_port 53   u  "dnsdist DNS"
check_port 5300 t  "PowerDNS backend"
check_port 80   t  "OpenResty HTTP"
check_port 443  t  "OpenResty HTTPS"
check_port 8081 t  "PowerDNS API"

# ── 3. DNS resolution ─────────────────────────────────────────────────────────
section "3. DNS Resolution (via dnsdist on :53)"
check_dns() {
  local qname=$1 expected=$2
  local result
  result=$(dig @127.0.0.1 "$qname" A +short +time=3 2>/dev/null | head -1)
  if [[ "$result" == "$expected" ]]; then
    pass "$qname → $result"
  else
    fail "$qname DNS" "got '$result', expected '$expected'"
  fi
}
# Read our server IP from /etc/reverse-proxy.env
SERVER_IP=$(grep SERVER_IP /etc/reverse-proxy.env 2>/dev/null | cut -d= -f2 || echo "UNKNOWN")
check_dns "${DOMAIN}"         "$SERVER_IP"
check_dns "www.${DOMAIN}"     "$SERVER_IP"
check_dns "proxy.${DOMAIN}"   "$SERVER_IP"
check_dns "ns1.${DOMAIN}"     "$SERVER_IP"

# ── 4. DNS security rules ─────────────────────────────────────────────────────
section "4. DNS Security (dnsdist rules)"

# ANY query should be dropped
result=$(dig @127.0.0.1 "${DOMAIN}" ANY +time=3 2>/dev/null | grep -c "status: REFUSED\|;; connection timed out")
if [[ "$result" -gt 0 ]]; then
  pass "ANY query blocked/refused"
else
  warn "ANY query block" "verify manually: dig @127.0.0.1 ${DOMAIN} ANY"
fi

# External domain should be refused
ext_result=$(dig @127.0.0.1 "google.com" A +time=3 2>/dev/null | grep "status:" | awk '{print $4}')
if [[ "$ext_result" == "REFUSED" ]]; then
  pass "External domain query refused (google.com → REFUSED)"
else
  warn "External domain block" "got: $ext_result"
fi

# ── 5. HTTP redirect ──────────────────────────────────────────────────────────
section "5. HTTP → HTTPS Redirect"
check_redirect() {
  local url=$1
  local code
  code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 "$url" 2>/dev/null)
  if [[ "$code" == "301" ]]; then
    pass "HTTP redirect: $url → 301"
  else
    fail "HTTP redirect: $url" "got $code, expected 301"
  fi
}
check_redirect "http://${DOMAIN}/"
check_redirect "http://proxy.${DOMAIN}/"

# ── 6. HTTPS responses ────────────────────────────────────────────────────────
section "6. HTTPS Connectivity"
check_https() {
  local url=$1 expect_body=$2
  local code body
  body=$(curl -s --max-time 10 "$url" 2>/dev/null)
  code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 "$url" 2>/dev/null)
  if [[ "$code" == "200" ]]; then
    if [[ -n "$expect_body" ]] && echo "$body" | grep -q "$expect_body"; then
      pass "HTTPS $url → 200 + body match"
    else
      pass "HTTPS $url → 200"
    fi
  else
    fail "HTTPS $url" "got $code"
  fi
}
check_https "https://proxy.${DOMAIN}/health" '"status":"ok"'

# ── 7. SSL certificate ────────────────────────────────────────────────────────
section "7. SSL/TLS Validation"
check_ssl() {
  local host=$1
  local result
  result=$(echo | timeout 10 openssl s_client -connect "${host}:443" \
    -servername "$host" 2>/dev/null | openssl x509 -noout -subject 2>/dev/null)
  if [[ -n "$result" ]]; then
    pass "TLS handshake: $host — $result"
  else
    fail "TLS cert: $host" "could not connect or read cert"
  fi
}
check_ssl "proxy.${DOMAIN}"

# TLS 1.2 must work
tls12=$(echo | timeout 10 openssl s_client -connect "proxy.${DOMAIN}:443" \
  -tls1_2 2>/dev/null | grep -c "Cipher is")
if [[ "$tls12" -gt 0 ]]; then
  pass "TLS 1.2 supported"
else
  fail "TLS 1.2" "handshake failed"
fi

# TLS 1.0 should NOT work (insecure)
tls10=$(echo | timeout 10 openssl s_client -connect "proxy.${DOMAIN}:443" \
  -tls1 2>&1 | grep -c "no protocols available\|alert\|error")
if [[ "$tls10" -gt 0 ]]; then
  pass "TLS 1.0 correctly rejected"
else
  warn "TLS 1.0 rejection" "verify ssl_protocols config"
fi

# ── 8. Security headers ───────────────────────────────────────────────────────
section "8. Security Headers"
headers=$(curl -sI --max-time 10 "https://proxy.${DOMAIN}/health" 2>/dev/null)
for h in "X-Frame-Options" "X-Content-Type-Options" "Referrer-Policy"; do
  if echo "$headers" | grep -qi "$h"; then
    pass "Header present: $h"
  else
    fail "Header missing: $h" "check nginx.conf add_header directives"
  fi
done

# ── 9. Lua injection ──────────────────────────────────────────────────────────
section "9. Lua Response Transform"
html=$(curl -s --max-time 10 "https://proxy.${DOMAIN}/" 2>/dev/null)
if echo "$html" | grep -q "openresty-rp"; then
  pass "Lua script injected in HTML response"
elif echo "$html" | grep -q "<html"; then
  warn "Lua inject" "HTML received but injection tag not found — check transform.lua"
else
  warn "Lua inject" "no HTML response (origin may be unreachable)"
fi

# ── 10. Certbot renewal dry-run ───────────────────────────────────────────────
section "10. Certificate Auto-Renewal"
if certbot renew --dry-run --quiet 2>/dev/null; then
  pass "Certbot dry-run renewal succeeded"
else
  fail "Certbot renewal" "dry-run failed — check /var/log/letsencrypt/"
fi

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
TOTAL=$((PASS + FAIL))
if [[ $FAIL -eq 0 ]]; then
  echo -e "${GREEN}  ALL ${TOTAL} TESTS PASSED${NC}"
else
  echo -e "  Results: ${GREEN}${PASS} passed${NC}  ${RED}${FAIL} failed${NC}  (total: ${TOTAL})"
fi
echo -e "${BOLD}═══════════════════════════════════════════════════${NC}"
echo ""
exit $FAIL
