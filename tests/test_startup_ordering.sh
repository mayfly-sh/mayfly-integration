#!/usr/bin/env bash
# Infra test: startup ordering is declared via depends_on service_healthy edges
# (server after mock-github; managed-host after server+mock-github; test-runner
# after the control plane). Structural check on the resolved compose config.
#
# NOTE (010C): test-runner intentionally does NOT depend on managed-host. The
# happy-path e2e mints an enrollment token through the test-runner BEFORE the
# managed-host starts, so coupling them would deadlock the staged bring-up.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/lib.sh"

json="$(MAYFLY_PROFILE=ci compose config --format json)"
rc=0
edge() {
  local svc="$1" dep="$2"
  echo "$json" | jq -e --arg s "$svc" --arg d "$dep" \
    '.services[$s].depends_on[$d].condition=="service_healthy"' >/dev/null \
    || { echo "FAIL: $svc must depend_on $dep (service_healthy)"; rc=1; }
}
edge mayfly-server mock-github
edge managed-host mayfly-server
edge managed-host mock-github
edge test-runner mayfly-server
edge test-runner mock-github

# test-runner must NOT gate on managed-host (staged 010C bring-up; see header).
if echo "$json" | jq -e '.services["test-runner"].depends_on["managed-host"]' >/dev/null 2>&1; then
  echo "FAIL: test-runner must not depend_on managed-host (breaks staged e2e)"; rc=1
fi

[ "$rc" -eq 0 ] && echo "PASS: startup ordering edges declared"
exit "$rc"
