#!/usr/bin/env bash
# Milestone 014B — complete four-repository platform validation (canonical entry).
#
# One command to validate the COMPLETE assembled Mayfly platform: the real
# server, agent, helper, and CLI binaries, with only the identity provider
# mocked (Mock GitHub + Mock Keycloak). Assembles the superproject build context
# (dev siblings or CI clones via scripts/workspace.sh), builds every image once,
# then runs the full suite, reusing the built images across phases.
#
# Phases (each does its own isolated staged bring-up + teardown):
#   1. workspace  — reconstitute the superproject (siblings / clones) + .dockerignore
#   2. build      — build all images (server, managed-host, mock-github,
#                   mock-keycloak, test-runner[+CLI])
#   3. suite      — tests/run.sh: static + infra up/down + happy-path e2e (010C)
#                   + failure-injection (010D)
#   4. cli        — tests/cli.sh: EVERY CLI command vs the live platform, both
#                   providers, incl. renewal→reconnect + CA rotation→reconnect (014B)
#
# Environment:
#   MAYFLY_PROFILE=ci|systemd     compose profile (default ci)
#   MAYFLY_WORKSPACE_MODE=dev|ci  how scripts/workspace.sh assembles siblings
#                                 (default dev; CI sets ci to clone the crates)
#   MAYFLY_SKIP_BUILD=1           reuse already-built images (skip phase 2)
#   MAYFLY_KEEP_UP=1              leave the last stack up for inspection
#
# Docs: docs/running-locally.md (dev) and docs/running-ci.md (CI).
set -uo pipefail
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(cd "$TESTS_DIR/../scripts" && pwd)"
source "$SCRIPTS/lib.sh"
set +e

PASS=0; FAIL=0; RESULTS=()
phase() {
  local name="$1"; shift
  log "══ PHASE: $name ══════════════════════════════════════════════"
  if "$@"; then RESULTS+=("PASS  $name"); PASS=$((PASS+1));
  else RESULTS+=("FAIL  $name"); FAIL=$((FAIL+1)); fi
}

# 1. Assemble the superproject build context (dev siblings or CI clones).
phase workspace "$SCRIPTS/workspace.sh" "${MAYFLY_WORKSPACE_MODE:-dev}"

# 2. Build every image once (unless reusing).
if [ "${MAYFLY_SKIP_BUILD:-0}" != "1" ]; then
  phase build "$SCRIPTS/build.sh"
fi
export MAYFLY_SKIP_BUILD=1  # subsequent phases reuse the images built above

# 3. Core suite: static + infra + happy-path e2e + failure injection.
phase suite "$TESTS_DIR/run.sh"

# 4. CLI-in-the-loop: every command group vs the live platform (both providers).
phase cli "$TESTS_DIR/cli.sh"

echo
echo "################ 014B platform validation (profile=$MAYFLY_PROFILE) ################"
for r in "${RESULTS[@]}"; do echo "  $r"; done
echo "  -> $PASS phase(s) passed, $FAIL failed"
echo "  artifacts: $INTEGRATION_DIR/artifacts/"
echo "###################################################################################"
[ "$FAIL" -eq 0 ]
