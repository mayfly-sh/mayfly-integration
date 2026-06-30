# Running locally

All commands run from the repo root (`cd mayfly-integration`). Reconstitute the
workspace once per session (`./scripts/workspace.sh dev`), then:

## Lifecycle scripts

| Command | Does |
|---|---|
| `./scripts/workspace.sh dev` | verify sibling crates + sync build-context `.dockerignore` |
| `./scripts/bootstrap.sh` | write `.env` from `.env.example`, make `artifacts/`, sync `.dockerignore` (idempotent) |
| `./scripts/build.sh` | build all images (CI profile; `MAYFLY_PROFILE=systemd` for fidelity) |
| `./scripts/up.sh` | bring up; block until every service is healthy (compose `--wait`) |
| `./scripts/logs.sh [svc]` | collect per-component logs into `artifacts/<ts>/` |
| `./scripts/down.sh` | stop, keep volumes |
| `./scripts/teardown.sh` | stop + remove volumes (clean rerun) |

## Test suites

| Command | Profile | Proves |
|---|---|---|
| `MAYFLY_SKIP_BUILD=1 ./tests/run.sh` | CI | 11 phases: 010B infra + 010C happy-path e2e + 010D failure injection |
| `./tests/e2e.sh` | CI | the complete happy path only (self-managed bring-up + `down -v`); 16 assertions |
| `./tests/failures.sh` | CI | failure injection & lifecycle (D1–D6), fail-closed/rollback |
| `./tests/run-systemd.sh` | systemd | real PID-1 systemd units (71) + installer validation (28) |
| `./tests/security-checks.sh` | none | static: no test hooks / insecure defaults / elevated caps on the ship path |

Useful env: `MAYFLY_SKIP_BUILD=1` (reuse built images), `MAYFLY_KEEP_UP=1`
(leave the stack up after `e2e.sh`), `MAYFLY_PROFILE=systemd`.

## Image builds need the crate source

`build.sh`/`run.sh` build the real crate source via `context: ..`. If you see a
build error like `"mayfly-server": not found` in the COPY step, the sibling repos
are missing — run `./scripts/workspace.sh dev` (workspace) or
`./scripts/workspace.sh ci` (clone them). The no-stack tests (`compose config`,
bootstrap idempotency, startup ordering) do **not** need the crates.

## Troubleshooting

See the **Troubleshooting** section of `../README.md` (daemon not running, server
`MAYFLY_*` config parse, agent enrollment retry on a bare `up`, e2e VerifyState
drift, systemd cgroup/capability requirements, D6 partition timing).
