# managed-host image (CI profile): real sshd + root mayfly-helper + unprivileged
# mayfly-agent, co-located (shared PID namespace for the safe sshd reload).
# Build context is the repository root.
ARG RUST_IMAGE=rust:1-bookworm
ARG DEBIAN_IMAGE=debian:bookworm-slim

# --- builder ------------------------------------------------------------------
FROM ${RUST_IMAGE} AS builder
WORKDIR /src
COPY mayfly-agent /src/mayfly-agent
COPY mayfly-helper /src/mayfly-helper
RUN cargo build --release --locked --manifest-path mayfly-agent/Cargo.toml --bin mayfly-agent \
 && cargo build --release --locked --manifest-path mayfly-helper/Cargo.toml --bin mayfly-helper \
 && strip mayfly-agent/target/release/mayfly-agent mayfly-helper/target/release/mayfly-helper || true

# --- runtime ------------------------------------------------------------------
FROM ${DEBIAN_IMAGE} AS runtime
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      openssh-server ca-certificates tini procps iproute2 python3 util-linux \
 && rm -rf /var/lib/apt/lists/*

COPY --from=builder /src/mayfly-agent/target/release/mayfly-agent  /usr/local/bin/mayfly-agent
COPY --from=builder /src/mayfly-helper/target/release/mayfly-helper /usr/local/sbin/mayfly-helper

# Reuse the repos' real deploy assets (no duplication).
COPY mayfly-helper/deploy/sshd/90-mayfly.conf /opt/mayfly/90-mayfly.conf
COPY mayfly-helper/deploy/docker/systemctl-shim.sh /usr/local/bin/systemctl-shim.sh

# TEST-ONLY integration CA (010F, R-INT-1): the agent pins this CA via
# tls_ca_path so it VERIFIES the server's certificate (no allow_insecure_tls).
COPY mayfly-integration/fixtures/tls/ca.crt /opt/mayfly/integration-ca.crt

COPY mayfly-integration/docker/managed-host/provision-host.sh /usr/local/bin/provision-host.sh
COPY mayfly-integration/docker/managed-host/entrypoint.sh     /usr/local/bin/entrypoint.sh
COPY mayfly-integration/docker/managed-host/healthcheck.sh    /usr/local/bin/healthcheck.sh
COPY mayfly-integration/docker/managed-host/helper-ping.py    /usr/local/bin/helper-ping.py
RUN chmod 0755 /usr/local/bin/provision-host.sh /usr/local/bin/entrypoint.sh \
               /usr/local/bin/healthcheck.sh /usr/local/bin/systemctl-shim.sh \
 && chmod 0755 /usr/local/bin/helper-ping.py

EXPOSE 22
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
