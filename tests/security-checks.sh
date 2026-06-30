#!/usr/bin/env bash
# Production-readiness security checks (milestone 010F).
#
# Fast, static, no-Docker assertions that the SHIPPED artifacts (the per-repo
# deploy/ trees + the release binaries) carry NO test-only fault-injection
# hooks, NO insecure defaults, and NO debug configuration. The fault-injection
# machinery added in 010D and the elevated test-container privileges added in
# 010E must live ONLY under mayfly-integration/ (and the helper's deploy/docker
# test shim), never on the real install path. Closes the CI half of R-INT-4/6.
#
# Usage:  mayfly-integration/tests/security-checks.sh
# Exit:   0 = all checks pass; 1 = at least one violation.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

rc=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; rc=1; }

# grep helper limited to the SHIPPED deploy trees (never mayfly-integration/).
DEPLOY_DIRS=(mayfly-agent/deploy mayfly-helper/deploy)
PROD_UNITS=(mayfly-agent/deploy/systemd/mayfly-agent.service mayfly-helper/deploy/systemd/mayfly-helper.service)
INSTALLERS=(mayfly-agent/deploy/install.sh mayfly-helper/deploy/install.sh)

echo "== 010F production-readiness security checks =="

# 1. The test-only systemctl SHIM must not be on the real install path. It lives
#    under mayfly-helper/deploy/docker (a clearly-named test dir) and must never
#    be referenced by the production installers or units.
if grep -RInq 'systemctl-shim' "${PROD_UNITS[@]}" "${INSTALLERS[@]}" 2>/dev/null; then
  fail "production installers/units reference the test systemctl-shim"
else
  pass "no systemctl-shim reference on the production install path"
fi

# 2. No reload-fail fault-injection hook anywhere outside mayfly-integration/ and the
#    helper's deploy/docker test shim.
hits="$(grep -RIl 'MAYFLY_INJECT_RELOAD_FAIL' . 2>/dev/null \
  | grep -v -e '^\./mayfly-integration/' -e '^\./mayfly-helper/deploy/docker/' -e '^\./\.cursor/' || true)"
if [ -n "$hits" ]; then
  fail "reload-fail injection hook leaked outside test infra:"$'\n'"$hits"
else
  pass "reload-fail injection hook confined to test infra"
fi

# 3. The intruder login account (010D wrong-principal probe) is integration-only.
hits="$(grep -RIl 'mayfly-intruder' . 2>/dev/null \
  | grep -v -e '^\./mayfly-integration/' -e '^\./\.cursor/' || true)"
if [ -n "$hits" ]; then
  fail "mayfly-intruder test account leaked outside mayfly-integration/:"$'\n'"$hits"
else
  pass "mayfly-intruder confined to mayfly-integration/"
fi

# 4. No production installer or systemd unit enables insecure TLS.
if grep -RInqE 'allow_insecure_tls[[:space:]]*=[[:space:]]*true|MAYFLY_AGENT_ALLOW_INSECURE_TLS=true' \
     "${DEPLOY_DIRS[@]}" 2>/dev/null; then
  fail "a production deploy asset enables allow_insecure_tls"
else
  pass "no production deploy asset enables insecure TLS"
fi

# 5. Elevated container caps (010E test sandbox) must not appear in any shipped
#    deploy asset — only in integration compose/tests.
hits="$(grep -RIl -e 'SYS_ADMIN' -e 'SETPCAP' . 2>/dev/null \
  | grep -v -e '^\./mayfly-integration/' -e '^\./\.cursor/' || true)"
if [ -n "$hits" ]; then
  fail "elevated test caps (SYS_ADMIN/SETPCAP) referenced outside test infra:"$'\n'"$hits"
else
  pass "elevated test caps confined to mayfly-integration/"
fi

# 6. Release profiles strip symbols and abort on panic (no debug bloat / unwind
#    tables) for both shipped binaries.
for crate in mayfly-agent mayfly-helper; do
  if grep -A12 '^\[profile.release\]' "$crate/Cargo.toml" | grep -q 'strip = true' \
     && grep -A12 '^\[profile.release\]' "$crate/Cargo.toml" | grep -q 'panic = "abort"'; then
    pass "$crate release profile strips symbols + panic=abort"
  else
    fail "$crate release profile is missing strip/panic hardening"
  fi
done

# 7. If release binaries are present, prove they contain no test-only injection
#    strings (defence in depth; the hooks are shell/integration-only anyway).
for bin in mayfly-agent/target/release/mayfly-agent mayfly-helper/target/release/mayfly-helper; do
  if [ -f "$bin" ]; then
    if strings "$bin" 2>/dev/null | grep -qE 'MAYFLY_INJECT_RELOAD_FAIL|mayfly-intruder'; then
      fail "release binary $bin contains a test-only injection string"
    else
      pass "release binary $(basename "$bin") free of test-only injection strings"
    fi
  else
    printf '  SKIP  %s not built (run cargo build --release)\n' "$bin"
  fi
done

echo "=============================================="
[ "$rc" -eq 0 ] && echo "ALL PRODUCTION-READINESS SECURITY CHECKS PASSED" \
                || echo "SECURITY CHECKS FAILED"
exit "$rc"
