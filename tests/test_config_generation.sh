#!/usr/bin/env bash
# Infra test: deterministic bootstrap produced the expected configuration,
# capability token, socket, drop-in, and agent runtime state. Stack must be UP.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/lib.sh"

rc=0
check() { local desc="$1"; shift; if compose exec -T "$@" >/dev/null 2>&1; then :; else echo "FAIL: $desc"; rc=1; fi; }

# Server: rendered config + created sqlite db + CA-issued TLS material (010F:
# the server loads cert_path/key_path — the production path — not a dev cert).
check "server config.yaml binds 0.0.0.0"  mayfly-server sh -c 'grep -q "0.0.0.0" /data/config.yaml'
check "server sqlite db created"          mayfly-server sh -c 'test -f /data/mayfly.db'
# cert_path wired (production TLS path) + CA-issued material present. The SAN's
# correctness (mayfly-server) is proven by the agent's verified handshake in e2e.
check "server config.yaml sets cert_path" mayfly-server sh -c 'grep -q "cert_path" /data/config.yaml'
check "server CA-issued cert present"     mayfly-server sh -c 'test -f /etc/mayfly/tls/server.crt'

# Managed-host: agent config + token + env + socket + drop-in + runtime state.
check "agent config.toml points at server" managed-host sh -c 'grep -q "mayfly-server" /etc/mayfly-agent/config.toml'
# 010F (R-INT-1): TLS verification ON — insecure off + CA pinned.
check "agent TLS verification enabled"      managed-host sh -c 'grep -q "allow_insecure_tls = false" /etc/mayfly-agent/config.toml'
check "agent pins the integration CA"       managed-host sh -c 'grep -q "tls_ca_path" /etc/mayfly-agent/config.toml && test -f /opt/mayfly/integration-ca.crt'
check "helper.token mode 0640"             managed-host sh -c '[ "$(stat -c %a /etc/mayfly-agent/helper.token)" = "640" ]'
check "helper.token root:mayfly"           managed-host sh -c '[ "$(stat -c %U:%G /etc/mayfly-agent/helper.token)" = "root:mayfly" ]'
check "helper.token is 64 hex chars"       managed-host sh -c '[ "$(tr -d "\n" < /etc/mayfly-agent/helper.token | wc -c)" = "64" ]'
check "helper.env pins allowed uid"        managed-host sh -c 'grep -q "MAYFLY_HELPER_ALLOWED_UID=" /etc/mayfly-agent/helper.env'
check "sshd drop-in installed"             managed-host sh -c 'test -f /etc/ssh/sshd_config.d/90-mayfly.conf'
check "sshd_config Includes drop-in dir"   managed-host sh -c 'grep -Eq "^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config.d" /etc/ssh/sshd_config'
check "helper socket present (0660)"        managed-host sh -c '[ -S /run/mayfly/helper.sock ] && [ "$(stat -c %a /run/mayfly/helper.sock)" = "660" ]'
check "agent identity dir is mayfly-owned"  managed-host sh -c '[ "$(stat -c %U /var/lib/mayfly/identity)" = "mayfly" ]'
# NOTE: runtime_status.json is written only after enrollment succeeds (010C+); in
# 010B the agent is alive but stuck retrying enrollment, which is the intended state.
check "mayfly-agent process running"        managed-host sh -c 'pgrep -x mayfly-agent >/dev/null'

[ "$rc" -eq 0 ] && echo "PASS: configuration + token + socket + drop-in generated correctly"
exit "$rc"
