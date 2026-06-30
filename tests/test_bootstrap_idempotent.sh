#!/usr/bin/env bash
# Infra test: bootstrap is idempotent (.env created once, unchanged on re-run;
# artifacts dir exists). No running stack required.
set -euo pipefail
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)"
source "$SCRIPTS/lib.sh"

rc=0
"$SCRIPTS/bootstrap.sh" >/dev/null
[ -f "$INTEGRATION_DIR/.env" ] || { echo "FAIL: .env not created"; rc=1; }
[ -d "$INTEGRATION_DIR/artifacts" ] || { echo "FAIL: artifacts dir missing"; rc=1; }

sum1="$(cksum "$INTEGRATION_DIR/.env" | awk '{print $1,$2}')"
"$SCRIPTS/bootstrap.sh" >/dev/null
sum2="$(cksum "$INTEGRATION_DIR/.env" | awk '{print $1,$2}')"
[ "$sum1" = "$sum2" ] || { echo "FAIL: .env changed on second bootstrap"; rc=1; }

[ "$rc" -eq 0 ] && echo "PASS: bootstrap idempotent"
exit "$rc"
