#!/usr/bin/env bash
# Collect per-service logs into artifacts/<timestamp>/ (centralized, separated,
# timestamps preserved). Pass a service name to stream one; no args = collect all.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

if [ "${1:-}" != "" ]; then
  exec compose logs --no-color --timestamps "$1"
fi

RUN_DIR="$INTEGRATION_DIR/artifacts/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$RUN_DIR"
for svc in mock-github mayfly-server managed-host test-runner; do
  compose logs --no-color --timestamps "$svc" > "$RUN_DIR/$svc.log" 2>&1 || true
done
compose logs --no-color --timestamps > "$RUN_DIR/all.log" 2>&1 || true
log "logs collected into $RUN_DIR"
echo "$RUN_DIR"
