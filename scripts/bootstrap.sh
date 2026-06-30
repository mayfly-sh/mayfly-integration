#!/usr/bin/env bash
# Deterministic, idempotent host-side bootstrap: ensure .env and the artifacts
# directory exist. Safe to re-run. (ADR-0014 §"Bootstrap".)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

if [ ! -f "$INTEGRATION_DIR/.env" ]; then
  log "creating .env from .env.example"
  cp "$INTEGRATION_DIR/.env.example" "$INTEGRATION_DIR/.env"
else
  log ".env already present; leaving unchanged"
fi

mkdir -p "$INTEGRATION_DIR/artifacts"

# Reconstitute the superproject build context: sync the .dockerignore to the
# context root (..) and report sibling-crate presence. Non-fatal so the no-stack
# tests (compose config / idempotency) still run without the siblings; image
# builds require them (dev: clone as siblings; CI: scripts/workspace.sh ci).
"$SCRIPT_DIR/workspace.sh" ensure

log "bootstrap complete (profile=$MAYFLY_PROFILE)"
