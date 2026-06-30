#!/usr/bin/env bash
# Infra test: teardown removes all containers AND named volumes (clean slate).
# This test TEARS THE STACK DOWN; run it last.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/lib.sh"

rc=0
proj="${COMPOSE_PROJECT_NAME:-mayfly-integration}"

log "tearing down with volume removal"
compose down --volumes --remove-orphans >/dev/null 2>&1 || true

remaining_vols="$(docker volume ls --format '{{.Name}}' | grep "^${proj}_" || true)"
[ -z "$remaining_vols" ] || { echo "FAIL: volumes remain: $remaining_vols"; rc=1; }

remaining_ctrs="$(compose ps -q || true)"
[ -z "$remaining_ctrs" ] || { echo "FAIL: containers remain"; rc=1; }

[ "$rc" -eq 0 ] && echo "PASS: cleanup removed all containers and volumes"
exit "$rc"
