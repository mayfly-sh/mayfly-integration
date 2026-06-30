#!/usr/bin/env bash
# mayfly-server healthcheck: the HTTPS liveness endpoint must report ok.
#
# The server now presents a CA-issued certificate (010F); the issuing CA is in
# the image's system trust store and `localhost` is a SAN, so verification stays
# fully on — no `-k`, no explicit --cacert needed.
set -euo pipefail
curl -fsS --max-time 4 https://localhost:8443/api/v1/health \
  | grep -q '"status":"ok"'
