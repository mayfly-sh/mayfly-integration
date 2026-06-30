#!/usr/bin/env bash
# managed-host CI-profile supervisor (ADR-0014 §6, no init system).
#
# Order (ADR-0014 §14): provision -> sshd -> mayfly-helper (root, wait for
# socket) -> mayfly-agent (unprivileged mayfly uid). If ANY supervised process
# exits, tear the rest down so the container becomes unhealthy/stops (the
# orchestrator reports the failure rather than masking it).
set -euo pipefail

log() { printf '{"svc":"managed-host","msg":"%s"}\n' "$*"; }

/usr/local/bin/provision-host.sh

# --- sshd ---------------------------------------------------------------------
log "starting sshd"
/usr/sbin/sshd -D -e &
SSHD_PID=$!

# --- mayfly-helper (root) -----------------------------------------------------
export MAYFLY_HELPER_SOCKET_PATH=/run/mayfly/helper.sock
export MAYFLY_HELPER_TOKEN_PATH=/etc/mayfly-agent/helper.token
export MAYFLY_HELPER_SYSTEMCTL_BINARY=/usr/local/bin/systemctl-shim.sh
export MAYFLY_HELPER_SERVICE_NAME=ssh
MAYFLY_HELPER_SOCKET_GID="$(getent group mayfly | cut -d: -f3)"
export MAYFLY_HELPER_SOCKET_GID
# MAYFLY_HELPER_ALLOWED_UID (SO_PEERCRED pin) written by provision.
set -a; . /etc/mayfly-agent/helper.env; set +a
log "starting mayfly-helper"
/usr/local/sbin/mayfly-helper &
HELPER_PID=$!

# Poll for the socket (predicate, not a blind sleep), bounded ~5s.
for _ in $(seq 1 50); do
  [ -S /run/mayfly/helper.sock ] && break
  sleep 0.1
done
[ -S /run/mayfly/helper.sock ] || { log "helper socket did not appear"; exit 1; }

# --- mayfly-agent (unprivileged) ---------------------------------------------
log "starting mayfly-agent as mayfly"
runuser -u mayfly -- env \
  MAYFLY_AGENT_CONFIG=/etc/mayfly-agent/config.toml \
  MAYFLY_AGENT_ENROLLMENT_TOKEN="${MAYFLY_AGENT_ENROLLMENT_TOKEN:-}" \
  /usr/local/bin/mayfly-agent &
AGENT_PID=$!

log "all components started (sshd=$SSHD_PID helper=$HELPER_PID agent=$AGENT_PID)"

# Supervise: exit as soon as any child does.
wait -n
log "a supervised process exited; shutting down"
kill -TERM "$SSHD_PID" "$HELPER_PID" "$AGENT_PID" 2>/dev/null || true
wait || true
exit 1
