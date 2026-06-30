#!/usr/bin/env bash
# Full teardown to a clean slate (containers + volumes), collecting logs first.
# Thin alias for `down.sh --volumes`.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$SCRIPT_DIR/down.sh" --volumes "$@"
