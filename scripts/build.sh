#!/usr/bin/env bash
# Build all integration images (CI profile by default; MAYFLY_PROFILE=systemd
# for the fidelity profile). Idempotent; layers cache.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

"$SCRIPT_DIR/bootstrap.sh"
log "building images (profile=$MAYFLY_PROFILE)"
compose build "$@"
log "build complete"
