#!/usr/bin/env bash
# =============================================================================
#  scripts/reload.sh  →  installed as /usr/local/bin/proxy-reload
#  Zero-downtime reload of all proxy services
# =============================================================================
set -euo pipefail

GREEN='\033[0;32m'; RED='\033[0;31m'; CYAN='\033[0;36m'; NC='\033[0m'

info() { echo -e "${CYAN}[reload]${NC} $*"; }
ok()   { echo -e "${GREEN}[ok]${NC}    $*"; }
err()  { echo -e "${RED}[err]${NC}   $*"; exit 1; }

info "Testing OpenResty config…"
openresty -t 2>&1 || err "Config test failed — aborting reload"

info "Reloading OpenResty (zero-downtime)…"
systemctl reload openresty && ok "OpenResty reloaded"

info "Reloading PowerDNS…"
systemctl reload pdns && ok "PowerDNS reloaded"

info "Restarting dnsdist (requires full restart for config changes)…"
systemctl restart dnsdist && ok "dnsdist restarted"

echo ""
ok "All services reloaded. Run proxy-status to verify."
