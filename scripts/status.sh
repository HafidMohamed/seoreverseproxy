#!/usr/bin/env bash
# =============================================================================
#  scripts/status.sh  →  installed as /usr/local/bin/proxy-status
#  Shows health of all infrastructure services
# =============================================================================

DOMAIN="__DOMAIN__"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

hr() { echo -e "${CYAN}─────────────────────────────────────────────────${NC}"; }

hr
echo -e "${BOLD}  Reverse Proxy Infrastructure — Status Report${NC}"
echo -e "  Domain: ${DOMAIN}  |  $(date)"
hr

# ── Services ──────────────────────────────────────────────────────────────────
echo -e "\n${BOLD}Services${NC}"
for svc in pdns dnsdist openresty; do
  STATUS=$(systemctl is-active "$svc" 2>/dev/null)
  if [[ "$STATUS" == "active" ]]; then
    echo -e "  ${GREEN}✓${NC} $svc — ${GREEN}running${NC}"
  else
    echo -e "  ${RED}✗${NC} $svc — ${RED}${STATUS}${NC}"
  fi
done

# ── Port check ────────────────────────────────────────────────────────────────
echo -e "\n${BOLD}Ports${NC}"
for port_proto in "53:UDP" "80:TCP" "443:TCP" "5300:TCP" "8081:TCP"; do
  port="${port_proto%%:*}"
  proto="${port_proto##*:}"
  if ss -lnp${proto:0:1} | grep -q ":${port} "; then
    echo -e "  ${GREEN}✓${NC} Port ${port}/${proto} — open"
  else
    echo -e "  ${RED}✗${NC} Port ${port}/${proto} — NOT listening"
  fi
done

# ── DNS tests ─────────────────────────────────────────────────────────────────
echo -e "\n${BOLD}DNS Resolution${NC}"
for q in "${DOMAIN}" "www.${DOMAIN}" "proxy.${DOMAIN}"; do
  result=$(dig @127.0.0.1 "$q" A +short 2>/dev/null | head -1)
  if [[ -n "$result" ]]; then
    echo -e "  ${GREEN}✓${NC} $q → $result"
  else
    echo -e "  ${RED}✗${NC} $q → (no answer)"
  fi
done

# ── HTTP/HTTPS ────────────────────────────────────────────────────────────────
echo -e "\n${BOLD}HTTP/HTTPS${NC}"

http_code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 \
  "http://${DOMAIN}/" 2>/dev/null)
echo -e "  HTTP  http://${DOMAIN}/ → ${http_code}"

https_code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 \
  "https://proxy.${DOMAIN}/health" 2>/dev/null)
if [[ "$https_code" == "200" ]]; then
  echo -e "  ${GREEN}✓${NC} HTTPS proxy.${DOMAIN}/health → 200"
else
  echo -e "  ${RED}✗${NC} HTTPS proxy.${DOMAIN}/health → ${https_code}"
fi

# ── SSL cert expiry ───────────────────────────────────────────────────────────
echo -e "\n${BOLD}SSL Certificates${NC}"
for host in "${DOMAIN}" "proxy.${DOMAIN}"; do
  expiry=$(echo | timeout 5 openssl s_client -connect "${host}:443" -servername "${host}" \
    2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
  if [[ -n "$expiry" ]]; then
    echo -e "  ${GREEN}✓${NC} ${host} — expires: ${expiry}"
  else
    echo -e "  ${YELLOW}?${NC} ${host} — could not read cert"
  fi
done

# ── dnsdist stats ─────────────────────────────────────────────────────────────
echo -e "\n${BOLD}dnsdist Backend${NC}"
if command -v dnsdist &>/dev/null; then
  dnsdist -c --config /dev/null 2>/dev/null <<'EOF' | grep -E "Name|address|state|queries" || \
    echo "  (run: sudo dnsdist -c → showServers())"
showServers()
quit()
EOF
fi

hr
echo ""
