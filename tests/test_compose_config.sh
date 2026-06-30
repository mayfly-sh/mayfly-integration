#!/usr/bin/env bash
# Infra test: both compose profiles parse and declare the four canonical roles.
# Requires only the Docker CLI (no running stack).
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/lib.sh"

rc=0

log "validating CI-profile compose"
MAYFLY_PROFILE=ci compose config -q || { echo "FAIL: ci compose invalid"; rc=1; }

log "validating systemd-profile compose overlay"
MAYFLY_PROFILE=systemd compose config -q || { echo "FAIL: systemd compose invalid"; rc=1; }

json="$(MAYFLY_PROFILE=ci compose config --format json)"
for s in managed-host mayfly-server mock-github test-runner; do
  echo "$json" | jq -e --arg s "$s" '.services[$s]' >/dev/null \
    || { echo "FAIL: missing service $s"; rc=1; }
done

[ "$rc" -eq 0 ] && echo "PASS: compose config (ci + systemd) valid; 4 roles present"
exit "$rc"
