#!/usr/bin/env bash
# Milestone 010E — installer validation against a real systemd Linux host.
#
# Boots a BARE Debian + systemd PID-1 host (no Mayfly preinstalled) and runs the
# repos' REAL deploy/install.sh + deploy/uninstall.sh to prove a production
# install behaves correctly: fresh install, idempotent re-install, uninstall
# (state-preserving), reinstall-after-preserve, and uninstall --purge.
#
# Standalone Docker (not compose) so it never perturbs the integration stack.
# Requires cgroup v2 + CAP_SYS_ADMIN (same host requirement as systemd.sh).
#
# Usage: tests/install.sh
#   MAYFLY_SKIP_BUILD=1   reuse the already-built install-host image
set -uo pipefail
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(cd "$TESTS_DIR/../scripts" && pwd)"
# shellcheck source=../scripts/lib.sh
source "$SCRIPTS/lib.sh"
set +e

REPO_ROOT="$(cd "$INTEGRATION_DIR/.." && pwd)"
IMG="mayfly-int-install-host:dev"
CNAME="mayfly-install-host"
ART="$INTEGRATION_DIR/artifacts"; mkdir -p "$ART"

PASS=0; FAIL=0; RESULTS=()
assert()    { local n="$1"; shift; if "$@" >/dev/null 2>&1; then RESULTS+=("PASS  $n"); PASS=$((PASS+1)); else RESULTS+=("FAIL  $n"); FAIL=$((FAIL+1)); log "ASSERT FAILED: $n"; fi; }
assert_fail(){ local n="$1"; shift; if "$@" >/dev/null 2>&1; then RESULTS+=("FAIL  $n (unexpected success)"); FAIL=$((FAIL+1)); log "ASSERT FAILED: $n"; else RESULTS+=("PASS  $n"); PASS=$((PASS+1)); fi; }
assert_eq() { local n="$1" e="$2" a="$3"; if [ "$e" = "$a" ]; then RESULTS+=("PASS  $n"); PASS=$((PASS+1)); else RESULTS+=("FAIL  $n (want '$e' got '$a')"); FAIL=$((FAIL+1)); log "ASSERT FAILED: $n (want '$e' got '$a')"; fi; }

dx()       { docker exec "$CNAME" bash -c "$1"; }
dstat()    { docker exec "$CNAME" stat -c "%a %U %G" "$1" 2>/dev/null | tr -d '\r'; }
isactive() { docker exec "$CNAME" systemctl is-active --quiet "$1"; }
unit_file(){ docker exec "$CNAME" test -f "/etc/systemd/system/$1"; }
streq()    { [ "$1" = "$2" ]; }

INSTALL_HELPER='cd /opt/mayfly/helper-deploy && MAYFLY_SKIP_CHECKSUM=1 ./install.sh'
INSTALL_AGENT='cd /opt/mayfly/agent-deploy && MAYFLY_SKIP_CHECKSUM=1 MAYFLY_SERVER_URL=https://mayfly.invalid:8443 MAYFLY_MACHINE_ID=install-host ./install.sh'

cleanup() {
  docker logs "$CNAME" > "$ART/install-host.log" 2>&1 || true
  docker rm -f "$CNAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# --- build + boot -------------------------------------------------------------
if [ "${MAYFLY_SKIP_BUILD:-0}" != "1" ]; then
  log "building install-host image (bare systemd, no Mayfly preinstalled)"
  ( cd "$REPO_ROOT" && docker build -f mayfly-integration/docker/install-host/Dockerfile -t "$IMG" . ) >/dev/null 2>&1 \
    || die "install-host image build failed"
fi
docker rm -f "$CNAME" >/dev/null 2>&1 || true
log "booting bare systemd host"
# SYS_ADMIN: per-unit mount-namespace sandboxing. SETPCAP: lets systemd (PID 1)
# drop the agent unit's capability bounding set (CapabilityBoundingSet=); without
# it the agent fails with status=218/CAPABILITIES (a container-only requirement —
# real PID 1 holds CAP_SETPCAP intrinsically).
docker run -d --name "$CNAME" --cgroupns=host \
  --tmpfs /run --tmpfs /run/lock -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  --cap-add SYS_ADMIN --cap-add SETPCAP "$IMG" >/dev/null 2>&1 || die "could not start install-host"
poll_until 60 3 docker exec "$CNAME" bash -c 'systemctl is-system-running 2>/dev/null | grep -Eq "running|degraded"' \
  || die "systemd did not boot in install-host — host likely lacks cgroup v2 / CAP_SYS_ADMIN (R-INT-3)"

# Test scaffolding: a real operator supplies the agent an enrollment token
# out-of-band (env-only; never in config.toml). There is no control plane in this
# installer-mechanics test, so we inject a well-formed dummy token via a unit
# drop-in. With it the agent enters its retryable enrollment-backoff loop and
# stays active (against the unreachable mayfly.invalid), instead of fail-closing
# on a missing token. This is NOT part of the production install.
docker exec "$CNAME" bash -c 'mkdir -p /etc/systemd/system/mayfly-agent.service.d && printf "[Service]\nEnvironment=MAYFLY_AGENT_ENROLLMENT_TOKEN=mf_enroll_dummytokendummytokendummytokendummytoken\n" > /etc/systemd/system/mayfly-agent.service.d/10-test-token.conf' >/dev/null 2>&1

# --- A: clean pre-state -------------------------------------------------------
log "A: clean pre-state (nothing installed)"
assert      "I0 systemd is PID 1"                    streq "$(docker exec "$CNAME" ps -p 1 -o comm= 2>/dev/null)" systemd
assert_fail "I1 helper unit absent before install"   unit_file mayfly-helper.service
assert_fail "I2 mayfly user absent before install"   dx 'getent passwd mayfly'

# --- B: fresh install (helper FIRST, then agent) ------------------------------
log "B: fresh install"
dx "$INSTALL_HELPER" >"$ART/install-helper.log" 2>&1
poll_until 20 2 isactive mayfly-helper.service
assert      "I3 helper install.sh -> active"         isactive mayfly-helper.service
assert      "I4 mayfly user+group created"           dx 'getent passwd mayfly && getent group mayfly'
assert_eq   "I5 token 0640 root:mayfly"              "640 root mayfly" "$(dstat /etc/mayfly-agent/helper.token)"
assert      "I6 helper socket present"               dx '[ -S /run/mayfly/helper.sock ]'
assert      "I7 sshd drop-in installed"              dx '[ -f /etc/ssh/sshd_config.d/90-mayfly.conf ]'
dx "$INSTALL_AGENT" >"$ART/install-agent.log" 2>&1
poll_until 20 2 isactive mayfly-agent.service
assert      "I8 agent install.sh -> active"          isactive mayfly-agent.service
assert      "I9 agent config.toml present"           dx '[ -f /etc/mayfly-agent/config.toml ]'
TOK1="$(dx 'cat /etc/mayfly-agent/helper.token' 2>/dev/null | tr -d '\r\n')"

# --- C: idempotent repeated install ------------------------------------------
log "C: repeated install (idempotency)"
dx "$INSTALL_HELPER" >>"$ART/install-helper.log" 2>&1
dx "$INSTALL_AGENT"  >>"$ART/install-agent.log"  2>&1
assert      "I10 helper still active (idempotent)"   isactive mayfly-helper.service
assert      "I11 agent still active (idempotent)"    isactive mayfly-agent.service
assert_eq   "I12 token unchanged across re-install"  "$TOK1" "$(dx 'cat /etc/mayfly-agent/helper.token' | tr -d '\r\n')"

# --- D: uninstall (state-preserving) -----------------------------------------
log "D: uninstall (preserving state)"
dx 'cd /opt/mayfly/agent-deploy  && ./uninstall.sh'  >"$ART/uninstall-agent.log"  2>&1
dx 'cd /opt/mayfly/helper-deploy && ./uninstall.sh'  >"$ART/uninstall-helper.log" 2>&1
assert_fail "I13 agent unit removed"                 unit_file mayfly-agent.service
assert_fail "I14 helper unit removed"                unit_file mayfly-helper.service
assert_fail "I15 agent binary removed"               dx '[ -e /usr/local/bin/mayfly-agent ]'
assert_fail "I16 helper binary removed"              dx '[ -e /usr/local/sbin/mayfly-helper ]'
assert      "I17 state preserved (/var/lib/mayfly)"  dx '[ -d /var/lib/mayfly ]'
assert      "I18 token preserved"                    dx '[ -s /etc/mayfly-agent/helper.token ]'
assert      "I19 SSH trust drop-in preserved"        dx '[ -f /etc/ssh/sshd_config.d/90-mayfly.conf ]'

# --- D2: reinstall after preserve --------------------------------------------
log "D2: reinstall after state-preserving uninstall"
dx "$INSTALL_HELPER" >>"$ART/install-helper.log" 2>&1
dx "$INSTALL_AGENT"  >>"$ART/install-agent.log"  2>&1
poll_until 20 2 isactive mayfly-agent.service
assert      "I20 helper active after reinstall"      isactive mayfly-helper.service
assert      "I21 agent active after reinstall"       isactive mayfly-agent.service
assert_eq   "I22 token preserved across uninstall+reinstall" "$TOK1" "$(dx 'cat /etc/mayfly-agent/helper.token' | tr -d '\r\n')"

# --- E: uninstall --purge -----------------------------------------------------
log "E: uninstall --purge"
dx 'cd /opt/mayfly/agent-deploy  && ./uninstall.sh --purge'  >>"$ART/uninstall-agent.log"  2>&1
dx 'cd /opt/mayfly/helper-deploy && ./uninstall.sh --purge'  >>"$ART/uninstall-helper.log" 2>&1
assert_fail "I23 state purged (/var/lib/mayfly gone)" dx '[ -e /var/lib/mayfly ]'
assert_fail "I24 config dir purged (/etc/mayfly-agent gone)" dx '[ -e /etc/mayfly-agent ]'
assert_fail "I25 mayfly user purged"                 dx 'getent passwd mayfly'
assert_fail "I26 SSH CA dir purged"                  dx '[ -e /etc/ssh/mayfly ]'
assert_fail "I27 drop-in purged"                     dx '[ -e /etc/ssh/sshd_config.d/90-mayfly.conf ]'

# --- results ------------------------------------------------------------------
printf '{\n  "passed": %d,\n  "failed": %d\n}\n' "$PASS" "$FAIL" > "$ART/install-summary.json"
echo
echo "==================== 010E installer-validation results ===================="
for r in "${RESULTS[@]}"; do echo "  $r"; done
echo "  -> $PASS passed, $FAIL failed"
echo "=========================================================================="
[ "$FAIL" -eq 0 ]
