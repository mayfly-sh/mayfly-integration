# test-runner image: in-network probe/assertion toolbox. The only component that
# evaluates success. Build context is the repository root.
ARG DEBIAN_IMAGE=debian:bookworm-slim
FROM ${DEBIAN_IMAGE}

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl jq openssh-client python3-minimal netcat-openbsd bash \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10002 --create-home --home-dir /home/runner runner \
 && mkdir -p /artifacts && chown runner:runner /artifacts

# TEST-ONLY integration CA (010F, R-INT-1): trust the CA that issues the
# server's certificate, both in the system store (so plain `curl` verifies the
# chain — no `-k`) and at a fixed path for explicit `--cacert` use.
COPY mayfly-integration/fixtures/tls/ca.crt /usr/local/share/ca-certificates/mayfly-integration-ca.crt
COPY mayfly-integration/fixtures/tls/ca.crt /opt/mayfly/integration-ca.crt
RUN update-ca-certificates

# In-container e2e driver (010C): device auth, mint, certificate issuance, SSH.
COPY mayfly-integration/docker/test-runner/e2e /opt/e2e
RUN chmod -R 0755 /opt/e2e

USER runner
WORKDIR /home/runner
# Idle by default (compose sets `command: sleep infinity`); infra tests exec in.
CMD ["sleep", "infinity"]
