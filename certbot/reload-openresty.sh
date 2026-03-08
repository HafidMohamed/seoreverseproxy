#!/usr/bin/env bash
# =============================================================================
#  certbot/reload-openresty.sh
#  Deploy hook: runs after every successful certificate renewal
#  Install to: /etc/letsencrypt/renewal-hooks/deploy/
# =============================================================================
set -euo pipefail

# Test config before reload (abort if invalid)
if /usr/local/openresty/bin/openresty -t 2>/dev/null; then
  systemctl reload openresty
  echo "[certbot] OpenResty reloaded after cert renewal — $(date)"
else
  echo "[certbot] ERROR: OpenResty config test failed — NOT reloading" >&2
  exit 1
fi
