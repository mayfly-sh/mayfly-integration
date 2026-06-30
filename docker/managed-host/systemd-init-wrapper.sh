#!/bin/bash
# PID 1 wrapper for the systemd fidelity profile: capture the runtime container
# environment (which systemd services would otherwise not inherit) into an
# EnvironmentFile the provisioning oneshot reads, then hand off to systemd.
set -eu

mkdir -p /etc/mayfly-agent
ENV_OUT=/etc/mayfly-agent/integration-provision.env
: > "$ENV_OUT"
for v in MAYFLY_SERVER_URL MAYFLY_AGENT_MACHINE_ID MAYFLY_AGENT_HEARTBEAT_INTERVAL \
         MAYFLY_AGENT_SYNC_INTERVAL MAYFLY_AGENT_ALLOW_INSECURE_TLS \
         MAYFLY_AGENT_ENROLLMENT_TOKEN MAYFLY_LOGIN_USER; do
  eval "val=\${$v:-}"
  [ -n "$val" ] && printf '%s=%s\n' "$v" "$val" >> "$ENV_OUT"
done
chmod 0640 "$ENV_OUT" || true

exec /sbin/init
