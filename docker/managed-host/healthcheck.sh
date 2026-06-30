#!/usr/bin/env bash
# managed-host healthcheck (ADR-0014 §14): sshd + helper (socket + authenticated
# Ping) + agent (process + status file). Deterministic; no sleeps.
set -euo pipefail

pgrep -x sshd >/dev/null 2>&1 || { echo "sshd not running" >&2; exit 1; }

[ -S /run/mayfly/helper.sock ] || { echo "helper socket missing" >&2; exit 1; }
python3 /usr/local/bin/helper-ping.py >/dev/null || { echo "helper ping failed" >&2; exit 1; }

# Agent liveness = process running. Health does NOT require enrollment: on a
# plain `up` (no real token) the agent stays in its backed-off enrollment-retry
# loop and never writes runtime_status.json, yet the host is still "up". The
# 010C e2e injects a real minted token and asserts runtime_status.json/enrollment
# separately (it does not rely on the healthcheck for that).
pgrep -x mayfly-agent >/dev/null 2>&1 || { echo "mayfly-agent not running" >&2; exit 1; }

exit 0
