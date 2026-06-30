#!/usr/bin/env bash
# Milestone 010C — end-to-end happy-path proof on the integration environment.
#
# Proves the complete Mayfly lifecycle, deterministically and automatically:
#
#   operator authenticates (mock GitHub device flow)
#     -> mints an enrollment token (server admin API; closes BL-007)
#       -> managed-host enrolls, persists identity, heartbeats
#         -> server serves a signed CA bundle
#           -> agent verifies (pin/signature/generation) + delegates to helper
#             -> helper atomically installs TrustedUserCAKeys, sshd -t, reload
#               -> agent ACKs; server records the rollout
#                 -> engineer issues a real SSH user certificate
#                   -> SSH login to the managed host succeeds with ONLY that cert
#
# Staged bring-up (the control plane comes up first so the token can be minted
# BEFORE the agent starts), then 16 explicit assertions. No failure injection
# (that is 010D). No arbitrary sleeps: every wait is a bounded predicate poll.
#
# Usage: tests/e2e.sh
#   MAYFLY_SKIP_BUILD=1   reuse already-built images
#   MAYFLY_KEEP_UP=1      skip teardown (leave the stack up for inspection)
set -uo pipefail
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(cd "$TESTS_DIR/../scripts" && pwd)"
# shellcheck source=../scripts/lib.sh
source "$SCRIPTS/lib.sh"
# The assertion harness manages failures explicitly; do not abort on first error.
set +e

ART="$INTEGRATION_DIR/artifacts"
mkdir -p "$ART"
EXPECTED_USER="${MAYFLY_INTEGRATION_USER:-integration-bot}"

PASS=0; FAIL=0; RESULTS=()

# assert <name> <cmd...> : PASS iff the command succeeds.
assert() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then
    RESULTS+=("PASS  $name"); PASS=$((PASS+1))
  else
    RESULTS+=("FAIL  $name"); FAIL=$((FAIL+1)); log "ASSERT FAILED: $name"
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
# Read-only scalar query against the server's SQLite DB (sqlite3 added in 010C).
srv_sql() { compose exec -T mayfly-server sqlite3 "/data/mayfly.db" "$1" 2>/dev/null | tr -d '\r'; }

cleanup() {
  log "collecting service logs into artifacts/"
  compose logs --no-color > "$ART/compose.e2e.log" 2>&1 || true
  if [ "${MAYFLY_KEEP_UP:-0}" = "1" ]; then
    log "MAYFLY_KEEP_UP=1 — leaving the stack up"
  else
    log "tearing down (down -v)"
    compose down -v --remove-orphans >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

# =============================================================================
# Phase 0 — clean slate + build
# =============================================================================
log "e2e: removing any prior stack (down -v)"
compose down -v --remove-orphans >/dev/null 2>&1 || true

if [ "${MAYFLY_SKIP_BUILD:-0}" != "1" ]; then
  log "building images"
  "$SCRIPTS/build.sh" >/dev/null 2>&1 || die "image build failed (see scripts/build.sh)"
else
  "$SCRIPTS/bootstrap.sh" >/dev/null 2>&1 || true
fi

# =============================================================================
# Phase 1 — bring up the control plane (NOT managed-host yet)
# =============================================================================
log "starting control plane: mock-github, mayfly-server, test-runner"
compose up -d mock-github mayfly-server test-runner >/dev/null 2>&1 \
  || die "compose up (control plane) failed"
poll_until 90  3 service_healthy mock-github   || die "mock-github did not become healthy"
poll_until 150 3 service_healthy mayfly-server || die "mayfly-server did not become healthy"
log "control plane healthy"

# =============================================================================
# Phase 2 — operator mints an enrollment token (authenticated admin API)
# =============================================================================
log "minting enrollment token via the GitHub-authenticated admin API"
TOKEN="$(runner mint 2>"$ART/mint.log" | tr -d '\r\n')"
[ -n "$TOKEN" ] || { cat "$ART/mint.log" >&2; die "failed to mint enrollment token"; }
case "$TOKEN" in mf_enroll_*) ;; *) die "minted token has unexpected shape" ;; esac
log "enrollment token minted"

# =============================================================================
# Phase 3 — enroll the managed host with the minted token
# =============================================================================
log "bringing up managed-host with the freshly minted token"
export MAYFLY_AGENT_ENROLLMENT_TOKEN="$TOKEN"
compose up -d managed-host >/dev/null 2>&1 || die "compose up managed-host failed"
poll_until 150 3 service_healthy managed-host || die "managed-host did not become healthy"

# =============================================================================
# Phase 4 — wait for convergence (deterministic predicate polls, no sleeps)
# =============================================================================
log "waiting for agent convergence (identity, applied generation, trusted CA keys)"
poll_until 90 2 mhost '[ -f /var/lib/mayfly/identity/machine.json ]' \
  || log "WARN: identity record not observed before timeout"
poll_until 90 2 mhost 'grep -Eq "\"current_generation\": *[1-9]" /var/lib/mayfly/runtime_status.json' \
  || log "WARN: applied generation not observed before timeout"
poll_until 90 2 mhost '[ -s /etc/ssh/mayfly/trusted_user_ca_keys ]' \
  || log "WARN: trusted_user_ca_keys not observed before timeout"
# Server-side: the ACK has landed when synced_generation is set for the machine.
poll_until 60 2 bash -c '[ "$(cd "'"$INTEGRATION_DIR"'" && docker compose exec -T mayfly-server sqlite3 /data/mayfly.db "SELECT COALESCE(MAX(synced_generation),0) FROM machines" 2>/dev/null | tr -d "\r")" -ge 1 ]' \
  || log "WARN: server synced_generation not observed before timeout"

# Snapshot managed-host logs (helper apply/reload evidence lives here).
compose logs --no-color managed-host > "$ART/managed-host.e2e.log" 2>&1 || true

# =============================================================================
# Phase 5 — issue a real certificate and SSH in using ONLY that certificate
# =============================================================================
log "issuing an SSH user certificate and logging into the managed host"
runner ssh-login > "$ART/ssh-session.log" 2>&1
SSH_RC=$?
sed 's/^/    [ssh] /' "$ART/ssh-session.log" >&2 || true

log "querying the fleet rollout status (admin API)"
runner fleet-status > "$ART/fleet-status.json" 2>/dev/null

# =============================================================================
# Phase 6 — assertions (16 required checks)
# =============================================================================
log "evaluating assertions"

# Gather values once.
MACHINE_COUNT="$(srv_sql 'SELECT COUNT(*) FROM machines')"
MID_DB="$(srv_sql 'SELECT machine_id FROM machines LIMIT 1')"
MID_DISK="$(compose exec -T managed-host python3 -c 'import json;print(json.load(open("/var/lib/mayfly/identity/machine.json"))["machine_id"])' 2>/dev/null | tr -d '\r')"
LAST_SEEN_COUNT="$(srv_sql "SELECT COUNT(*) FROM machines WHERE last_seen IS NOT NULL")"
SYNCED_GEN="$(srv_sql 'SELECT COALESCE(MAX(synced_generation),0) FROM machines')"
AUDIT_DOWNLOADED="$(srv_sql "SELECT COUNT(*) FROM audit_log WHERE event_type='bundle.downloaded'")"
AUDIT_APPLIED="$(srv_sql "SELECT COUNT(*) FROM audit_log WHERE event_type='bundle.applied'")"
AUDIT_ISSUED="$(srv_sql "SELECT COUNT(*) FROM audit_log WHERE event_type='certificate.issued'")"
AUDIT_PRINCIPAL="$(srv_sql "SELECT COUNT(*) FROM audit_log WHERE event_type='certificate.issued' AND metadata LIKE '%\"principal\":\"${EXPECTED_USER}\"%'")"
AUDIT_TOTAL="$(srv_sql 'SELECT COUNT(*) FROM audit_log')"
# Chain integrity: zero gaps in chain_position (genesis at 1, strictly contiguous).
AUDIT_GAPS="$(srv_sql 'SELECT COUNT(*) FROM audit_log a WHERE a.chain_position > (SELECT MIN(chain_position) FROM audit_log) AND NOT EXISTS (SELECT 1 FROM audit_log b WHERE b.chain_position = a.chain_position - 1)')"

#  1. enrollment completed
assert_ge "1. enrollment completed (>=1 machine registered)" "$MACHINE_COUNT" 1
#  2. identity persisted (agent's on-disk machine_id matches the server's)
assert "2. identity persisted (machine.json present)" mhost '[ -s /var/lib/mayfly/identity/machine.json ]'
assert_eq "2. identity persisted (disk machine_id == server)" "$MID_DB" "$MID_DISK"
#  3. heartbeat accepted (agent recorded success AND server saw the machine)
assert "3. heartbeat accepted (agent runtime_status ok)" \
  mhost 'grep -Eq "\"last_heartbeat_ok\": *true" /var/lib/mayfly/runtime_status.json'
assert_ge "3. heartbeat accepted (server last_seen set)" "$LAST_SEEN_COUNT" 1
#  4. bundle downloaded
assert_ge "4. bundle downloaded (audit event present)" "$AUDIT_DOWNLOADED" 1
#  5. bundle signature valid (TOFU pin established; agent only applies post-verify)
assert "5. bundle signature valid (signing-key pin present)" \
  mhost '[ -s /var/lib/mayfly/bundle_signing_key.pub ]'
assert "5. bundle signature valid (generation applied)" \
  mhost 'grep -Eq "\"current_generation\": *[1-9]" /var/lib/mayfly/runtime_status.json'
#  6. helper received apply request (helper logged the apply)
assert "6. helper received apply request" \
  grep -q "applied new TrustedUserCAKeys and reloaded sshd" "$ART/managed-host.e2e.log"
#  7. TrustedUserCAKeys updated (contains a CA public key)
assert "7. TrustedUserCAKeys updated" \
  mhost 'grep -q "ssh-ed25519 " /etc/ssh/mayfly/trusted_user_ca_keys'
#  8. sshd configuration valid
assert "8. sshd configuration valid (sshd -t)" mhost '/usr/sbin/sshd -t'
#  9. sshd reload succeeded (part of the helper apply workflow)
assert "9. sshd reload succeeded" \
  grep -q "applied new TrustedUserCAKeys and reloaded sshd" "$ART/managed-host.e2e.log"
# 10. helper VerifyState succeeds
assert "10. helper VerifyState succeeds" \
  mhost 'python3 /usr/local/bin/helper-ping.py verify_state'
# 11. bundle ACK accepted (apply outcome recorded on the server)
assert_ge "11. bundle ACK accepted (audit bundle.applied)" "$AUDIT_APPLIED" 1
# 12. fleet rollout updated (machine synced + rollout API reflects it)
assert_ge "12. fleet rollout updated (synced_generation)" "$SYNCED_GEN" 1
assert "12. fleet rollout updated (admin API rollout)" \
  jq -e '.total_machines >= 1 and .rollout_percentage > 0' "$ART/fleet-status.json"
# 13. certificate issued
assert_ge "13. certificate issued (audit event)" "$AUDIT_ISSUED" 1
assert "13. certificate issued (issuance logged in session)" \
  grep -q "certificate issued: principal=" "$ART/ssh-session.log"
# 14. certificate principal correct
assert_ge "14. certificate principal correct (audit metadata)" "$AUDIT_PRINCIPAL" 1
assert "14. certificate principal correct (== ${EXPECTED_USER})" \
  grep -q "principal=${EXPECTED_USER}" "$ART/ssh-session.log"
# 15. SSH login succeeds — using ONLY the issued certificate
assert_eq "15. SSH login succeeds (exit code)" "0" "$SSH_RC"
assert "15. SSH login succeeds (ran as cert principal)" \
  grep -q "MAYFLY_SSH_OK user=${EXPECTED_USER}" "$ART/ssh-session.log"
assert "15. no public-key authorized_keys present (cert-only)" \
  mhost "[ ! -e /home/${EXPECTED_USER}/.ssh/authorized_keys ]"
# 16. audit chain updated (contiguous + carries the lifecycle events)
assert_eq "16. audit chain updated (no gaps)" "0" "$AUDIT_GAPS"
assert_ge "16. audit chain updated (events recorded)" "$AUDIT_TOTAL" 5
for ev in auth.device_authorized machine.enrollment_token.minted machine.enrolled \
          bundle.downloaded bundle.applied certificate.issued; do
  n="$(srv_sql "SELECT COUNT(*) FROM audit_log WHERE event_type='$ev'")"
  assert_ge "16. audit chain has '$ev'" "$n" 1
done

# =============================================================================
# Results
# =============================================================================
{
  echo "{"
  echo "  \"machine_count\": ${MACHINE_COUNT:-0},"
  echo "  \"synced_generation\": ${SYNCED_GEN:-0},"
  echo "  \"audit_total\": ${AUDIT_TOTAL:-0},"
  echo "  \"ssh_login_rc\": ${SSH_RC},"
  echo "  \"passed\": ${PASS},"
  echo "  \"failed\": ${FAIL}"
  echo "}"
} > "$ART/e2e-summary.json"

echo
echo "==================== 010C end-to-end happy-path results ===================="
for r in "${RESULTS[@]}"; do echo "  $r"; done
echo "  -> $PASS passed, $FAIL failed"
echo "  artifacts: $ART (ssh-session.log, fleet-status.json, e2e-summary.json, *.e2e.log)"
echo "==========================================================================="
[ "$FAIL" -eq 0 ]
