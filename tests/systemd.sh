#!/usr/bin/env bash
# Milestone 010E — production-fidelity (systemd) validation suite.
#
# Boots the managed-host with a REAL systemd as PID 1 (cgroup v2 + journald +
# real service management) and the REAL hardened units from the repos' deploy
# assets, then proves Mayfly behaves correctly as an installed Linux service:
# unit lifecycle, socket lifecycle, effective Linux hardening, service recovery,
# journald logging, filesystem ownership/perms, boot startup, and a multi-cycle
# restart stress — PLUS a full e2e through a REAL `systemctl reload ssh` (the
# path the CI shim only approximated; this closes D-010).
#
# Requires a Linux engine with cgroup v2 + CAP_SYS_ADMIN (works on Docker Desktop
# with `cgroup: host`; see docker-compose.systemd.yml). If systemd cannot boot,
# the suite fails fast with guidance (R-INT-3 / Troubleshooting in the README).
#
# Determinism: predicate polling (lib.sh poll_until), no arbitrary sleeps.
#
# Usage: tests/systemd.sh
#   MAYFLY_SKIP_BUILD=1   reuse the already-built systemd managed-host image
#   MAYFLY_KEEP_UP=1      leave the stack up afterwards for inspection
set -uo pipefail
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(cd "$TESTS_DIR/../scripts" && pwd)"
export MAYFLY_PROFILE=systemd            # every compose call uses the systemd overlay
# shellcheck source=../scripts/lib.sh
source "$SCRIPTS/lib.sh"
set +e

ART="$INTEGRATION_DIR/artifacts"
mkdir -p "$ART"

PASS=0; FAIL=0; RESULTS=()
assert()    { local n="$1"; shift; if "$@" >/dev/null 2>&1; then RESULTS+=("PASS  $n"); PASS=$((PASS+1)); else RESULTS+=("FAIL  $n"); FAIL=$((FAIL+1)); log "ASSERT FAILED: $n"; fi; }
assert_fail(){ local n="$1"; shift; if "$@" >/dev/null 2>&1; then RESULTS+=("FAIL  $n (unexpected success)"); FAIL=$((FAIL+1)); log "ASSERT FAILED: $n"; else RESULTS+=("PASS  $n"); PASS=$((PASS+1)); fi; }
assert_eq() { local n="$1" e="$2" a="$3"; if [ "$e" = "$a" ]; then RESULTS+=("PASS  $n"); PASS=$((PASS+1)); else RESULTS+=("FAIL  $n (want '$e' got '$a')"); FAIL=$((FAIL+1)); log "ASSERT FAILED: $n (want '$e' got '$a')"; fi; }

# Predicate helpers (keep asserts free of fragile inline subshells).
streq()    { [ "$1" = "$2" ]; }
strne()    { [ "$1" != "$2" ]; }
nonempty() { [ -n "$1" ]; }
isempty()  { [ -z "$1" ]; }
has()      { printf '%s' "$1" | grep -q -- "$2"; }
le()       { [ "${1:-0}" -le "${2:-0}" ] 2>/dev/null; }

mhost()   { compose exec -T managed-host bash -c "$1"; }
msc()     { compose exec -T managed-host systemctl "$@"; }
mval()    { compose exec -T managed-host systemctl show "$1" -p "$2" --value 2>/dev/null | tr -d '\r\n'; }
runner()  { compose exec -T test-runner /opt/e2e/runner.sh "$@"; }
srv_sql() { compose exec -T mayfly-server sqlite3 "/data/mayfly.db" "$1" 2>/dev/null | tr -d '\r'; }
synced_gen() { srv_sql 'SELECT COALESCE(MAX(synced_generation),0) FROM machines'; }
helper_ping(){ mhost 'python3 /usr/local/bin/helper-ping.py'; }
ssh_ok()  { runner ssh-login; }

cleanup() {
  compose logs --no-color > "$ART/compose.systemd.log" 2>&1 || true
  mhost 'journalctl --no-pager -o short-iso' > "$ART/managed-host.journal.log" 2>/dev/null || true
  if [ "${MAYFLY_KEEP_UP:-0}" = "1" ]; then log "MAYFLY_KEEP_UP=1 — leaving the stack up";
  else log "tearing down (down -v)"; compose down -v --remove-orphans >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT

# =============================================================================
# Phase 0 — clean slate + build the systemd managed-host image
# =============================================================================
log "systemd: removing any prior stack (down -v)"
compose down -v --remove-orphans >/dev/null 2>&1 || true
if [ "${MAYFLY_SKIP_BUILD:-0}" != "1" ]; then
  log "building systemd-profile images (managed-host = real systemd)"
  compose build managed-host >/dev/null 2>&1 || die "systemd image build failed"
  compose build mock-github mayfly-server test-runner >/dev/null 2>&1 || true
fi

# =============================================================================
# Phase 1 — control plane up, mint token, boot the systemd managed-host
# =============================================================================
log "starting control plane"
compose up -d mock-github mayfly-server test-runner >/dev/null 2>&1 || die "control plane up failed"
poll_until 90  3 service_healthy mock-github   || die "mock-github unhealthy"
poll_until 180 3 service_healthy mayfly-server || die "mayfly-server unhealthy"

log "minting enrollment token"
TOKEN="$(runner mint 2>"$ART/systemd-mint.log" | tr -d '\r\n')"
case "$TOKEN" in mf_enroll_*) ;; *) die "failed to mint enrollment token"; esac

log "booting managed-host under real systemd"
export MAYFLY_AGENT_ENROLLMENT_TOKEN="$TOKEN"
compose up -d managed-host >/dev/null 2>&1 || die "managed-host up failed"

# Gate 0: real systemd actually booted (else this host cannot run the profile).
poll_until 60 3 mhost 'systemctl is-system-running 2>/dev/null | grep -Eq "running|degraded"' \
  || die "systemd did not boot — host likely lacks cgroup v2 / CAP_SYS_ADMIN (R-INT-3); see README Troubleshooting"
poll_until 180 3 service_healthy managed-host || log "WARN: managed-host healthcheck not green"

# Convergence (deterministic predicate polls).
poll_until 90 2 mhost '[ -f /var/lib/mayfly/identity/machine.json ]'  || log "WARN: identity not seen"
poll_until 90 2 mhost 'grep -Eq "\"current_generation\": *[1-9]" /var/lib/mayfly/runtime_status.json' || log "WARN: generation not applied"
poll_until 90 2 mhost '[ -s /etc/ssh/mayfly/trusted_user_ca_keys ]'  || log "WARN: trusted CA not present"
poll_until 60 2 bash -c "[ \"\$(cd '$INTEGRATION_DIR' && MAYFLY_PROFILE=systemd docker compose -f docker-compose.yml -f docker-compose.systemd.yml exec -T mayfly-server sqlite3 /data/mayfly.db 'SELECT COALESCE(MAX(synced_generation),0) FROM machines' 2>/dev/null | tr -d '\r')\" -ge 1 ]" || log "WARN: synced_generation not seen"

MID_BEFORE="$(srv_sql 'SELECT machine_id FROM machines LIMIT 1')"
GEN_BEFORE="$(synced_gen)"

# =============================================================================
# G0 — real-reload e2e: certificate-only SSH login on the systemd profile
# =============================================================================
log "G0: certificate-only SSH login through a REAL systemctl reload (closes D-010)"
assert    "G0.1 systemd is PID 1"                          streq "$(mhost 'ps -p 1 -o comm=' 2>/dev/null)" systemd
assert    "G0.2 system reached running/degraded"           mhost 'systemctl is-system-running 2>/dev/null | grep -Eq "running|degraded"'
assert    "G0.3 helper applied via REAL systemctl reload"  mhost 'journalctl -u mayfly-helper --no-pager 2>/dev/null | grep -q "applied new TrustedUserCAKeys and reloaded sshd"'
assert    "G0.4 certificate-only SSH login succeeds"       ssh_ok

# =============================================================================
# S1 — Systemd unit lifecycle (area 1)
# =============================================================================
log "S1: systemd unit lifecycle"
assert    "S1.1 helper.service active"                     msc is-active --quiet mayfly-helper.service
assert    "S1.2 agent.service active"                      msc is-active --quiet mayfly-agent.service
assert    "S1.3 ssh.service active"                        msc is-active --quiet ssh.service
assert_eq "S1.4 provision oneshot exited cleanly"          "exited"     "$(mval mayfly-provision.service SubState)"
assert    "S1.5 helper is enabled"                         msc is-enabled --quiet mayfly-helper.service
assert    "S1.6 agent is enabled"                          msc is-enabled --quiet mayfly-agent.service
assert    "S1.7 ordering: agent After=helper declared"     has "$(mval mayfly-agent.service After)"  mayfly-helper.service
assert    "S1.8 ordering: helper Before=agent declared"    has "$(mval mayfly-helper.service Before)" mayfly-agent.service
assert    "S1.9 startup order: helper active before agent" le "$(mval mayfly-helper.service ActiveEnterTimestampMonotonic)" "$(mval mayfly-agent.service ActiveEnterTimestampMonotonic)"
assert_eq "S1.10 helper Restart policy"                    "on-failure" "$(mval mayfly-helper.service Restart)"
assert_eq "S1.11 helper RestartSec"                        "2s"         "$(mval mayfly-helper.service RestartUSec)"
assert_eq "S1.12 agent Restart policy"                     "on-failure" "$(mval mayfly-agent.service Restart)"
assert_eq "S1.13 agent RestartSec"                         "5s"         "$(mval mayfly-agent.service RestartUSec)"
assert    "S1.14 daemon-reload succeeds"                   msc daemon-reload
msc stop mayfly-agent.service >/dev/null 2>&1
assert_fail "S1.15 clean stop -> inactive"                 msc is-active --quiet mayfly-agent.service
msc start mayfly-agent.service >/dev/null 2>&1
poll_until 30 2 msc is-active --quiet mayfly-agent.service
assert    "S1.16 clean start -> active again"              msc is-active --quiet mayfly-agent.service

# =============================================================================
# S2 — Socket lifecycle + helper auto-restart (area 2)
# =============================================================================
log "S2: socket lifecycle + helper auto-restart"
assert_eq "S2.1 socket perms/owner (660 root:mayfly)"      "660 root mayfly" "$(mhost 'stat -c "%a %U %G" /run/mayfly/helper.sock' 2>/dev/null | tr -d '\r')"
PID_BEFORE="$(mval mayfly-helper.service MainPID)"
msc kill --signal=SIGKILL mayfly-helper.service >/dev/null 2>&1
poll_until 30 2 msc is-active --quiet mayfly-helper.service
PID_AFTER="$(mval mayfly-helper.service MainPID)"
assert    "S2.2 helper auto-restarts after SIGKILL"        msc is-active --quiet mayfly-helper.service
assert    "S2.3 helper restarted with a new MainPID"       strne "$PID_BEFORE" "$PID_AFTER"
poll_until 20 2 mhost '[ -S /run/mayfly/helper.sock ]'
assert    "S2.4 socket recreated after restart"            mhost '[ -S /run/mayfly/helper.sock ]'
assert    "S2.5 recreated socket is authenticable"         helper_ping
assert    "S2.6 agent survives helper restart"             msc is-active --quiet mayfly-agent.service
assert    "S2.7 SSH works after helper restart"            ssh_ok

# =============================================================================
# S3 — Linux hardening (area 3): effective sandbox + runtime not broken
# =============================================================================
log "S3: Linux hardening (effective sandbox)"
assert_eq "S3.1 helper NoNewPrivileges"                    "yes"       "$(mval mayfly-helper.service NoNewPrivileges)"
assert_eq "S3.2 helper ProtectSystem"                      "full"      "$(mval mayfly-helper.service ProtectSystem)"
assert_eq "S3.3 helper ProtectHome"                        "yes"       "$(mval mayfly-helper.service ProtectHome)"
assert_eq "S3.4 helper ProtectProc"                        "invisible" "$(mval mayfly-helper.service ProtectProc)"
assert    "S3.5 helper IPAddressDeny=any"                  has "$(mval mayfly-helper.service IPAddressDeny)" "0.0.0.0/0"
assert_eq "S3.6 helper RestrictAddressFamilies=AF_UNIX"    "AF_UNIX"   "$(mval mayfly-helper.service RestrictAddressFamilies)"
assert_eq "S3.7 helper UMask=0077"                         "0077"      "$(mval mayfly-helper.service UMask)"
assert_eq "S3.8 helper KeyringMode=private"                "private"   "$(mval mayfly-helper.service KeyringMode)"
assert_eq "S3.9 helper RemoveIPC=yes"                      "yes"       "$(mval mayfly-helper.service RemoveIPC)"
assert    "S3.10 helper SystemCallFilter active"           nonempty "$(mval mayfly-helper.service SystemCallFilter)"
assert    "S3.11 helper ReadWritePaths includes /etc/ssh"  has "$(mval mayfly-helper.service ReadWritePaths)" /etc/ssh
assert_eq "S3.12 agent ProtectSystem=strict"               "strict"    "$(mval mayfly-agent.service ProtectSystem)"
assert_eq "S3.13 agent PrivateTmp"                         "yes"       "$(mval mayfly-agent.service PrivateTmp)"
assert_eq "S3.14 agent PrivateDevices"                     "yes"       "$(mval mayfly-agent.service PrivateDevices)"
assert    "S3.15 agent CapabilityBoundingSet empty"        isempty "$(mval mayfly-agent.service CapabilityBoundingSet)"
assert    "S3.16 agent RestrictAddressFamilies has AF_INET" has "$(mval mayfly-agent.service RestrictAddressFamilies)" AF_INET
assert    "S3.17 hardening does NOT break runtime (VerifyState ok)" mhost 'python3 /usr/local/bin/helper-ping.py verify_state'

# =============================================================================
# S6 — Logging via journald (area 6)
# =============================================================================
log "S6: journald logging"
assert    "S6.1 helper logs present in journald"           mhost 'journalctl -u mayfly-helper.service --no-pager -n 5 2>/dev/null | grep -q .'
assert    "S6.2 agent logs present in journald"            mhost 'journalctl -u mayfly-agent.service --no-pager -n 5 2>/dev/null | grep -q .'
assert    "S6.3 startup logged"                            mhost 'journalctl -u mayfly-helper.service --no-pager 2>/dev/null | grep -Eqi "listening|started"'
TOKVAL="$(mhost 'cat /etc/mayfly-agent/helper.token' 2>/dev/null | tr -d '\r\n')"
assert    "S6.4 capability token NOT leaked to journald"   bash -c "[ -n '$TOKVAL' ] && ! (cd '$INTEGRATION_DIR' && MAYFLY_PROFILE=systemd docker compose -f docker-compose.yml -f docker-compose.systemd.yml exec -T managed-host journalctl --no-pager 2>/dev/null | grep -Fq '$TOKVAL')"

# =============================================================================
# S7 — Filesystem ownership / permissions (area 7)
# =============================================================================
log "S7: filesystem ownership/permissions"
assert_eq "S7.1 /etc/mayfly-agent (0750 root:mayfly)"      "750 root mayfly"   "$(mhost 'stat -c "%a %U %G" /etc/mayfly-agent' | tr -d '\r')"
assert_eq "S7.2 helper.token (0640 root:mayfly)"           "640 root mayfly"   "$(mhost 'stat -c "%a %U %G" /etc/mayfly-agent/helper.token' | tr -d '\r')"
# The agent's runtime_state::ensure_state_dir intentionally tightens the state
# dir to 0700 (security::MODE_DIR) on every start — stricter than the unit's
# StateDirectoryMode=0750. The hardened code path wins; assert the real behaviour.
assert_eq "S7.3 /var/lib/mayfly (0700 mayfly:mayfly, agent-hardened)" "700 mayfly mayfly" "$(mhost 'stat -c "%a %U %G" /var/lib/mayfly' | tr -d '\r')"
assert_eq "S7.4 /run/mayfly (2750 root:mayfly)"            "2750 root mayfly"  "$(mhost 'stat -c "%a %U %G" /run/mayfly' | tr -d '\r')"
assert    "S7.5 trusted_user_ca_keys present + non-empty"  mhost '[ -s /etc/ssh/mayfly/trusted_user_ca_keys ]'

# =============================================================================
# S4 — Service recovery: restart each service (area 4)
# =============================================================================
log "S4: service recovery (server, agent, helper)"
compose restart mayfly-server >/dev/null 2>&1
poll_until 180 3 service_healthy mayfly-server
poll_until 60 2 mhost 'grep -Eq "\"last_heartbeat_ok\": *true" /var/lib/mayfly/runtime_status.json'
assert    "S4.1 agent re-converges after server restart"   mhost 'grep -Eq "\"last_heartbeat_ok\": *true" /var/lib/mayfly/runtime_status.json'
assert    "S4.2 SSH works after server restart"            ssh_ok
msc restart mayfly-agent.service >/dev/null 2>&1
poll_until 40 2 msc is-active --quiet mayfly-agent.service
assert_eq "S4.3 identity persists across agent restart"    "$MID_BEFORE" "$(srv_sql 'SELECT machine_id FROM machines LIMIT 1')"
assert    "S4.4 SSH works after agent restart"             ssh_ok
msc restart mayfly-helper.service >/dev/null 2>&1
poll_until 30 2 msc is-active --quiet mayfly-helper.service
poll_until 20 2 mhost '[ -S /run/mayfly/helper.sock ]'
assert    "S4.5 helper recovers + socket recreated"        helper_ping
assert    "S4.6 SSH works after helper restart"            ssh_ok
assert_eq "S4.7 no generation regression across recovery"  "$GEN_BEFORE" "$(synced_gen)"

# =============================================================================
# S8 — Boot validation: full host "reboot" (area 8)
# =============================================================================
log "S8: boot validation (managed-host reboot via container restart)"
compose restart managed-host >/dev/null 2>&1
poll_until 60 3 mhost 'systemctl is-system-running 2>/dev/null | grep -Eq "running|degraded"'
poll_until 150 3 service_healthy managed-host || log "WARN: managed-host not healthy after reboot"
assert    "S8.1 helper auto-starts on boot"                msc is-active --quiet mayfly-helper.service
assert    "S8.2 agent auto-starts on boot"                 msc is-active --quiet mayfly-agent.service
assert    "S8.3 helper started before agent on boot"       le "$(mval mayfly-helper.service ActiveEnterTimestampMonotonic)" "$(mval mayfly-agent.service ActiveEnterTimestampMonotonic)"
assert    "S8.4 socket ready after boot"                   mhost '[ -S /run/mayfly/helper.sock ]'
assert    "S8.5 identity recovered after boot"             mhost '[ -s /var/lib/mayfly/identity/machine.json ]'
assert    "S8.6 bundle/generation recovered after boot"    mhost 'grep -Eq "\"current_generation\": *[1-9]" /var/lib/mayfly/runtime_status.json'
assert    "S8.7 SSH remains functional after boot"         ssh_ok

# =============================================================================
# S9 — Stress: multiple restart cycles (area 9)
# =============================================================================
log "S9: restart-cycle stress (x3)"
S9_OK=1
for i in 1 2 3; do
  msc restart mayfly-helper.service >/dev/null 2>&1
  poll_until 30 2 msc is-active --quiet mayfly-helper.service || S9_OK=0
  poll_until 20 2 mhost '[ -S /run/mayfly/helper.sock ]' || S9_OK=0
  msc restart mayfly-agent.service >/dev/null 2>&1
  poll_until 40 2 msc is-active --quiet mayfly-agent.service || S9_OK=0
  socks="$(mhost 'ls /run/mayfly/*.sock 2>/dev/null | wc -l' | tr -d ' \r')"
  zombies="$(mhost 'ps -eo stat 2>/dev/null | grep -c Z' | tr -d ' \r')"
  [ "$socks" = "1" ] || { S9_OK=0; log "cycle $i: unexpected socket count $socks"; }
  [ "$zombies" = "0" ] || { S9_OK=0; log "cycle $i: $zombies zombie process(es)"; }
done
assert    "S9.1 deterministic recovery across 3 cycles"    streq "$S9_OK" 1
assert    "S9.2 helper+agent active after stress"          mhost 'systemctl is-active --quiet mayfly-helper.service && systemctl is-active --quiet mayfly-agent.service'
assert_eq "S9.3 single helper socket; no leaks"            "1" "$(mhost 'ls /run/mayfly/*.sock 2>/dev/null | wc -l' | tr -d ' \r')"
assert    "S9.4 SSH still works after stress"              ssh_ok

# =============================================================================
# Results
# =============================================================================
printf '{\n  "passed": %d,\n  "failed": %d\n}\n' "$PASS" "$FAIL" > "$ART/systemd-summary.json"
echo
echo "==================== 010E systemd-profile results ===================="
for r in "${RESULTS[@]}"; do echo "  $r"; done
echo "  -> $PASS passed, $FAIL failed"
echo "  artifacts: $ART (systemd-summary.json, managed-host.journal.log, compose.systemd.log)"
echo "====================================================================="
[ "$FAIL" -eq 0 ]
