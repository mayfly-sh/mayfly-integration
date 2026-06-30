# install-host image (010E): a BARE Debian + systemd PID-1 Linux host with NO
# Mayfly preinstalled, plus the real deploy/ assets and built binaries staged at
# /opt/mayfly. Booting this and running the repos' deploy/install.sh reproduces a
# fresh production install on a real Linux box, so install/uninstall/--purge and
# idempotency are validated against real systemd. Build context = repo root.
# Base images are digest-pinned for reproducibility (010F, R-INT-2).
ARG RUST_IMAGE=rust:1-bookworm@sha256:5e2214abe154fe26e39f64488952e5c991eeed1d6d6da7cc8381ae83927f0cfc
ARG DEBIAN_SYSTEMD_IMAGE=debian:bookworm@sha256:30482e873082e906a4908c10529180aefb6f77620aea7404b909829fadc5d168

# --- builder (identical layers to Dockerfile.systemd → cached) -----------------
FROM ${RUST_IMAGE} AS builder
WORKDIR /src
COPY mayfly-agent /src/mayfly-agent
COPY mayfly-helper /src/mayfly-helper
RUN cargo build --release --locked --manifest-path mayfly-agent/Cargo.toml --bin mayfly-agent \
 && cargo build --release --locked --manifest-path mayfly-helper/Cargo.toml --bin mayfly-helper \
 && strip mayfly-agent/target/release/mayfly-agent mayfly-helper/target/release/mayfly-helper || true

# --- runtime (bare systemd host) ----------------------------------------------
FROM ${DEBIAN_SYSTEMD_IMAGE}
ENV container=docker DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      systemd systemd-sysv openssh-server ca-certificates python3 procps util-linux coreutils \
 && rm -rf /var/lib/apt/lists/* \
 && ssh-keygen -A \
 && install -d -m 0755 /run/sshd \
 # Minimal sshd_config that Includes drop-ins (so the installed 90-mayfly.conf is live).
 && printf 'Include /etc/ssh/sshd_config.d/*.conf\nPort 22\nPermitRootLogin no\nPasswordAuthentication no\nPubkeyAuthentication yes\nKbdInteractiveAuthentication no\nUsePAM yes\n' > /etc/ssh/sshd_config \
 && ln -sf /lib/systemd/system/ssh.service /etc/systemd/system/multi-user.target.wants/ssh.service

# Stage the REAL deploy trees + the built binaries in each deploy dir (install.sh
# defaults BINDIR to its own script dir, so the binary must live alongside it).
COPY mayfly-helper/deploy /opt/mayfly/helper-deploy
COPY mayfly-agent/deploy  /opt/mayfly/agent-deploy
COPY --from=builder /src/mayfly-helper/target/release/mayfly-helper /opt/mayfly/helper-deploy/mayfly-helper
COPY --from=builder /src/mayfly-agent/target/release/mayfly-agent   /opt/mayfly/agent-deploy/mayfly-agent

STOPSIGNAL SIGRTMIN+3
EXPOSE 22
ENTRYPOINT ["/sbin/init"]
