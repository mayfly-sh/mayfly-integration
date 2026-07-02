#!/usr/bin/env bash
# mayfly-server integration entrypoint (ADR-0014 §3).
#
# Renders a deterministic config.yaml from the environment, ensures the data
# directory exists, then execs the server. Idempotent: re-running overwrites the
# generated config with the same content and never touches existing CA/db state.
set -euo pipefail

DATA_DIR="${MAYFLY_DATA_DIR:-/data}"
# NOTE: the server scans ALL MAYFLY_* env vars as config keys (deny_unknown_fields),
# so we must NOT set MAYFLY_CONFIG. Instead we cd into DATA_DIR and rely on the
# server's default relative config path ("config.yaml").
CONFIG_FILE="${DATA_DIR}/config.yaml"

INTEGRATION_USER="${INTEGRATION_USER:-integration-bot}"
GH_CLIENT_ID="${MAYFLY_GITHUB__CLIENT_ID:-Iv1.integration0test}"
GH_CLIENT_SECRET="${MAYFLY_GITHUB__CLIENT_SECRET:-integration-test-client-secret}"
GH_DEVICE_URL="${MAYFLY_GITHUB__DEVICE_BASE_URL:-http://mock-github:8080}"
GH_API_URL="${MAYFLY_GITHUB__API_BASE_URL:-http://mock-github:8080}"
# Keycloak provider (014B): rendered only when KEYCLOAK_ISSUER_URL is set, so
# GitHub-only runs (010–013) keep their exact config. Non-MAYFLY-prefixed to
# avoid the server's MAYFLY_* config-key scan.
KEYCLOAK_ISSUER_URL="${KEYCLOAK_ISSUER_URL:-}"
KEYCLOAK_CLIENT_ID="${KEYCLOAK_CLIENT_ID:-mayfly}"
# Base CA-bundle poll cadence the server ADVERTISES to agents at enrollment
# (bundle.sync_interval_seconds; the agent's runtime sync interval comes from this
# enrollment response, NOT from any agent-side env). Kept small for the integration
# env so fleet convergence — including CA-rotation → reconnect — happens in seconds
# instead of the 300s production default. Non-MAYFLY-prefixed to avoid the server's
# MAYFLY_* config-key scan. Override via MAYFLY_BUNDLE_SYNC_INTERVAL_SECONDS.
BUNDLE_SYNC_INTERVAL_SECONDS="${BUNDLE_SYNC_INTERVAL_SECONDS:-5}"

mkdir -p "${DATA_DIR}/ca"

# TLS material (010F, R-INT-1): explicit CA-issued cert/key baked into the image
# at /etc/mayfly/tls. This exercises the PRODUCTION TLS-loading path
# (cert_path/key_path) — not the development self-signed fallback — and presents
# a certificate whose SAN includes `mayfly-server`, so peers verify the chain.
TLS_CERT="${MAYFLY_TLS_CERT_PATH:-/etc/mayfly/tls/server.crt}"
TLS_KEY="${MAYFLY_TLS_KEY_PATH:-/etc/mayfly/tls/server.key}"
cat > "${CONFIG_FILE}" <<EOF
environment: development
server:
  host: "0.0.0.0"
  port: 8443
  tls:
    enabled: true
    cert_path: "${TLS_CERT}"
    key_path: "${TLS_KEY}"
database:
  url: "sqlite://${DATA_DIR}/mayfly.db"
  max_connections: 5
logging:
  format: json
  level: "info"
github:
  client_id: "${GH_CLIENT_ID}"
  client_secret: "${GH_CLIENT_SECRET}"
  device_base_url: "${GH_DEVICE_URL}"
  api_base_url: "${GH_API_URL}"
ca:
  storage_directory: "${DATA_DIR}/ca"
  selection_strategy: random
  auto_load: true
  passphrase_env: "CA_STORAGE_PASSPHRASE"
bundle:
  sync_interval_seconds: ${BUNDLE_SYNC_INTERVAL_SECONDS}
  jitter_percent: 10
  ttl_seconds: 3600
  signing_key_env: "BUNDLE_SIGNING_KEY"
access:
  allowed_users: ["${INTEGRATION_USER}"]
  allowed_orgs: []
  allowed_teams: []
EOF

# Keycloak provider (014B): appended only when an issuer URL is configured, so
# the GitHub-only default (010–013) is byte-identical when it is absent. Top-level
# keys, so append order is irrelevant. `audience` is omitted (not enforced), and
# the same integration user is authorized via `access.allowed_users` above.
if [ -n "${KEYCLOAK_ISSUER_URL}" ]; then
  cat >> "${CONFIG_FILE}" <<EOF
default_provider: github
keycloak:
  issuer_url: "${KEYCLOAK_ISSUER_URL}"
  client_id: "${KEYCLOAK_CLIENT_ID}"
  scopes: "openid profile email"
  clock_skew_seconds: 60
EOF
  echo "{\"svc\":\"mayfly-server\",\"msg\":\"keycloak provider enabled\",\"issuer\":\"${KEYCLOAK_ISSUER_URL}\"}"
fi

cd "${DATA_DIR}"
echo "{\"svc\":\"mayfly-server\",\"msg\":\"starting\",\"config\":\"${CONFIG_FILE}\"}"
exec mayfly-server
