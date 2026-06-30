#!/usr/bin/env bash
# Full integration suite for the Mayfly environment (milestones 010B + 010C).
#
# Phases:
#   1. static  — compose config + bootstrap idempotency + startup ordering (no stack)
#   2. build   — build images (unless MAYFLY_SKIP_BUILD=1)
#   3. up      — bring the stack up and wait for health        (010B infra)
#   4. dynamic — bring-up health + config generation + volume persistence (010B)
#   5. cleanup — teardown + volume removal                     (010B infra)
#   6. e2e     — complete happy path: enroll -> bundle -> apply -> SSH login (010C)
#   7. failures— failure-injection & lifecycle validation suite           (010D)
#
# Running this script executes the complete happy path AND the failure suite
# automatically. The 010C/010D phases reuse the images already built in phase 2
# (MAYFLY_SKIP_BUILD=1) and perform their own staged bring-up + teardown.
#
# Usage: tests/run.sh            (CI profile)
#        MAYFLY_PROFILE=systemd tests/run.sh
set -uo pipefail
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(cd "$TESTS_DIR/../scripts" && pwd)"
source "$SCRIPTS/lib.sh"

PASS=0; FAIL=0; RESULTS=()
run() {
  local name="$1"; shift
  log "── $name ─────────────────────────────────────────────"
  if "$@"; then RESULTS+=("PASS  $name"); PASS=$((PASS+1));
  else RESULTS+=("FAIL  $name"); FAIL=$((FAIL+1)); fi
}

# 1. static (no running stack)
run compose-config       "$TESTS_DIR/test_compose_config.sh"
run bootstrap-idempotent "$TESTS_DIR/test_bootstrap_idempotent.sh"
run startup-ordering     "$TESTS_DIR/test_startup_ordering.sh"

# 2. build + 3. up
if [ "${MAYFLY_SKIP_BUILD:-0}" != "1" ]; then
  run build "$SCRIPTS/build.sh"
fi
run up "$SCRIPTS/up.sh"

# 4. dynamic (stack up)
run bringup-health     "$TESTS_DIR/test_bringup_health.sh"
run config-generation  "$TESTS_DIR/test_config_generation.sh"
run volume-persistence "$TESTS_DIR/test_volume_persistence.sh"

# 5. cleanup (tears down)
run cleanup "$TESTS_DIR/test_cleanup.sh"

# 6. e2e happy path (010C) — own staged bring-up + teardown; reuse built images.
run e2e env MAYFLY_SKIP_BUILD=1 "$TESTS_DIR/e2e.sh"

# 7. failure injection (010D) — own isolated bring-ups + teardown; reuse images.
run failures env MAYFLY_SKIP_BUILD=1 "$TESTS_DIR/failures.sh"

echo
echo "================ integration suite results (profile=$MAYFLY_PROFILE) ================"
for r in "${RESULTS[@]}"; do echo "  $r"; done
echo "  -> $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
