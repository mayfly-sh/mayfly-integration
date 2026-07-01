#!/usr/bin/env bash
# Reconstitute the Mayfly "superproject" layout that the Docker builds assume.
#
# Every image builds the real crate source via a multi-stage `cargo build`, and
# the Docker build context is the SUPERPROJECT ROOT (`context: ..`) — the parent
# directory that must hold the sibling crate repos at fixed relative paths:
#
#   <workspace-root>/
#     mayfly-integration/   <- this repo
#     mayfly-server/        <- sibling (built into the server image)
#     mayfly-agent/         <- sibling (built into the managed-host image)
#     mayfly-helper/        <- sibling (built + deploy assets reused)
#     mayfly-cli/           <- sibling (built into the test-runner image, 014B)
#
# This is build-time coupling only: integration depends on the crates; no crate
# depends on integration (ADR-0026). Two modes:
#
#   dev   (default)  use the sibling repos already checked out in the workspace.
#   ci               clone the sibling repos via git into the workspace root.
#   ensure           sync the .dockerignore + report sibling presence (no clone,
#                    no failure) — used by bootstrap.sh so the no-stack tests run.
#
# Repo URLs and refs are configurable via environment variables; the refs default
# to the validated pins in compatibility/versions.lock (falling back to `main`).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

MODE="${1:-${MAYFLY_WORKSPACE_MODE:-dev}}"

# The Docker build context root is, by construction, the parent of this repo
# (compose uses `context: ..`). Do not relocate it — that would break the build
# context. CI clones the siblings here; dev expects them here already.
WORKSPACE_ROOT="$(cd "$INTEGRATION_DIR/.." && pwd)"
export WORKSPACE_ROOT

# Crates required to BUILD the images (server image needs server; managed-host
# image needs agent + helper; test-runner image needs the CLI as of 014B, so the
# validation suite can drive the real `mayfly` binary against the live platform).
BUILD_CRATES=(mayfly-server mayfly-agent mayfly-helper mayfly-cli)
ALL_CRATES=(mayfly-server mayfly-agent mayfly-helper mayfly-cli)

# Default repo URLs (HTTPS so CI clones without SSH keys; override for SSH/forks).
: "${MAYFLY_GIT_BASE:=https://github.com/mayfly-sh}"
: "${MAYFLY_SERVER_REPO:=${MAYFLY_GIT_BASE}/mayfly-server.git}"
: "${MAYFLY_AGENT_REPO:=${MAYFLY_GIT_BASE}/mayfly-agent.git}"
: "${MAYFLY_HELPER_REPO:=${MAYFLY_GIT_BASE}/mayfly-helper.git}"
: "${MAYFLY_CLI_REPO:=${MAYFLY_GIT_BASE}/mayfly-cli.git}"

# Default refs come from compatibility/versions.lock (the validated pins), unless
# overridden in the environment. lib provides INTEGRATION_DIR.
LOCKFILE="$INTEGRATION_DIR/compatibility/versions.lock"
lock_ref() { # lock_ref KEY  -> echoes the pinned ref or empty
  [ -f "$LOCKFILE" ] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$LOCKFILE" | head -n1 | tr -d '"'
}
: "${MAYFLY_SERVER_REF:=$(lock_ref MAYFLY_SERVER_REF)}"; : "${MAYFLY_SERVER_REF:=main}"
: "${MAYFLY_AGENT_REF:=$(lock_ref MAYFLY_AGENT_REF)}";   : "${MAYFLY_AGENT_REF:=main}"
: "${MAYFLY_HELPER_REF:=$(lock_ref MAYFLY_HELPER_REF)}"; : "${MAYFLY_HELPER_REF:=main}"
: "${MAYFLY_CLI_REF:=$(lock_ref MAYFLY_CLI_REF)}";       : "${MAYFLY_CLI_REF:=main}"

repo_url() { case "$1" in
  mayfly-server) echo "$MAYFLY_SERVER_REPO" ;; mayfly-agent) echo "$MAYFLY_AGENT_REPO" ;;
  mayfly-helper) echo "$MAYFLY_HELPER_REPO" ;; mayfly-cli) echo "$MAYFLY_CLI_REPO" ;;
esac; }
repo_ref() { case "$1" in
  mayfly-server) echo "$MAYFLY_SERVER_REF" ;; mayfly-agent) echo "$MAYFLY_AGENT_REF" ;;
  mayfly-helper) echo "$MAYFLY_HELPER_REF" ;; mayfly-cli) echo "$MAYFLY_CLI_REF" ;;
esac; }

# Place the canonical .dockerignore at the build-context root so the assembled
# context stays lean regardless of which mode reconstituted it.
sync_dockerignore() {
  cp "$INTEGRATION_DIR/.dockerignore" "$WORKSPACE_ROOT/.dockerignore"
  log "synced .dockerignore -> $WORKSPACE_ROOT/.dockerignore"
}

# Resolve and print the actual checked-out SHAs (used to refresh versions.lock).
print_resolved() {
  log "resolved sibling revisions:"
  for c in "${ALL_CRATES[@]}"; do
    if [ -d "$WORKSPACE_ROOT/$c/.git" ]; then
      printf '  %-16s %s\n' "$c" "$(git -C "$WORKSPACE_ROOT/$c" rev-parse HEAD)" >&2
    else
      printf '  %-16s (absent)\n' "$c" >&2
    fi
  done
}

clone_or_update() { # clone_or_update <crate>
  local crate="$1" url ref dest
  url="$(repo_url "$crate")"; ref="$(repo_ref "$crate")"; dest="$WORKSPACE_ROOT/$crate"
  if [ -d "$dest/.git" ]; then
    log "updating $crate ($ref) in $dest"
    git -C "$dest" fetch --depth 1 origin "$ref" 2>/dev/null || git -C "$dest" fetch origin
    git -C "$dest" checkout -q --detach FETCH_HEAD 2>/dev/null || git -C "$dest" checkout -q "$ref"
  else
    log "cloning $crate ($ref) <- $url"
    if git clone --depth 1 --branch "$ref" "$url" "$dest" 2>/dev/null; then :; else
      # ref is a SHA (not a branch/tag): full clone then checkout.
      git clone "$url" "$dest"
      git -C "$dest" checkout -q "$ref"
    fi
  fi
}

require_siblings() { # die if a build crate is missing
  local missing=0 c
  for c in "${BUILD_CRATES[@]}"; do
    if [ ! -d "$WORKSPACE_ROOT/$c" ]; then
      log "MISSING sibling: $WORKSPACE_ROOT/$c"; missing=1
    fi
  done
  if [ "$missing" = 1 ]; then
    die "dev mode needs the sibling crate repos beside this one. Clone them into $WORKSPACE_ROOT, or run: scripts/workspace.sh ci"
  fi
}

case "$MODE" in
  dev)
    log "workspace: DEV mode (using siblings in $WORKSPACE_ROOT)"
    require_siblings
    sync_dockerignore
    print_resolved
    ;;
  ci)
    log "workspace: CI mode (cloning siblings into $WORKSPACE_ROOT)"
    for c in "${ALL_CRATES[@]}"; do clone_or_update "$c"; done
    sync_dockerignore
    print_resolved
    ;;
  ensure)
    # Non-fatal: just make builds possible if siblings happen to be present.
    sync_dockerignore
    for c in "${BUILD_CRATES[@]}"; do
      [ -d "$WORKSPACE_ROOT/$c" ] || log "note: sibling $c not present yet (run scripts/workspace.sh ci or clone it for image builds)"
    done
    ;;
  *)
    die "unknown mode '$MODE' (expected: dev | ci | ensure)"
    ;;
esac
log "workspace ready (mode=$MODE, root=$WORKSPACE_ROOT)"
