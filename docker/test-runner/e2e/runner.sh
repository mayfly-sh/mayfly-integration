#!/usr/bin/env bash
# In-container e2e driver for milestone 010C (runs inside test-runner).
#
# Subcommands:
#   authenticate   GitHub device flow (via the server -> mock-github) -> access token
#   mint           authenticate, then mint an enrollment token; prints ONLY the token
#   issue-cert     authenticate, generate a keypair, issue a real SSH user cert
#   ssh-login      issue a cert then SSH into the managed host using ONLY the cert
#
# Determinism: the mock GitHub provider approves immediately, so there is no
# pending/slow_down polling loop. TLS verification is FULLY ENABLED (010F): the
# server presents a CA-issued cert whose SAN covers `mayfly-server`, and this
# image trusts that CA (system store + $CA_CERT), so no `-k` is needed (R-INT-1).
set -uo pipefail

SERVER="${SERVER_URL:-https://mayfly-server:8443}"
MANAGED_HOST="${MANAGED_HOST:-managed-host}"
API="$SERVER/api/v1"
CA_CERT="${MAYFLY_CA_CERT:-/opt/mayfly/integration-ca.crt}"

log() { printf '[e2e] %s\n' "$*" >&2; }
die() { printf '[e2e] ERROR: %s\n' "$*" >&2; exit 1; }

# curl helper: verifies the server chain against the pinned integration CA
# (--cacert); --fail-with-body semantics via -sS so 4xx/5xx stay visible.
api() { curl --cacert "$CA_CERT" -sS --max-time 15 "$@"; }

# Run the GitHub device flow against the server and print the access token.
authenticate() {
  local start poll device_code token
  start="$(api -X POST "$API/auth/device/start")" || die "device/start failed"
  device_code="$(printf '%s' "$start" | jq -r '.device_code // empty')"
  [ -n "$device_code" ] || die "device/start returned no device_code: $start"

  poll="$(api -X POST "$API/auth/device/poll" \
    -H 'content-type: application/json' \
    -d "$(jq -nc --arg dc "$device_code" '{device_code:$dc}')")" || die "device/poll failed"
  [ "$(printf '%s' "$poll" | jq -r '.status // empty')" = "approved" ] \
    || die "device/poll not approved: $poll"
  token="$(printf '%s' "$poll" | jq -r '.access_token // empty')"
  [ -n "$token" ] || die "device/poll returned no access_token"
  printf '%s' "$token"
}

cmd_mint() {
  local at resp token
  at="$(authenticate)" || exit 1
  log "authenticated; minting enrollment token"
  resp="$(api -X POST "$API/admin/machines/enrollment-tokens" \
    -H "authorization: Bearer $at" -H 'content-type: application/json' \
    -d '{"single_use":true,"ttl_seconds":3600}')" || die "mint request failed"
  token="$(printf '%s' "$resp" | jq -r '.token // empty')"
  [ -n "$token" ] || die "mint returned no token: $resp"
  case "$token" in mf_enroll_*) ;; *) die "minted token has unexpected shape" ;; esac
  log "minted enrollment token id=$(printf '%s' "$resp" | jq -r '.id')"
  # ONLY the token on stdout (captured by the host orchestrator).
  printf '%s' "$token"
}

# issue_cert <workdir> [ttl_seconds] : authenticate, keygen, issue cert. Echoes
# the principal.
issue_cert() {
  local dir="$1" ttl="${2:-300}" at pk resp cert principal
  at="$(authenticate)" || return 1
  ssh-keygen -q -t ed25519 -N '' -C 'mayfly-engineer' -f "$dir/id" || die "ssh-keygen failed"
  pk="$(cat "$dir/id.pub")"
  resp="$(api -X POST "$API/certificates/issue" \
    -H "authorization: Bearer $at" -H 'content-type: application/json' \
    -d "$(jq -nc --arg pk "$pk" --arg h "$MANAGED_HOST" --argjson ttl "$ttl" \
          '{public_key:$pk, hostname:$h, ttl_seconds:$ttl}')")" || die "issue request failed"
  cert="$(printf '%s' "$resp" | jq -r '.certificate // empty')"
  principal="$(printf '%s' "$resp" | jq -r '.principal // empty')"
  [ -n "$cert" ] || die "issuance returned no certificate: $resp"
  [ -n "$principal" ] || die "issuance returned no principal"
  printf '%s\n' "$cert" > "$dir/id-cert.pub"
  log "certificate issued: principal=$principal fingerprint=$(printf '%s' "$resp" | jq -r '.fingerprint')"
  log "certificate details:"
  ssh-keygen -L -f "$dir/id-cert.pub" >&2 || true
  printf '%s' "$principal"
}

cmd_issue_cert() {
  local dir; dir="$(mktemp -d)"
  issue_cert "$dir" >/dev/null
  log "wrote key + cert under $dir"
}

# do_ssh <keydir> <login_user> : cert-only SSH attempt (key+cert in <keydir>).
# Prints the remote output (or ssh error) and returns ssh's exit code. Never
# falls back to any other auth method, so a non-zero code means the certificate
# was not honored — exactly the signal the failure suite asserts on.
do_ssh() {
  local dir="$1" user="$2"
  ssh \
      -i "$dir/id" \
      -o CertificateFile="$dir/id-cert.pub" \
      -o IdentitiesOnly=yes \
      -o IdentityAgent=none \
      -o PreferredAuthentications=publickey \
      -o PubkeyAuthentication=yes \
      -o PasswordAuthentication=no \
      -o KbdInteractiveAuthentication=no \
      -o BatchMode=yes \
      -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile=/dev/null \
      -o ConnectTimeout=10 \
      "$user@$MANAGED_HOST" \
      'echo "MAYFLY_SSH_OK user=$(id -un) host=$(hostname)"' 2>&1
}

cmd_ssh_login() {
  local dir principal out rc
  dir="$(mktemp -d)"
  principal="$(issue_cert "$dir")" || exit 1
  log "attempting SSH as '$principal@$MANAGED_HOST' using ONLY the issued certificate"
  out="$(do_ssh "$dir" "$principal")"; rc=$?
  printf '%s\n' "$out"
  if [ $rc -ne 0 ]; then
    die "ssh login failed (rc=$rc)"
  fi
  case "$out" in
    *MAYFLY_SSH_OK*) log "SSH certificate login SUCCEEDED" ;;
    *) die "ssh connected but marker missing" ;;
  esac
}

# --- 010D failure-mode probes: each EXITS 0 when SSH correctly FAILS ----------

# A cert is issued and SSH attempted as the cert principal; expects failure
# (used for pre-apply and post-rollback states where no CA is trusted).
cmd_expect_ssh_fail() {
  local dir principal out rc
  dir="$(mktemp -d)"
  principal="$(issue_cert "$dir")" || exit 1
  log "expecting SSH to FAIL as '$principal' (no trusted CA expected)"
  out="$(do_ssh "$dir" "$principal")"; rc=$?
  printf '%s\n' "$out" >&2
  if [ $rc -eq 0 ]; then die "SECURITY: SSH unexpectedly SUCCEEDED"; fi
  log "SSH correctly rejected (rc=$rc)"
}

# A valid cert (principal = authorized login) is used to log in as a DIFFERENT
# user; sshd must reject it (principal not authorized for that account).
cmd_expect_ssh_fail_principal() {
  local user="${2:-mayfly-intruder}" dir principal out rc
  dir="$(mktemp -d)"
  principal="$(issue_cert "$dir")" || exit 1
  log "expecting SSH to FAIL: cert principal='$principal' but logging in as '$user'"
  out="$(do_ssh "$dir" "$user")"; rc=$?
  printf '%s\n' "$out" >&2
  if [ $rc -eq 0 ]; then die "SECURITY: wrong-principal SSH SUCCEEDED"; fi
  log "wrong-principal SSH correctly rejected (rc=$rc)"
}

# A certificate signed by an UNTRUSTED, locally-generated CA must be rejected.
cmd_expect_ssh_fail_wrongca() {
  local dir out rc user="${MAYFLY_PRINCIPAL:-integration-bot}"
  dir="$(mktemp -d)"
  ssh-keygen -q -t ed25519 -N '' -C 'rogue-ca' -f "$dir/rogue_ca" || die "rogue CA keygen failed"
  ssh-keygen -q -t ed25519 -N '' -C 'engineer' -f "$dir/id" || die "user keygen failed"
  ssh-keygen -q -s "$dir/rogue_ca" -I rogue -n "$user" -V +5m "$dir/id.pub" \
    || die "rogue cert signing failed"
  log "expecting SSH to FAIL: certificate signed by an untrusted CA"
  out="$(do_ssh "$dir" "$user")"; rc=$?
  printf '%s\n' "$out" >&2
  if [ $rc -eq 0 ]; then die "SECURITY: untrusted-CA cert SSH SUCCEEDED"; fi
  log "untrusted-CA cert correctly rejected (rc=$rc)"
}

# An expired certificate must be rejected. Issues a minimum-TTL (60s) cert and
# polls (bounded) until it is past its validity window — a real expiry condition,
# not an arbitrary sleep — then asserts SSH fails.
cmd_expect_ssh_fail_expired() {
  local dir principal out rc valid_to now deadline
  dir="$(mktemp -d)"
  principal="$(issue_cert "$dir" 60)" || exit 1
  # Parse the cert's "Valid: ... to <ts>" upper bound into epoch seconds.
  valid_to="$(ssh-keygen -L -f "$dir/id-cert.pub" \
    | sed -n 's/.*to \(.*\)$/\1/p' | head -n1)"
  log "issued 60s cert valid until: ${valid_to:-unknown}; waiting for expiry"
  deadline=$(( $(date +%s) + 150 ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    out="$(do_ssh "$dir" "$principal")"; rc=$?
    if [ $rc -ne 0 ]; then
      log "expired cert correctly rejected (rc=$rc)"; return 0
    fi
    sleep 5
  done
  die "SECURITY: certificate still accepted after its validity window"
}

cmd_fleet_status() {
  local at
  at="$(authenticate)" || exit 1
  api "$API/admin/bundle/status" -H "authorization: Bearer $at" || die "fleet status failed"
}

case "${1:-}" in
  authenticate)              authenticate; echo ;;
  mint)                      cmd_mint ;;
  issue-cert)                cmd_issue_cert ;;
  ssh-login)                 cmd_ssh_login ;;
  fleet-status)              cmd_fleet_status ;;
  expect-ssh-fail)           cmd_expect_ssh_fail ;;
  expect-ssh-fail-principal) cmd_expect_ssh_fail_principal "$@" ;;
  expect-ssh-fail-wrongca)   cmd_expect_ssh_fail_wrongca ;;
  expect-ssh-fail-expired)   cmd_expect_ssh_fail_expired ;;
  *) echo "usage: runner.sh {authenticate|mint|issue-cert|ssh-login|fleet-status|expect-ssh-fail|expect-ssh-fail-principal|expect-ssh-fail-wrongca|expect-ssh-fail-expired}" >&2; exit 64 ;;
esac
