# Running CI

The platform pipeline lives in `.github/workflows/ci.yml` and is the
**assembled-system gate** for Mayfly (ADR-0026 "outer loop"). It reconstitutes
the superproject (this repo + sibling crate repos cloned at pinned refs), then
runs every cross-repository gate.

## Jobs

| Job | What it does |
|---|---|
| `cross-repo-build` (matrix: server/agent/helper) | `fmt` + `clippy -D warnings` + `test` + `build --release`, plus `golden_vectors` for server/agent |
| `golden-parity` (optional) | cross-repo vendored-vector parity — only when `MAYFLY_BRAIN_REPO` is set (the canonical vectors live in the shared `.cursor` brain, which is not a repo here; otherwise skipped — see R-INT-7) |
| `security-checks` | builds the shipped binaries + runs `tests/security-checks.sh` (no test hooks / insecure defaults / elevated caps on the ship path) |
| `integration` | `tests/run.sh` — CI profile, 11 phases (infra + e2e + failures); uploads `artifacts/` |
| `cli-validation` (014B) | `tests/cli.sh` — builds the real `mayfly` CLI into the test-runner and drives every command group vs the live platform for **both** providers (GitHub + RS256 `mock-keycloak`); uploads `artifacts/` |
| `systemd` | `tests/run-systemd.sh` — real PID-1 systemd (71) + installer (28); uploads `artifacts/` |
| `compose-validate` | `docker compose config -q` for both profiles (fast, no stack, no crates) |
| `musl` (matrix: x86_64/aarch64) | `cross` static builds of agent + helper; asserts statically linked; uploads binaries |
| `compatibility` | asserts the assembled crate SHAs match `compatibility/versions.lock` (warn-only on the nightly drift run) |
| `ci-complete` | single required status; fails if any job failed |

## How the superproject is assembled

Every job that needs the crate source runs `./scripts/workspace.sh ci`, which
clones `mayfly-server/agent/helper/cli` into the **context root** (the parent of
the checkout) at the refs pinned in `compatibility/versions.lock`, and syncs the
build-context `.dockerignore`. No crate depends on this repo; the clone is
build-time only.

## Configuration

| Variable | Purpose | Default |
|---|---|---|
| `MAYFLY_GIT_BASE` | base for sibling clone URLs | `https://github.com/mayfly-sh` (set in the workflow `env`) |
| `MAYFLY_<CRATE>_REPO` | per-crate clone URL | `${MAYFLY_GIT_BASE}/mayfly-<crate>.git` |
| `MAYFLY_<CRATE>_REF` | per-crate ref | `compatibility/versions.lock`, else `main` |
| `vars.MAYFLY_BRAIN_REPO` | repo URL of the shared `.cursor` brain (enables `golden-parity`) | unset (job no-ops) |

## Triggers

- `push` to `main`, `pull_request`, `workflow_dispatch`.
- `schedule` (nightly, `0 5 * * *`): drift run — rebuild against pinned refs to
  catch base-image / silent cross-repo drift. On `schedule`, the `compatibility`
  job warns rather than fails when refs have advanced.

## Per-crate inner loop (separate)

Fast, Docker-free `fmt`/`clippy`/`test`/`build` per crate is intended to live in
each crate repo's own `.github/` (ADR-0026 "CI responsibilities"); wiring that
into the crate repos is a follow-up (it requires changes in those repos, out of
scope for the extraction). A crate `main` merge / tag should `workflow_dispatch`
this platform pipeline against the new ref to surface cross-repo breakage early.
