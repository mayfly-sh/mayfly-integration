#!/usr/bin/env bash
# Milestone 010D — failure-injection & lifecycle-validation suite.
#
# Proves Mayfly is secure, fail-closed, recoverable, and deterministic by driving
# the REAL assembled system (live sshd + real helper + real agent + real server)
# through failure conditions and asserting the security-relevant properties:
# fail-closed, rollback when required, no partial writes, generation never
# advances incorrectly, audit records, deterministic recovery, agent/helper
# synchronized.
#
# Scenarios (each group does its own isolated, idempotent staged bring-up):
#   D1  fail-closed rollback         — inject reload failure; first apply rolls
#                                       back; no CA trusted; cert SSH FAILS.
#   D2  pre-apply deny + enroll fail — invalid token; identity never persisted;
#                                       agent retries; cert SSH FAILS (no CA).
#   D3  certificate validation       — wrong principal / untrusted CA / expired
#                                       certs are all rejected; valid cert works.
#   D4  helper live negatives        — bad capability token rejected; VerifyState
#                                       detects TrustedUserCAKeys drift.
#   D5  runtime restart recovery     — restart host + server; auto re-converge;
#                                       identity + generation persist; SSH works.
#   D6  network partition            — server unreachable -> agent backs off (no
#                                       crash) -> reconnect -> auto-converge.
#
# Failure logic that a real component cannot produce end-to-end (crafted invalid
# bundles, replay/skew, etc.) is covered by the crates' unit/integration tests;
# see outputs/analysis/release/failure-matrix.md for the full mapping.
#
# Determinism: every wait is a bounded predicate poll (lib.sh poll_until); the
# only timed wait is D3-expired waiting for a real certificate-expiry instant.
#
# Usage: tests/failures.sh
#   MAYFLY_SKIP_BUILD=1   reuse already-built images (set by tests/run.sh)
#   MAYFLY_KEEP_UP=1      skip the final teardown (leave the last stack up)
set -uo pipefail
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(cd "$TESTS_DIR/../scripts" && pwd)"
# shellcheck source=../scripts/lib.sh
source "$SCRIPTS/lib.sh"
set +e

ART="$INTEGRATION_DIR/artifacts"
mkdir -p "$ART"
EXPECTED_USER="${MAYFLY_INTEGRATION_USER:-integration-bot}"

PASS=0; FAIL=0; RESULTS=()

# assert <name> <cmd...> : PASS iff the command SUCCEEDS.
assert() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then
    RESULTS+=("PASS  $name"); PASS=$((PASS+1))
  else
    RESULTS+=("FAIL  $name"); FAIL=$((FAIL+1)); log "ASSERT FAILED: $name"
  fi
}

# assert_fail <name> <cmd...> : PASS iff the command FAILS (fail-closed checks).
assert_fail() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then
    RESULTS+=("FAIL  $name (command unexpectedly succeeded)"); FAIL=$((FAIL+1))
    log "ASSERT FAILED: $name (expected non-zero exit)"
  else
    RESULTS+=("PASS  $name"); PASS=$((PASS+1))
  fi
}

# assert_eq <name> <expected> <actual>
assert_eq() {
  local name="$1" exp="$2" act="$3"
  if [ "$exp" = "$act" ]; then
    RESULTS+=("PASS  $name"); PASS=$((PASS+1))
  else
    RESULTS+=("FAIL  $name (expected '$exp', got '$act')"); FAIL=$((FAIL+1))
    log "ASSERT FAILED: $name (expected '$exp', got '$act')"
  fi
}

# assert_ge <name> <actual> <min>
assert_ge() {
  local name="$1" act="$2" min="$3"
  if [ "${act:-0}" -ge "$min" ] 2>/dev/null; then
    RESULTS+=("PASS  $name"); PASS=$((PASS+1))
  else
    RESULTS+=("FAIL  $name (got '$act', need >= $min)"); FAIL=$((FAIL+1))
    log "ASSERT FAILED: $name (got '$act', need >= $min)"
  fi
}

# --- service shorthands -------------------------------------------------------
mhost()   { compose exec -T managed-host bash -c "$1"; }
runner()  { compose exec -T test-runner /opt/e2e/runner.sh "$@"; }
srv_sql() { compose exec -T mayfly-server sqlite3 "/data/mayfly.db" "$1" 2>/dev/null | tr -d '\r'; }

cleanup() {
  compose logs --no-color > "$ART/compose.failures.log" 2>&1 || true
  if [ "${MAYFLY_KEEP_UP:-0}" = "1" ]; then
    log "MAYFLY_KEEP_UP=1 — leaving the stack up"
  else
    log "tearing down (down -v)"
    compose down -v --remove-orphans >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

# bring_control_plane : fresh slate + control plane healthy (no managed-host).
bring_control_plane() {
  compose down -v --remove-orphans >/dev/null 2>&1 || true
  compose up -d mock-github mayfly-server test-runner >/dev/null 2>&1 \
    || die "compose up (control plane) failed"
  poll_until 90  3 service_healthy mock-github   || die "mock-github unhealthy"
  poll_until 180 3 service_healthy mayfly-server || die "mayfly-server unhealthy"
}

mint_token() {
  local t; t="$(runner mint 2>>"$ART/failures-mint.log" | tr -d '\r\n')"
  case "$t" in mf_enroll_*) printf '%s' "$t" ;; *) return 1 ;; esac
}

synced_gen() { srv_sql 'SELECT COALESCE(MAX(synced_generation),0) FROM machines'; }

# =============================================================================
# Phase 0 — clean slate + build (once)
# =============================================================================
log "failures: removing any prior stack (down -v)"
compose down -v --remove-orphans >/dev/null 2>&1 || true
if [ "${MAYFLY_SKIP_BUILD:-0}" != "1" ]; then
  log "building images"
  "$SCRIPTS/build.sh" >/dev/null 2>&1 || die "image build failed"
fi

# #############################################################################
# GROUP A — healthy converged host: D3 cert-validation, D5 recovery, D6 network,
#           D4 helper negatives (drift is destructive, so it runs LAST).
# #############################################################################
log "── GROUP A: healthy host (D3 cert validation, D5 recovery, D6 network, D4 helper) ──"
bring_control_plane
TOKEN="$(mint_token)" || die "failed to mint enrollment token"
export MAYFLY_INJECT_RELOAD_FAIL=0
export MAYFLY_AGENT_ENROLLMENT_TOKEN="$TOKEN"
compose up -d managed-host >/dev/null 2>&1 || die "compose up managed-host failed"
poll_until 150 3 service_healthy managed-host || die "managed-host unhealthy"
poll_until 90 2 mhost '[ -f /var/lib/mayfly/identity/machine.json ]' || log "WARN: identity not seen"
poll_until 90 2 mhost 'grep -Eq "\"current_generation\": *[1-9]" /var/lib/mayfly/runtime_status.json' || log "WARN: generation not applied"
poll_until 90 2 mhost '[ -s /etc/ssh/mayfly/trusted_user_ca_keys ]' || log "WARN: trusted CA not present"
poll_until 60 2 bash -c "[ \"\$(cd '$INTEGRATION_DIR' && docker compose exec -T mayfly-server sqlite3 /data/mayfly.db 'SELECT COALESCE(MAX(synced_generation),0) FROM machines' 2>/dev/null | tr -d '\r')\" -ge 1 ]" || log "WARN: synced_generation not seen"

MID_BEFORE="$(srv_sql 'SELECT machine_id FROM machines LIMIT 1')"
GEN_BEFORE="$(synced_gen)"

# --- D3 certificate validation failures --------------------------------------
log "D3: certificate validation failures"
assert        "D3.0 valid cert SSH login succeeds (control)"        runner ssh-login
assert        "D3.1 wrong-principal cert is rejected"               runner expect-ssh-fail-principal mayfly-intruder
assert        "D3.2 untrusted-CA cert is rejected"                  runner expect-ssh-fail-wrongca
assert        "D3.3 expired cert is rejected"                       runner expect-ssh-fail-expired

# --- D5 runtime restart recovery ---------------------------------------------
log "D5: runtime restart recovery (managed-host, then mayfly-server)"
compose restart managed-host >/dev/null 2>&1
poll_until 150 3 service_healthy managed-host || log "WARN: managed-host unhealthy after restart"
poll_until 90 2 mhost 'grep -Eq "\"last_heartbeat_ok\": *true" /var/lib/mayfly/runtime_status.json' || log "WARN: heartbeat not ok after restart"
MID_AFTER_HOST="$(compose exec -T managed-host python3 -c 'import json;print(json.load(open("/var/lib/mayfly/identity/machine.json"))["machine_id"])' 2>/dev/null | tr -d '\r')"
assert_eq     "D5.1 identity persists across host restart"          "$MID_BEFORE" "$MID_AFTER_HOST"
assert        "D5.2 generation persists across host restart"        mhost 'grep -Eq "\"current_generation\": *[1-9]" /var/lib/mayfly/runtime_status.json'
assert        "D5.3 trusted CA persists across host restart"        mhost '[ -s /etc/ssh/mayfly/trusted_user_ca_keys ]'
assert        "D5.4 SSH still succeeds after host restart"          runner ssh-login

compose restart mayfly-server >/dev/null 2>&1
poll_until 180 3 service_healthy mayfly-server || log "WARN: server unhealthy after restart"
poll_until 90 2 mhost 'grep -Eq "\"last_heartbeat_ok\": *true" /var/lib/mayfly/runtime_status.json' || log "WARN: heartbeat not re-established after server restart"
assert        "D5.5 agent re-converges after server restart"        mhost 'grep -Eq "\"last_heartbeat_ok\": *true" /var/lib/mayfly/runtime_status.json'
assert        "D5.6 SSH still succeeds after server restart"        runner ssh-login
assert_eq     "D5.7 server generation not regressed after restart"  "$GEN_BEFORE" "$(synced_gen)"

# --- D6 network partition ----------------------------------------------------
log "D6: network partition (disconnect server, then reconnect)"
SRV_CID="$(compose ps -q mayfly-server)"
NET="$(docker inspect "$SRV_CID" -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' 2>/dev/null | awk '{print $1}')"
if [ -n "$SRV_CID" ] && [ -n "$NET" ]; then
  docker network disconnect "$NET" "$SRV_CID" >/dev/null 2>&1
  # Agent must keep running (not crash) and start reporting heartbeat failures.
  # The first failure is bounded by the agent's 30s request timeout (a stale
  # keep-alive connection blocks until then), so poll with comfortable margin.
  assert      "D6.1 agent survives partition (container still running)" \
              bash -c "[ \"\$(cd '$INTEGRATION_DIR' && docker compose ps --format json managed-host | jq -r 'select(.Service==\"managed-host\").State' | head -n1)\" = running ]"
  poll_until 95 3 mhost 'grep -Eq "\"last_heartbeat_ok\": *false" /var/lib/mayfly/runtime_status.json'
  assert      "D6.2 heartbeat fails during partition"                 mhost 'grep -Eq "\"last_heartbeat_ok\": *false" /var/lib/mayfly/runtime_status.json'
  docker network connect --alias mayfly-server "$NET" "$SRV_CID" >/dev/null 2>&1
  poll_until 180 3 service_healthy mayfly-server || log "WARN: server unhealthy after reconnect"
  poll_until 60 2 mhost 'grep -Eq "\"last_heartbeat_ok\": *true" /var/lib/mayfly/runtime_status.json'
  assert      "D6.3 agent auto-converges after reconnect"            mhost 'grep -Eq "\"last_heartbeat_ok\": *true" /var/lib/mayfly/runtime_status.json'
  assert      "D6.4 SSH succeeds after reconnect"                    runner ssh-login
else
  RESULTS+=("FAIL  D6 network partition (could not resolve server container/network)"); FAIL=$((FAIL+1))
fi

# --- D4 helper live negatives (drift corrupts state; keep LAST) --------------
log "D4: helper live negatives (bad token, VerifyState drift)"
assert        "D4.1 helper rejects an invalid capability token"     mhost 'python3 /usr/local/bin/helper-ping.py bad_token'
assert        "D4.2 VerifyState passes on a healthy host (control)" mhost 'python3 /usr/local/bin/helper-ping.py verify_state'
mhost 'printf "this-is-not-a-valid-ca-key-line\n" >> /etc/ssh/mayfly/trusted_user_ca_keys' >/dev/null 2>&1
assert_fail   "D4.3 VerifyState detects TrustedUserCAKeys drift"    mhost 'python3 /usr/local/bin/helper-ping.py verify_state'

compose logs --no-color managed-host > "$ART/managed-host.failures-A.log" 2>&1 || true

# #############################################################################
# GROUP B — invalid enrollment token: pre-apply deny + enrollment failure (D2).
# #############################################################################
log "── GROUP B: invalid enrollment token (D2 pre-apply deny + enrollment failure) ──"
bring_control_plane
export MAYFLY_INJECT_RELOAD_FAIL=0
export MAYFLY_AGENT_ENROLLMENT_TOKEN="mf_enroll_bogus_unregistered_00000000000000000000"
compose up -d managed-host >/dev/null 2>&1 || die "compose up managed-host (group B) failed"
poll_until 150 3 service_healthy managed-host || die "managed-host (group B) unhealthy"
# Give the agent time to ATTEMPT (and fail) enrollment, bounded by log evidence.
poll_until 40 2 bash -c "cd '$INTEGRATION_DIR' && docker compose logs --no-color managed-host 2>/dev/null | grep -Eqi 'enroll'" || log "WARN: no enrollment attempt logged"

assert        "D2.1 agent stays alive on enroll failure (retrying)" \
              bash -c "[ \"\$(cd '$INTEGRATION_DIR' && docker compose ps --format json managed-host | jq -r 'select(.Service==\"managed-host\").State' | head -n1)\" = running ]"
assert        "D2.2 identity is NEVER persisted on enroll failure"  mhost '[ ! -e /var/lib/mayfly/identity/machine.json ]'
assert_eq     "D2.3 server registers no machine"                    "0" "$(srv_sql 'SELECT COUNT(*) FROM machines')"
assert        "D2.4 no TrustedUserCAKeys before apply"              mhost '[ ! -s /etc/ssh/mayfly/trusted_user_ca_keys ]'
assert        "D2.5 cert SSH login FAILS before any apply"          runner expect-ssh-fail
compose logs --no-color managed-host > "$ART/managed-host.failures-B.log" 2>&1 || true

# #############################################################################
# GROUP C — injected reload failure: fail-closed rollback (D1).
# #############################################################################
log "── GROUP C: injected reload failure (D1 fail-closed rollback) ──"
bring_control_plane
TOKEN="$(mint_token)" || die "failed to mint enrollment token (group C)"
export MAYFLY_INJECT_RELOAD_FAIL=1
export MAYFLY_AGENT_ENROLLMENT_TOKEN="$TOKEN"
compose up -d managed-host >/dev/null 2>&1 || die "compose up managed-host (group C) failed"
poll_until 150 3 service_healthy managed-host || die "managed-host (group C) unhealthy"
# Enrollment succeeds; only the privileged APPLY fails (and rolls back).
poll_until 90 2 mhost '[ -f /var/lib/mayfly/identity/machine.json ]' || log "WARN: identity not seen (group C)"
ROLLBACK_MSG='helper rejected CA bundle apply and restored the previous bundle'
poll_until 90 3 bash -c "cd '$INTEGRATION_DIR' && docker compose logs --no-color managed-host 2>/dev/null | grep -Fq '$ROLLBACK_MSG'" || log "WARN: rollback log not seen (group C)"
# Let the server record the rollback ack.
poll_until 40 3 bash -c "[ \"\$(cd '$INTEGRATION_DIR' && docker compose exec -T mayfly-server sqlite3 /data/mayfly.db \"SELECT COUNT(*) FROM audit_log WHERE event_type='bundle.rollback'\" 2>/dev/null | tr -d '\r')\" -ge 1 ]" || log "WARN: bundle.rollback audit not seen"

compose logs --no-color managed-host > "$ART/managed-host.failures-C.log" 2>&1 || true

assert        "D1.1 identity persisted (enrollment succeeded)"      mhost '[ -s /var/lib/mayfly/identity/machine.json ]'
assert        "D1.2 helper rolled back the failed apply"            grep -Fq "$ROLLBACK_MSG" "$ART/managed-host.failures-C.log"
assert        "D1.3 no partial write: TrustedUserCAKeys absent/empty" mhost '[ ! -s /etc/ssh/mayfly/trusted_user_ca_keys ]'
assert        "D1.4 agent generation did NOT advance"               mhost '! grep -Eq "\"current_generation\": *[1-9]" /var/lib/mayfly/runtime_status.json'
assert_eq     "D1.5 server synced_generation did NOT advance"       "0" "$(synced_gen)"
assert_ge     "D1.6 rollback recorded in audit chain"               "$(srv_sql "SELECT COUNT(*) FROM audit_log WHERE event_type='bundle.rollback'")" 1
assert        "D1.7 fail-closed: cert SSH login FAILS after rollback" runner expect-ssh-fail

# =============================================================================
# Results
# =============================================================================
{
  echo "{"
  echo "  \"passed\": ${PASS},"
  echo "  \"failed\": ${FAIL}"
  echo "}"
} > "$ART/failures-summary.json"

echo
echo "==================== 010D failure-injection results ===================="
for r in "${RESULTS[@]}"; do echo "  $r"; done
echo "  -> $PASS passed, $FAIL failed"
echo "  artifacts: $ART (failures-summary.json, managed-host.failures-*.log)"
echo "======================================================================="
[ "$FAIL" -eq 0 ]
