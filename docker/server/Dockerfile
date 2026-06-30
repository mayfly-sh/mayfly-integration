# mayfly-server image (multi-stage). Build context is the repository root.
ARG RUST_IMAGE=rust:1-bookworm
ARG DEBIAN_IMAGE=debian:bookworm-slim

# --- builder ------------------------------------------------------------------
FROM ${RUST_IMAGE} AS builder
WORKDIR /src
COPY mayfly-server /src/mayfly-server
WORKDIR /src/mayfly-server
RUN cargo build --release --locked --bin mayfly-server \
 && strip target/release/mayfly-server || true

# --- runtime ------------------------------------------------------------------
FROM ${DEBIAN_IMAGE} AS runtime
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl sqlite3 \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10001 --create-home --home-dir /home/mayfly mayfly \
 && mkdir -p /data && chown mayfly:mayfly /data

COPY --from=builder /src/mayfly-server/target/release/mayfly-server /usr/local/bin/mayfly-server
COPY mayfly-integration/docker/server/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY mayfly-integration/docker/server/healthcheck.sh /usr/local/bin/healthcheck.sh
RUN chmod 0755 /usr/local/bin/entrypoint.sh /usr/local/bin/healthcheck.sh

# TEST-ONLY TLS material (010F, R-INT-1): a CA-issued server leaf whose SAN
# covers `mayfly-server` (+ localhost), so the agent + test-runner verify the
# chain instead of skipping verification. The server loads cert_path/key_path —
# the SAME production TLS path real deployments use (no dev self-signed cert).
# The CA is also installed into the system trust store so the server's own
# healthcheck `curl` verifies https://localhost without `-k`.
COPY mayfly-integration/fixtures/tls/server.crt /etc/mayfly/tls/server.crt
COPY mayfly-integration/fixtures/tls/server.key /etc/mayfly/tls/server.key
COPY mayfly-integration/fixtures/tls/ca.crt /usr/local/share/ca-certificates/mayfly-integration-ca.crt
RUN chown -R mayfly:mayfly /etc/mayfly/tls \
 && chmod 0640 /etc/mayfly/tls/server.key \
 && update-ca-certificates

USER mayfly
WORKDIR /data
EXPOSE 8443
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
