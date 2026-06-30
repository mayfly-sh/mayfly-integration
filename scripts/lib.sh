#!/usr/bin/env bash
# Shared helpers for the Mayfly integration scripts. Source this file.
#
# Determinism: poll_until replaces blind sleeps everywhere (ADR-0014 §16).
set -euo pipefail

INTEGRATION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export INTEGRATION_DIR

# MAYFLY_PROFILE=ci (default) | systemd  → selects the compose overlay.
MAYFLY_PROFILE="${MAYFLY_PROFILE:-ci}"
export MAYFLY_PROFILE

log()  { printf '[mayfly-int] %s\n' "$*" >&2; }
die()  { printf '[mayfly-int] ERROR: %s\n' "$*" >&2; exit 1; }

# Compose wrapper that applies the selected profile overlay and the .env file.
compose() {
  local files=(-f "$INTEGRATION_DIR/docker-compose.yml")
  if [ "$MAYFLY_PROFILE" = "systemd" ]; then
    files+=(-f "$INTEGRATION_DIR/docker-compose.systemd.yml")
  fi
  ( cd "$INTEGRATION_DIR" && docker compose "${files[@]}" "$@" )
}

# poll_until <timeout_s> <interval_s> <cmd...> : run cmd until it succeeds or the
# timeout elapses. Returns 0 on success, 1 on timeout. No fixed sleeps in the
# pass path beyond the poll interval.
poll_until() {
  local timeout="$1" interval="$2"; shift 2
  local deadline=$(( $(date +%s) + timeout ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep "$interval"
  done
  return 1
}

# health_state <service> → prints docker's health status ("healthy", etc.).
health_state() {
  compose ps --format json 2>/dev/null \
    | jq -r --arg s "$1" 'select(.Service==$s) | .Health' 2>/dev/null \
    | head -n1
}

# service_healthy <service> → succeeds when docker reports the service healthy.
service_healthy() { [ "$(health_state "$1")" = "healthy" ]; }
