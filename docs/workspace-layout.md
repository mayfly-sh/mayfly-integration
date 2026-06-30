# Workspace layout & build-context model

Every Mayfly image builds the **real crate source** with a multi-stage
`cargo build --release --locked`, and the Docker build context is the
**superproject root** (`context: ..` in both compose files). A build therefore
assumes the sibling crate repos exist at fixed relative paths next to this repo:

```
<workspace-root>/                 # = the Docker build context (..)
├── mayfly-integration/           # THIS repo
│   ├── docker/ …                 # COPY mayfly-integration/docker/... (context-relative)
│   ├── fixtures/ …               # COPY mayfly-integration/fixtures/...
│   ├── scripts/workspace.sh      # reconstitutes this layout
│   └── .dockerignore             # canonical; synced to <workspace-root>/.dockerignore
├── mayfly-server/                # COPY mayfly-server  (built into the server image)
├── mayfly-agent/                 # COPY mayfly-agent   (built into managed-host)
├── mayfly-helper/                # COPY mayfly-helper  (+ deploy assets reused)
└── mayfly-cli/                   # not consumed by any image today (excluded)
```

Because the Dockerfiles `COPY mayfly-integration/...` **and** `COPY mayfly-server`
(etc.) from the same context, the integration checkout directory MUST be named
`mayfly-integration` and the crate checkouts MUST keep their repo names. This is
satisfied automatically in both modes (below).

## `.dockerignore` placement

Docker reads `.dockerignore` from the **context root**, i.e. `<workspace-root>`,
not from this repo. The canonical file lives here (`./.dockerignore`) and
`scripts/workspace.sh` copies it to `<workspace-root>/.dockerignore` (dev and CI).
`scripts/bootstrap.sh` calls `workspace.sh ensure`, so any `build.sh`/`run.sh`
path syncs it first. It excludes `**/target`, `**/.git`, `.cursor`, `mayfly-cli`,
`mayfly-integration/artifacts`, and scratch DBs.

## Modes

`scripts/workspace.sh <mode>` reconstitutes the layout:

| Mode | Use | Behaviour |
|---|---|---|
| `dev` (default) | local workspace with siblings already checked out | verifies `mayfly-server/agent/helper` exist beside this repo; syncs `.dockerignore`; prints resolved SHAs. Dies if a build crate is missing. |
| `ci` | fresh machine / GitHub Actions | clones `mayfly-server/agent/helper/cli` into `<workspace-root>` at pinned refs; syncs `.dockerignore`; prints resolved SHAs. |
| `ensure` | called by `bootstrap.sh` | syncs `.dockerignore`; warns (does not fail) if siblings are absent, so no-stack tests (`compose config`, idempotency) still run. |

### Configuration (env)

| Variable | Default |
|---|---|
| `MAYFLY_GIT_BASE` | `https://github.com/mayfly-sh` |
| `MAYFLY_SERVER_REPO` / `_AGENT_` / `_HELPER_` / `_CLI_REPO` | `${MAYFLY_GIT_BASE}/mayfly-<crate>.git` |
| `MAYFLY_SERVER_REF` / `_AGENT_` / `_HELPER_` / `_CLI_REF` | the pin in `compatibility/versions.lock`, else `main` |

The build-context root is, by construction, the parent of this repo
(`INTEGRATION_DIR/..`); it is not relocatable without breaking `context: ..`.
In GitHub Actions the checkout lands at
`/home/runner/work/mayfly-integration/mayfly-integration`, so the context root is
`/home/runner/work/mayfly-integration/` and CI clones the siblings there.
