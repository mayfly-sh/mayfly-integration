# Repository architecture — `mayfly-integration`

`mayfly-integration` is the **platform integration** repository for Mayfly: a
dedicated, versioned home for everything that integrates the independently-versioned
crates into one working system and proves they work together. It was extracted
from the former top-level `integration/` directory in milestone **014A**
(implements **ADR-0026**).

## What it owns

- **Docker assembly** — every `Dockerfile` + both compose files (`docker-compose.yml`
  CI profile, `docker-compose.systemd.yml` fidelity overlay) and the base-image
  digest pins (`.env.example`).
- **Provisioning / bootstrap** — `scripts/` (`bootstrap.sh`, `build.sh`, `up.sh`,
  `down.sh`, `teardown.sh`, `logs.sh`, `lib.sh`, and the new `workspace.sh`).
- **Mock services** — deterministic `mock-github` (Device-Flow/REST stand-in).
  A mock Keycloak/OIDC service would land here too as provider coverage grows.
- **Test runner + suites** — the only judge (`test-runner`) plus acceptance/
  lifecycle (`tests/e2e.sh`), failure-injection / chaos (`tests/failures.sh`),
  systemd-fidelity (`tests/systemd.sh`), installer (`tests/install.sh`),
  infrastructure checks (`tests/test_*.sh`), and `tests/security-checks.sh`.
  Future performance + benchmark suites land under `tests/` (`perf/`, `bench/`).
- **Fixtures** — TEST-ONLY pinned material (`fixtures/tls/`, `github-identity.json`).
- **Generated artifacts** — `artifacts/` run outputs (gitignored; CI uploads them).
- **Compatibility matrices** — `compatibility/versions.lock` + `compatibility/matrix.md`.
- **Platform CI** — `.github/workflows/ci.yml` (the assembled-system gate).
- **Future Kubernetes** — `kustomize/` | `helm/` (new home, ADR-0026 §layout).

## What it does NOT own

- Crate business logic (`mayfly-server`, `mayfly-agent`, `mayfly-helper`,
  `mayfly-cli`) — those repos are completely independent.
- Per-crate `deploy/*` (systemd units, installers, `90-mayfly.conf` template,
  `systemctl-shim.sh`) — owned by the crates; this repo **consumes** them.
- The engineering brain (`.cursor/`) — one shared cross-repo memory, referenced
  exactly as the crate repos reference it; NOT vendored here (ADR-0026).

## Dependency model (one-way, build-time only)

```
mayfly-integration ──builds release binaries from──▶ mayfly-server   (context: .., pinned ref)
mayfly-integration ──builds release binaries from──▶ mayfly-agent
mayfly-integration ──builds release binaries from──▶ mayfly-helper
mayfly-integration ──reuses deploy assets from────▶ mayfly-helper/deploy/{sshd/90-mayfly.conf,
                                                                          docker/systemctl-shim.sh}
mayfly-integration ──(does NOT reference)──────────  mayfly-cli      (excluded via .dockerignore)

# Reverse edges: NONE. No crate depends on mayfly-integration. No cycle.
```

There is **no library/import dependency** — the harness builds whatever crate
source it is pointed at. The `context: ..` Docker build assumes the sibling crate
repos sit beside this one (the "superproject layout"); `scripts/workspace.sh`
reconstitutes that layout in dev (siblings) and CI (clone). See
[workspace-layout.md](workspace-layout.md).

## Topology of the running environment

Four roles on one isolated bridge (`mayfly-net`), service-name DNS aliases:
`mock-github` (GitHub stand-in) · `mayfly-server` (control plane, HTTPS :8443) ·
`managed-host` (real `sshd` + root `mayfly-helper` + unprivileged `mayfly-agent`,
shared PID ns) · `test-runner` (in-network probes + assertions). Full design and
the per-assertion happy-path are in `README.md` and the shared brain's
`.cursor/outputs/analysis/architecture/integration-environment.md` (ADR-0014).

## Versioning

`mayfly-integration` carries its own semver (`VERSION`). It pins the **inputs** it
validated in `compatibility/versions.lock` (crate refs + protocol version) — the
crates remain independently versioned and share one wire-protocol version. See
[version-compatibility.md](version-compatibility.md).
