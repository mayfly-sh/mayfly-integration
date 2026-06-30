# Developer setup

## Prerequisites

- Docker Engine **24+** with the Docker **Compose v2** plugin (`docker compose`).
- `git`, `bash`, `jq`. ~2 GB free disk (the first build compiles three Rust binaries).
- For local crate edits: a Rust toolchain (the *images* build Rust in-container, so
  a host toolchain is only needed if you build crates outside Docker).

## Option A — develop inside the workspace (recommended)

Keep all repos side by side (the "superproject"):

```
mayfly/
├── mayfly-integration/   # this repo
├── mayfly-server/
├── mayfly-agent/
├── mayfly-helper/
├── mayfly-cli/
└── .cursor/              # shared engineering brain (not a dependency)
```

Clone the crates beside this repo (any URL/branch you work on), then:

```bash
cd mayfly-integration
./scripts/workspace.sh dev     # verify siblings + sync build-context .dockerignore
./scripts/bootstrap.sh         # .env + artifacts/
./scripts/build.sh             # build all images from the sibling source
./scripts/up.sh                # bring up; block until healthy
```

Edits in any sibling crate are picked up on the next `./scripts/build.sh`
(images build that source directly).

## Option B — standalone checkout (CI-like)

Clone only this repo, then let it fetch the crates:

```bash
git clone git@github.com:mayfly-sh/mayfly-integration.git
cd mayfly-integration
./scripts/workspace.sh ci      # clones server/agent/helper/cli at pinned refs
./scripts/bootstrap.sh
./scripts/build.sh && ./scripts/up.sh
```

Point at forks/branches via `MAYFLY_GIT_BASE`, `MAYFLY_<CRATE>_REPO`,
`MAYFLY_<CRATE>_REF` (see [workspace-layout.md](workspace-layout.md)).

## Running tests

See [running-locally.md](running-locally.md) for the full suite matrix. Quick:

```bash
MAYFLY_SKIP_BUILD=1 ./tests/run.sh          # CI profile: infra + e2e + failures
./tests/run-systemd.sh                      # systemd fidelity + installer (needs cgroup v2)
./tests/security-checks.sh                  # static production-readiness checks
```

## Conventions

- Scripts are deterministic + idempotent; no blind sleeps (poll predicates via
  `scripts/lib.sh:poll_until`).
- All secrets/fixtures here are **TEST-ONLY** — never reuse them anywhere real.
- Do not add a dependency from a crate to this repo. The direction is one-way
  (ADR-0026). Cross-cutting platform assets belong here, not in a crate.
