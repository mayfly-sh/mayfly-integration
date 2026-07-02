# Compatibility Matrix — `mayfly-integration`

> The human view of `compatibility/versions.lock`: which exact crate revisions
> were validated together by each `mayfly-integration` version, under which
> shared wire-protocol version, with what result. The machine-readable pin lives
> in `versions.lock`; this table is the reviewed narrative. See ADR-0026
> ("Version compatibility strategy") and ADR-0013 (golden vectors).

## How a row gets written

1. A platform CI run (`.github/workflows/ci.yml`) assembles the superproject from
   the refs in `versions.lock` (or the CI matrix once releases exist).
2. If **all** gates pass — `integration` (CI profile, 11 phases), `systemd`
   fidelity (71 + 28), `security-checks`, `musl` static matrix, and golden-vector
   parity — the resolved crate SHAs (`scripts/workspace.sh` prints them) are
   written back into `versions.lock` and appended here as a new row.
3. Cross-crate compatibility is ultimately governed by `PROTOCOL_VERSION` + the
   golden vectors; this matrix layers *validated combinations* on top of that
   invariant — it does not replace it.

## Validated combinations

| integration | protocol | mayfly-server | mayfly-agent | mayfly-helper | mayfly-cli | e2e | systemd+install | failures | security | musl | cli-in-loop | date |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 0.1.0 | v1 | `411e555` | `14d70f0` | `2a8cd91` | `8390506` (not exercised) | ✓ 010C | ✓ 010E (71+28) | ✓ 010D | ✓ 010F | ✓ x86_64/aarch64 | — | 2026-07-01 |
| 0.1.0 | v1 | `411e555` | `14d70f0` | `2a8cd91` | `8390506` **built+exercised** | ✓ 31/31 | (not in `validate.sh`) | ✓ 30/30 | (not in `validate.sh`) | (host arch) | ✓ 66/66 (GitHub+Keycloak) | 2026-07-02 |

Legend: ✓ = green in the milestone/run noted; SHAs are `main` HEADs (no tagged crate
releases yet). Full SHAs are in `versions.lock`.

The **2026-07-02** row is the **014B P0 final local gate**: `tests/validate.sh` (dev
mode, profile=ci) built all four crates from source into all 5 images and ran the
CLI-in-the-loop suite (the real `mayfly` binary) against the live platform for both
providers, including the renewal→reconnect and CA-rotation→reconnect legs. The
`systemd+install`, `security`, and `musl` gates are owned by the platform-CI outer
loop (`.github/workflows/ci.yml`), not by `validate.sh`, so they carry over from the
2026-07-01 row (unchanged crate SHAs). Report:
`analysis/release/2026-07-02-014b-p0-final-gate-validation.md`.

## Notes & forward plan

- **Today:** all crates track `main`; this is a single pinned row. The structure
  is defined now so it fills in deterministically as releases land.
- **Once crates tag releases (Phase 4, ADR-0026):** CI expands to a small
  `{server, agent, helper}` tag matrix; each green cell becomes a row, and the
  blessed combination is tagged `mayfly-integration vX.Y.Z`.
- **Drift detection:** a scheduled (nightly) run rebuilds against the pinned refs
  to catch base-image and silent cross-repo drift independent of PR cadence.
- **Deploy-asset parity:** `90-mayfly.conf` is byte-pinned by a `mayfly-helper`
  unit test; the helper ref above is the guard for that cross-repo asset.
