#!/usr/bin/env bash
# Deterministic teardown. Flushes logs to artifacts first, then stops services.
#
#   down.sh                stop + remove containers; KEEP named volumes
#   down.sh -v|--volumes   also remove named volumes (clean slate for reruns)
#   down.sh --keep-logs    skip log collection
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

REMOVE_VOLUMES=0
COLLECT_LOGS=1
for arg in "$@"; do
  case "$arg" in
    -v|--volumes) REMOVE_VOLUMES=1 ;;
    --keep-logs)  COLLECT_LOGS=0 ;;
    *) die "unknown arg: $arg" ;;
  esac
done

if [ "$COLLECT_LOGS" -eq 1 ]; then
  "$SCRIPT_DIR/logs.sh" >/dev/null 2>&1 || log "log collection skipped (services may be down)"
fi

if [ "$REMOVE_VOLUMES" -eq 1 ]; then
  log "tearing down + removing volumes (clean slate)"
  compose down --volumes --remove-orphans
else
  log "stopping services (volumes preserved)"
  compose down --remove-orphans
fi
log "teardown complete"
