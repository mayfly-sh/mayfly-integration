# test-runner image: in-network probe/assertion toolbox + the REAL mayfly CLI.
# The only component that evaluates success. Build context is the repository root.
#
# 014B: the CLI is now a first-class part of the runner so the validation suite
# can exercise every supported `mayfly` command against the live platform (not
# just raw curl). The binary is built from the mayfly-cli source in this
# superproject (dev: workspace sibling; ci: cloned by scripts/workspace.sh).

ARG DEBIAN_IMAGE=debian:bookworm-slim
ARG GO_IMAGE=golang:1.26-bookworm

# --- stage 1: build the mayfly CLI from source ------------------------------
FROM ${GO_IMAGE} AS cli-build
WORKDIR /src
# Prime the module cache first (better layer caching on unchanged deps).
COPY mayfly-cli/go.mod mayfly-cli/go.sum ./
RUN go mod download
COPY mayfly-cli/ ./
# Static-ish build; version is stamped for `mayfly version` assertions.
ARG MAYFLY_CLI_VERSION=014b-integration
RUN CGO_ENABLED=0 go build -trimpath \
      -ldflags "-s -w -X github.com/mayfly-ssh/mayfly-cli/internal/version.Version=${MAYFLY_CLI_VERSION}" \
      -o /out/mayfly .

# --- stage 2: the runner image ----------------------------------------------
FROM ${DEBIAN_IMAGE}

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl jq openssh-client python3-minimal netcat-openbsd bash coreutils \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10002 --create-home --home-dir /home/runner runner \
 && mkdir -p /artifacts && chown runner:runner /artifacts

# TEST-ONLY integration CA (010F, R-INT-1): trust the CA that issues the
# server's certificate, both in the system store (so plain `curl` AND the Go
# `mayfly` client verify the chain — no `-k`/insecure flag) and at a fixed path
# for explicit `--cacert` use.
COPY mayfly-integration/fixtures/tls/ca.crt /usr/local/share/ca-certificates/mayfly-integration-ca.crt
COPY mayfly-integration/fixtures/tls/ca.crt /opt/mayfly/integration-ca.crt
RUN update-ca-certificates

# The real CLI (014B) + the in-container curl/ssh e2e driver (010C).
COPY --from=cli-build /out/mayfly /usr/local/bin/mayfly
COPY mayfly-integration/docker/test-runner/e2e /opt/e2e
RUN chmod -R 0755 /opt/e2e && chmod 0755 /usr/local/bin/mayfly

# CLI defaults for the in-network runner: talk to the server by service name,
# use the file credential backend (no keyring/D-Bus in a container), and keep
# the certificate cache under the runner's home.
ENV MAYFLY_SERVER_URL="https://mayfly-server:8443" \
    MAYFLY_CREDENTIAL_BACKEND="file" \
    MAYFLY_CERT_CACHE_PATH="/home/runner/.cache/mayfly/certs" \
    HOME="/home/runner"

USER runner
WORKDIR /home/runner
RUN mkdir -p /home/runner/.cache/mayfly/certs /home/runner/.config/mayfly
# Idle by default (compose sets `command: sleep infinity`); tests exec in.
CMD ["sleep", "infinity"]
