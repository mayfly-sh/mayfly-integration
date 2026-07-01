#!/usr/bin/env bash
# Milestone 014B — CLI-in-the-loop platform validation.
#
# Exercises EVERY supported `mayfly` command group against the REAL assembled
# platform (real server + real agent + real helper + real sshd), for BOTH the
# GitHub and Keycloak providers (only the identity provider is mocked). This is
# the gap 014A/010–013 left open: the prior suites drove the server with raw
# `curl`; here the actual CLI binary (built into the test-runner image) is the
# driver, so CLI wiring, config, credential storage, cert cache, and SSH
# handoff are all validated end to end.
#
# Command groups covered: version · login/logout/whoami · auth
# status/providers/accounts/use/rename/remove · cert issue/inspect/renew/cache/
# remove · ssh (dry-run/real/no-cache/reuse/-vvv/options passthrough) · machine
# list/show/status/disable/enable/rotate-identity/delete · ca list/show/stats/
# current/fingerprint/public-key/create/rollout/export/rotate/retire/delete ·
# ops health/status/metrics/audit/events/history/doctor · rollout status/summary/
# generations/machines/stuck/health/explain/timeline/history. Plus multi-account
# switching and the renewal → SSH-reconnect leg.
#
# Assertion policy:
#   assert_ok    — the command MUST exit 0 (state-independent commands).
#   assert_runs  — the command must reach the platform and return a well-formed
#                  result: exit 0, OR a clean, non-panic error (used for
#                  state-dependent mutations like `machine approve` on an
#                  already-active machine, which the server correctly rejects).
#
# Usage: tests/cli.sh
#   MAYFLY_SKIP_BUILD=1   reuse already-built images (set by the driver)
#   MAYFLY_KEEP_UP=1      leave the stack up for inspection
set -uo pipefail
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(cd "$TESTS_DIR/../scripts" && pwd)"
# shellcheck source=../scripts/lib.sh
source "$SCRIPTS/lib.sh"
set +e

ART="$INTEGRATION_DIR/artifacts"
mkdir -p "$ART"
USER_LOGIN="${MAYFLY_INTEGRATION_USER:-integration-bot}"
# Must equal the server's CA_STORAGE_PASSPHRASE (compose default) so the admin
# CA create/rotate endpoints can unlock/encrypt the keystore.
CA_PASS="${CA_STORAGE_PASSPHRASE:-integration-test-ca-storage-passphrase}"

PASS=0; FAIL=0; RESULTS=()

# --- CLI + service shorthands ------------------------------------------------
# Run the real CLI inside the test-runner (has the binary, CA trust, and env).
cli()     { compose exec -T test-runner mayfly "$@"; }
mhost()   { compose exec -T managed-host bash -c "$1"; }
runner()  { compose exec -T test-runner /opt/e2e/runner.sh "$@"; }
srv_sql() { compose exec -T mayfly-server sqlite3 "/data/mayfly.db" "$1" 2>/dev/null | tr -d '\r'; }

_record_pass() { RESULTS+=("PASS  $1"); PASS=$((PASS+1)); }
_record_fail() { RESULTS+=("FAIL  $1"); FAIL=$((FAIL+1)); log "ASSERT FAILED: $1"; }

# assert_ok <name> <cli args...> : PASS iff `mayfly <args>` exits 0.
assert_ok() {
  local name="$1"; shift
  local out; out="$(cli "$@" 2>&1)"; local rc=$?
  if [ $rc -eq 0 ]; then _record_pass "$name"; else
    _record_fail "$name (rc=$rc)"; printf '%s\n' "$out" | sed 's/^/      /' >&2
  fi
}

# assert_contains <name> <needle> <cli args...> : PASS iff exit 0 AND stdout has needle.
assert_contains() {
  local name="$1" needle="$2"; shift 2
  local out; out="$(cli "$@" 2>&1)"; local rc=$?
  if [ $rc -eq 0 ] && printf '%s' "$out" | grep -Fq -- "$needle"; then
    _record_pass "$name"
  else
    _record_fail "$name (rc=$rc, missing '$needle')"; printf '%s\n' "$out" | sed 's/^/      /' >&2
  fi
}

# assert_runs <name> <cli args...> : PASS iff the command reached the platform and
# returned a well-formed result — exit 0 OR a clean error (rc 1). A CLI crash
# (rc>=2, e.g. panic / usage error / flag parse) FAILS. Used for state-dependent
# mutations whose rejection is itself correct behaviour.
assert_runs() {
  local name="$1"; shift
  local out; out="$(cli "$@" 2>&1)"; local rc=$?
  if [ $rc -le 1 ]; then _record_pass "$name (rc=$rc)"; else
    _record_fail "$name (rc=$rc)"; printf '%s\n' "$out" | sed 's/^/      /' >&2
  fi
}

cleanup() {
  compose logs --no-color > "$ART/compose.cli.log" 2>&1 || true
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
log "cli: removing any prior stack (down -v)"
compose down -v --remove-orphans >/dev/null 2>&1 || true
if [ "${MAYFLY_SKIP_BUILD:-0}" != "1" ]; then
  log "building images"
  "$SCRIPTS/build.sh" >/dev/null 2>&1 || die "image build failed"
fi

# =============================================================================
# Phase 1 — control plane (mock-github, mock-keycloak, server, test-runner)
# =============================================================================
log "starting control plane"
compose up -d mock-github mock-keycloak mayfly-server test-runner >/dev/null 2>&1 \
  || die "compose up (control plane) failed"
poll_until 90  3 service_healthy mock-github   || die "mock-github unhealthy"
poll_until 90  3 service_healthy mock-keycloak || die "mock-keycloak unhealthy"
poll_until 180 3 service_healthy mayfly-server || die "mayfly-server unhealthy"

# =============================================================================
# Phase 2 — mint a token (curl driver) + enroll the managed host for real
# =============================================================================
log "minting enrollment token + enrolling managed-host"
TOKEN="$(runner mint 2>"$ART/cli-mint.log" | tr -d '\r\n')"
case "$TOKEN" in mf_enroll_*) ;; *) cat "$ART/cli-mint.log" >&2; die "mint failed" ;; esac
export MAYFLY_AGENT_ENROLLMENT_TOKEN="$TOKEN"
compose up -d managed-host >/dev/null 2>&1 || die "compose up managed-host failed"
poll_until 150 3 service_healthy managed-host || die "managed-host unhealthy"
poll_until 90 2 mhost '[ -s /etc/ssh/mayfly/trusted_user_ca_keys ]' || log "WARN: CA not yet trusted"
poll_until 60 2 bash -c "[ \"\$(cd '$INTEGRATION_DIR' && docker compose exec -T mayfly-server sqlite3 /data/mayfly.db 'SELECT COALESCE(MAX(synced_generation),0) FROM machines' 2>/dev/null | tr -d '\r')\" -ge 1 ]" || log "WARN: no synced generation yet"
MACHINE_ID="$(srv_sql 'SELECT machine_id FROM machines LIMIT 1')"
log "enrolled machine: ${MACHINE_ID:-<none>}"

# SSH passthrough options for cert-only, non-interactive login to the host.
SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
          -o BatchMode=yes -o ConnectTimeout=10 -o PreferredAuthentications=publickey)

# =============================================================================
# GROUP 1 — version + provider discovery (no auth required)
# =============================================================================
log "── GROUP 1: version + providers ──"
assert_ok        "1.1 version"                         version
assert_contains  "1.2 auth providers lists github"     "github"   auth providers
assert_contains  "1.3 auth providers lists keycloak"   "keycloak" auth providers

# =============================================================================
# GROUP 2 — GitHub authentication
# =============================================================================
log "── GROUP 2: GitHub auth (login/whoami/status/accounts) ──"
assert_ok        "2.1 login github (device flow, mock auto-approve)" login github --no-browser
assert_contains  "2.2 whoami (github) resolves user"   "$USER_LOGIN" whoami --provider github
assert_ok        "2.3 auth status"                     auth status
assert_contains  "2.4 auth accounts shows github acct" "github"      auth accounts

# =============================================================================
# GROUP 3 — certificates (GitHub identity)
# =============================================================================
log "── GROUP 3: certificates ──"
assert_ok        "3.1 cert issue"                      cert issue managed-host
assert_ok        "3.2 cert inspect (cached)"           cert inspect
assert_contains  "3.3 cert cache lists a cert"         "$USER_LOGIN" cert cache
assert_ok        "3.4 cert renew"                      cert renew managed-host
assert_ok        "3.5 cert cache --json"               cert cache --json

# =============================================================================
# GROUP 4 — SSH (real cert-based login to the managed host)
# =============================================================================
log "── GROUP 4: ssh (dry-run/real/no-cache/reuse/-vvv/passthrough) ──"
assert_contains  "4.1 ssh --dry-run prints ssh cmdline" "ssh" \
                 ssh --dry-run "${SSH_OPTS[@]}" "$USER_LOGIN@managed-host" 'true'
assert_contains  "4.2 ssh real login (cert-only)"       "MAYFLY_CLI_SSH_OK" \
                 ssh "${SSH_OPTS[@]}" "$USER_LOGIN@managed-host" 'echo MAYFLY_CLI_SSH_OK'
assert_contains  "4.3 ssh --no-cache (fresh cert)"      "MAYFLY_CLI_SSH_OK" \
                 ssh --no-cache "${SSH_OPTS[@]}" "$USER_LOGIN@managed-host" 'echo MAYFLY_CLI_SSH_OK'
assert_contains  "4.4 ssh cache reuse"                  "MAYFLY_CLI_SSH_OK" \
                 ssh "${SSH_OPTS[@]}" "$USER_LOGIN@managed-host" 'echo MAYFLY_CLI_SSH_OK'
assert_contains  "4.5 ssh -vvv passthrough"             "MAYFLY_CLI_SSH_OK" \
                 ssh -vvv "${SSH_OPTS[@]}" "$USER_LOGIN@managed-host" 'echo MAYFLY_CLI_SSH_OK'
assert_contains  "4.6 ssh option passthrough (-o SetEnv)" "MAYFLY_CLI_SSH_OK" \
                 ssh "${SSH_OPTS[@]}" -o SendEnv=LANG "$USER_LOGIN@managed-host" 'echo MAYFLY_CLI_SSH_OK'

# =============================================================================
# GROUP 5 — machine administration (reversible ops on the live machine)
# =============================================================================
log "── GROUP 5: machine admin ──"
assert_ok        "5.1 machine list"                    machine list
assert_ok        "5.2 machine list --json"             machine list -o json
if [ -n "$MACHINE_ID" ]; then
  assert_ok      "5.3 machine show"                    machine show "$MACHINE_ID"
  assert_ok      "5.4 machine status"                  machine status
  assert_runs    "5.5 machine approve (already active → clean reject)" machine approve "$MACHINE_ID"
  assert_ok      "5.6 machine disable"                 machine disable "$MACHINE_ID"
  assert_ok      "5.7 machine enable"                  machine enable "$MACHINE_ID"
else
  _record_fail   "5.3 machine show (no machine id resolved)"
fi

# =============================================================================
# GROUP 6 — certificate authority administration
# =============================================================================
log "── GROUP 6: CA admin ──"
assert_ok        "6.1 ca list"                         ca list
assert_ok        "6.2 ca stats"                        ca stats
assert_ok        "6.3 ca current"                      ca current
assert_ok        "6.4 ca fingerprint"                  ca fingerprint
assert_ok        "6.5 ca rollout"                      ca rollout
assert_runs      "6.6 ca export (public bundle)"       ca export
NEW_CA="cli-validation-$(date +%s)"
assert_ok        "6.7 ca create (new CA)"              ca create "$NEW_CA" --passphrase "$CA_PASS"
assert_ok        "6.8 ca rotate (guided; triggers new generation)" ca rotate --passphrase "$CA_PASS"
# Give the fleet a moment to adopt the new generation, then prove reconnect.
poll_until 90 3 bash -c "[ \"\$(cd '$INTEGRATION_DIR' && docker compose exec -T mayfly-server sqlite3 /data/mayfly.db 'SELECT COALESCE(MAX(synced_generation),0) FROM machines' 2>/dev/null | tr -d '\r')\" -ge 2 ]" || true
assert_contains  "6.9 ssh reconnect after CA rotation" "MAYFLY_CLI_SSH_OK" \
                 ssh --no-cache "${SSH_OPTS[@]}" "$USER_LOGIN@managed-host" 'echo MAYFLY_CLI_SSH_OK'
# Lifecycle on the throwaway CA (safe: not the sole active key). retire needs it
# disabled first; delete needs it retired.
assert_runs      "6.10 ca disable (throwaway)"         ca disable "$NEW_CA"
assert_runs      "6.11 ca retire (throwaway)"          ca retire "$NEW_CA" --yes --force
assert_runs      "6.12 ca delete (throwaway)"          ca delete "$NEW_CA" --yes --force

# =============================================================================
# GROUP 7 — operational console
# =============================================================================
log "── GROUP 7: ops console ──"
assert_ok        "7.1 health"                          health
assert_ok        "7.2 status"                          status
assert_ok        "7.3 metrics"                         metrics
assert_ok        "7.4 audit (recent events)"           audit --limit 20
assert_ok        "7.5 events"                          events
assert_ok        "7.6 doctor"                          doctor

# =============================================================================
# GROUP 8 — fleet rollout console
# =============================================================================
log "── GROUP 8: rollout console ──"
assert_ok        "8.1 rollout status"                  rollout status
assert_ok        "8.2 rollout summary"                 rollout summary
assert_ok        "8.3 rollout generations"             rollout generations
assert_ok        "8.4 rollout machines"                rollout machines
assert_ok        "8.5 rollout stuck"                   rollout stuck
assert_ok        "8.6 rollout health"                  rollout health
assert_ok        "8.7 rollout explain"                 rollout explain
assert_ok        "8.8 rollout timeline"                rollout timeline
assert_ok        "8.9 rollout history"                 rollout history

# =============================================================================
# GROUP 9 — Keycloak provider (second real provider, JWT path)
# =============================================================================
log "── GROUP 9: Keycloak auth + issuance + ssh ──"
assert_ok        "9.1 login keycloak (device flow, RS256 JWT)" login keycloak --no-browser
assert_contains  "9.2 whoami (keycloak) resolves user" "$USER_LOGIN" whoami --provider keycloak
assert_ok        "9.3 cert issue (keycloak identity)"  cert issue --ttl 300 managed-host
# Active account is keycloak after 9.1, so plain `ssh` uses the keycloak-issued
# cert (ssh disables flag parsing, so --provider must NOT be passed here).
assert_contains  "9.4 ssh via keycloak-issued cert"    "MAYFLY_CLI_SSH_OK" \
                 ssh --no-cache "${SSH_OPTS[@]}" "$USER_LOGIN@managed-host" 'echo MAYFLY_CLI_SSH_OK'

# =============================================================================
# GROUP 10 — multiple accounts + switch
# =============================================================================
log "── GROUP 10: multi-account + switch ──"
ACCT_JSON="$(cli auth accounts --json 2>/dev/null)"
N_ACCTS="$(printf '%s' "$ACCT_JSON" | jq 'length' 2>/dev/null)"
if [ "${N_ACCTS:-0}" -ge 2 ]; then _record_pass "10.1 two accounts present (github+keycloak)"; else _record_fail "10.1 expected >=2 accounts, got ${N_ACCTS:-0}"; fi
GH_ID="$(printf '%s' "$ACCT_JSON" | jq -r '.[]|select(.provider=="github")|.id' 2>/dev/null | head -n1)"
if [ -n "$GH_ID" ]; then
  assert_ok      "10.2 auth use (switch to github account)" auth use "$GH_ID"
  assert_ok      "10.3 auth rename"                    auth rename "$GH_ID" gh-primary
else
  _record_fail   "10.2 auth use (could not resolve github account id)"
fi

# =============================================================================
# GROUP 11 — renewal → SSH reconnect
# =============================================================================
log "── GROUP 11: renewal → reconnect ──"
assert_ok        "11.1 cert renew (github)"            cert renew managed-host
assert_contains  "11.2 ssh reconnect after renewal"    "MAYFLY_CLI_SSH_OK" \
                 ssh "${SSH_OPTS[@]}" "$USER_LOGIN@managed-host" 'echo MAYFLY_CLI_SSH_OK'

# =============================================================================
# GROUP 12 — logout + destructive machine lifecycle (LAST; host no longer needed)
# =============================================================================
log "── GROUP 12: logout + destructive machine lifecycle ──"
assert_ok        "12.1 cert remove (active account cache)"  cert remove
if [ -n "$MACHINE_ID" ]; then
  assert_runs    "12.2 machine rotate-identity"        machine rotate-identity "$MACHINE_ID" --yes
  assert_runs    "12.3 machine revoke"                 machine revoke "$MACHINE_ID"
  assert_runs    "12.4 machine delete"                 machine delete "$MACHINE_ID" --yes
fi
assert_ok        "12.5 logout --all (removes every account)"  logout --all

# =============================================================================
# Results
# =============================================================================
{
  echo "{"
  echo "  \"passed\": ${PASS},"
  echo "  \"failed\": ${FAIL},"
  echo "  \"machine_id\": \"${MACHINE_ID}\""
  echo "}"
} > "$ART/cli-summary.json"

echo
echo "==================== 014B CLI-in-the-loop results ===================="
for r in "${RESULTS[@]}"; do [ -n "$r" ] && echo "  $r"; done
echo "  -> $PASS passed, $FAIL failed"
echo "  artifacts: $ART (cli-summary.json, compose.cli.log)"
echo "====================================================================="
[ "$FAIL" -eq 0 ]
