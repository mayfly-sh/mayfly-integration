#!/usr/bin/env bash
# Milestone 010E — production-fidelity (systemd) integration runner.
#
# Runs the two systemd-profile suites that require a real systemd PID 1 (cgroup
# v2 + CAP_SYS_ADMIN):
#   1. systemd  — unit/socket/hardening/recovery/logging/fs/boot/stress + real-reload e2e
#   2. install  — deploy/install.sh + uninstall.sh against a bare systemd host
#
# These are SEPARATE from the canonical CI runner (tests/run.sh): they need a
# higher-privilege host and rebuild the managed-host image from Dockerfile.systemd
# (which shares the `:dev` tag with the CI image), so they must not interleave
# with a CI run. Run the CI suite first, then this.
#
# Usage: tests/run-systemd.sh
#   MAYFLY_SKIP_BUILD=1   reuse already-built systemd + install-host images
set -uo pipefail
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(cd "$TESTS_DIR/../scripts" && pwd)"
export MAYFLY_PROFILE=systemd
source "$SCRIPTS/lib.sh"

PASS=0; FAIL=0; RESULTS=()
run() {
  local name="$1"; shift
  log "══ $name ════════════════════════════════════════════════"
  if "$@"; then RESULTS+=("PASS  $name"); PASS=$((PASS+1));
  else RESULTS+=("FAIL  $name"); FAIL=$((FAIL+1)); fi
}

# Build both systemd-profile images once, then let each suite reuse them.
if [ "${MAYFLY_SKIP_BUILD:-0}" != "1" ]; then
  run build-systemd  bash -c "cd '$INTEGRATION_DIR' && MAYFLY_PROFILE=systemd docker compose -f docker-compose.yml -f docker-compose.systemd.yml build managed-host mock-github mayfly-server test-runner"
  run build-install  bash -c "cd '$INTEGRATION_DIR/..' && docker build -f mayfly-integration/docker/install-host/Dockerfile -t mayfly-int-install-host:dev ."
fi

run systemd env MAYFLY_SKIP_BUILD=1 "$TESTS_DIR/systemd.sh"
run install env MAYFLY_SKIP_BUILD=1 "$TESTS_DIR/install.sh"

echo
echo "============== systemd-profile suite results (010E) =============="
for r in "${RESULTS[@]}"; do echo "  $r"; done
echo "  -> $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
