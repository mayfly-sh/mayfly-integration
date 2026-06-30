#!/usr/bin/env bash
# Infra test: named volumes persist across a container restart. Stack must be UP.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/lib.sh"

rc=0
marker="persist-$(date +%s)-$$"

compose exec -T mayfly-server sh -c "printf '%s' '$marker' > /data/persist-marker" \
  || { echo "FAIL: could not write marker to server-data volume"; rc=1; }

log "restarting mayfly-server to prove volume persistence"
compose restart mayfly-server >/dev/null
poll_until 90 2 service_healthy mayfly-server \
  || { echo "FAIL: server did not become healthy after restart"; rc=1; }

after="$(compose exec -T mayfly-server sh -c 'cat /data/persist-marker 2>/dev/null' | tr -d '\r\n')"
[ "$after" = "$marker" ] || { echo "FAIL: marker not persisted (got '$after')"; rc=1; }

# The sqlite db (created on first boot) must also survive the restart.
compose exec -T mayfly-server sh -c 'test -f /data/mayfly.db' \
  || { echo "FAIL: sqlite db missing after restart"; rc=1; }

[ "$rc" -eq 0 ] && echo "PASS: named volumes persist across restart"
exit "$rc"
