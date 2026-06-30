#!/usr/bin/env bash
# Bring the environment up and block until every service is healthy.
# No fixed sleeps: relies on compose healthchecks + --wait. (ADR-0014 §14.)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

"$SCRIPT_DIR/bootstrap.sh"
log "starting environment (profile=$MAYFLY_PROFILE)"

# --wait blocks until healthchecks pass (or a dependency fails); bounded.
if compose up -d --wait --wait-timeout "${MAYFLY_UP_TIMEOUT:-300}"; then
  log "all services healthy"
  compose ps
else
  die "environment did not become healthy; inspect with: scripts/logs.sh"
fi
