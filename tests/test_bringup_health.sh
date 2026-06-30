#!/usr/bin/env bash
# Infra test: all services are healthy and answer functional liveness probes.
# Requires the stack to be UP (run scripts/up.sh first, or via run.sh).
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/lib.sh"

rc=0
for s in mock-github mayfly-server managed-host; do
  service_healthy "$s" || { echo "FAIL: $s not healthy ($(health_state "$s"))"; rc=1; }
done

# Functional probes from inside the network (test-runner). TLS verification is
# ON (010F): the server cert is CA-issued with a `mayfly-server` SAN and the
# test-runner trusts that CA in its system store, so no `-k`.
compose exec -T test-runner curl -fsS --max-time 5 https://mayfly-server:8443/api/v1/health \
  | grep -q '"status":"ok"' || { echo "FAIL: server health body"; rc=1; }
compose exec -T test-runner curl -fsS --max-time 5 http://mock-github:8080/healthz \
  | jq -e '.status=="ok"' >/dev/null || { echo "FAIL: mock-github healthz"; rc=1; }
compose exec -T test-runner bash -c 'nc -z -w3 managed-host 22' \
  || { echo "FAIL: sshd port 22 unreachable"; rc=1; }

# Server readiness endpoint.
compose exec -T test-runner curl -fsS --max-time 5 https://mayfly-server:8443/api/v1/ready \
  | grep -q '"status":"ready"' || { echo "FAIL: server readiness"; rc=1; }

[ "$rc" -eq 0 ] && echo "PASS: bring-up health (server, mock-github, managed-host, sshd)"
exit "$rc"
