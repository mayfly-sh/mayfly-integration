# Version compatibility

Goal: make "these exact crate revisions were proven to work together end-to-end"
a first-class, reviewable artifact. See ADR-0026 ("Version compatibility
strategy") and ADR-0013 (golden vectors).

## Artifacts

- **`compatibility/versions.lock`** — machine-readable pin (`KEY=VALUE`,
  sourceable by shell, parsed by `scripts/workspace.sh`). Records this
  environment's `INTEGRATION_VERSION`, the shared `PROTOCOL_VERSION`, and the
  exact `MAYFLY_SERVER_REF` / `MAYFLY_AGENT_REF` / `MAYFLY_HELPER_REF` /
  `MAYFLY_CLI_REF` (git SHAs today; tags once releases exist).
- **`compatibility/matrix.md`** — the human table: integration version × crate
  versions × protocol version × result (e2e / systemd / failures / security / musl).
- **`VERSION`** — this repo's own semver (the environment is a product too).

## How a combination gets blessed

1. CI assembles the superproject from the refs in `versions.lock` (or, once
   releases exist, a small `{server,agent,helper}` tag matrix).
2. If **all** platform gates pass (integration, systemd, security, musl, and
   golden parity where available), the resolved SHAs (`workspace.sh` prints them)
   are written back into `versions.lock` and appended as a row in `matrix.md`.
3. A blessed combination is tagged `mayfly-integration vX.Y.Z`; that tag's
   `versions.lock` is the artifact of record.

## Invariants

- **Protocol is the real invariant.** Cross-crate compatibility is ultimately
  governed by `PROTOCOL_VERSION` + golden vectors (gated in CI). The matrix layers
  *validated combinations* on top; it does not replace the protocol gate.
- **One-way dependency.** This repo consumes crate versions; it is never a source
  of them. The crates stay independently versioned.
- **Pinned, then matrixed.** Until releases exist, CI pins all crates to `main`
  HEAD (today's implicit behaviour, made explicit). Tag matrices come later
  (ADR-0026 Phase 4).
- **Drift detection.** A nightly platform run rebuilds against the pinned refs to
  catch base-image and silent cross-repo drift; the `compatibility` CI job warns
  (not fails) on drift for scheduled runs and fails on PRs.

## Current state (2026-07-01)

All crates track `main`; `versions.lock` records the validated `main` SHAs and
`matrix.md` has one row (`integration 0.1.0`, protocol v1). No tagged crate
releases yet, so there is nothing to matrix beyond this single pinned row.
