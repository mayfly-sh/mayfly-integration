# Repository ownership

> Authoritative ownership for the whole platform lives in the shared brain
> (`.cursor/ownership.md`). This is the repo-local summary for the
> **Platform / Integration** area introduced with this repository (ADR-0026).

## Area: Platform / Integration

**Owns** the entire `mayfly-integration` repository:

- Docker assembly (all Dockerfiles, both compose files, base-image digest pins).
- Provisioning/bootstrap scripts and the dual-mode `workspace.sh`.
- Mock services (`mock-github`; future mock Keycloak/OIDC).
- The test runner and all cross-cutting suites: acceptance / lifecycle (`e2e`),
  failure-injection / chaos (`failures`), systemd-fidelity (`systemd`), installer
  (`install`), infrastructure (`test_*`), `security-checks`, and future
  performance + benchmark suites.
- Fixtures (TEST-ONLY), the `compatibility/` matrix, future Kubernetes manifests,
  integration documentation, and the platform CI pipeline.

## Boundaries (MUST NOT)

- Contain crate business logic.
- Be depended on by any crate (compile, link, or runtime). **One-way only.**
- Gate a crate's *inner* loop — each crate keeps its own fast standalone CI.
- Fork the engineering brain — `.cursor/` stays a single shared memory.

## Consumes (owned elsewhere)

- Crate **source** — built from pinned refs (`mayfly-server/agent/helper`).
- Crate **deploy assets** — `mayfly-helper/deploy/{sshd/90-mayfly.conf,
  docker/systemctl-shim.sh}` (the `90-mayfly.conf` byte-parity guard stays a
  `mayfly-helper` unit test; pin the helper ref in `versions.lock`).
- **Golden vectors** — canonical in the shared brain `.cursor/contracts/golden`.

## Required reviews

- **architecture-review** + **repository-review** for structural changes.
- **security-review** whenever fixtures, container privileges, or fault-injection
  hooks change (R-INT-4 / R-INT-6 are CI-asserted by `tests/security-checks.sh`).

## Must update on change

- `compatibility/{versions.lock,matrix.md}` when validated crate refs change.
- Shared brain: `.cursor/outputs/analysis/architecture/integration-environment.md`,
  the CI guide, ADR-0014 / ADR-0026, `state/architecture.json` (the
  `mayfly-integration` repo entry), `.cursor/ownership.md`, `dependency-graph.md`.
