#!/usr/bin/env bash
# CORE-FR-02 (ST397): the core stack's install step 10-packages with stub dpkg-query, apt-get, systemctl and a root wrapper in a temp folder.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/10-packages"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: root commands go through a wrapper that only runs the stubs.
export STUB_DIR="$T"
export CORE_SUDO="$T/bin/rootcmd"
mkdir -p "$T/bin"

# Stubs log each call to $STUB_DIR/calls. "installed" lists the packages dpkg reports as installed; "apt_fail" makes apt-get fail.
cat > "$T/bin/dpkg-query" <<'STUB'
#!/usr/bin/env bash
echo "dpkg-query $*" >> "$STUB_DIR/calls"
pkg="${!#}"
if [ -f "$STUB_DIR/installed" ] && grep -Fxq "$pkg" "$STUB_DIR/installed"; then
  echo "install ok installed"
else
  echo "dpkg-query: no packages found matching $pkg" >&2
  exit 1
fi
STUB
cat > "$T/bin/apt-get" <<'STUB'
#!/usr/bin/env bash
echo "apt-get $* DEBIAN_FRONTEND=${DEBIAN_FRONTEND:-unset}" >> "$STUB_DIR/calls"
if [ "$1" = update ]; then
  if [ -f "$STUB_DIR/update_fail" ]; then echo "E: stub update failure" >&2; exit 100; fi
  touch "$STUB_DIR/updated"; exit 0
fi
[ "$1" = install ] || { echo "stub: unexpected apt-get $*" >&2; exit 1; }
# With a stale index (no update before) install fails as it does on a snapshot-reverted VM: 404 Not Found.
if [ ! -f "$STUB_DIR/updated" ]; then echo "E: Failed to fetch 404 Not Found" >&2; exit 100; fi
if [ -f "$STUB_DIR/apt_fail" ]; then echo "E: stub failure" >&2; exit 100; fi
shift
for arg in "$@"; do
  if [ "$arg" != -y ]; then echo "$arg" >> "$STUB_DIR/installed"; fi
done
STUB
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_DIR/calls"
echo "stub: systemctl must not run in 10-packages" >&2
exit 1
STUB
cat > "$T/bin/rootcmd" <<'STUB'
#!/usr/bin/env bash
echo "root $*" >> "$STUB_DIR/calls"
exec "$@"
STUB
chmod +x "$T/bin/dpkg-query" "$T/bin/apt-get" "$T/bin/systemctl" "$T/bin/rootcmd"
export PATH="$T/bin:$PATH"

step() { bash "$STEP" "$@"; }
reset() { rm -f "$T/installed" "$T/apt_fail" "$T/update_fail" "$T/updated"; : > "$T/calls"; }
set_installed() { : > "$T/installed"; for p in "$@"; do echo "$p" >> "$T/installed"; done; }
apt_calls() { grep -c '^apt-get ' "$T/calls" || true; }
update_calls() { grep -c '^apt-get update' "$T/calls" || true; }

# (1) The step is small, shellcheck-clean and rejects a bad or missing argument.
[ "$(wc -l < "$STEP")" -le 120 ] || fail "10-packages is over 120 lines"
shellcheck "$STEP" || fail "shellcheck on 10-packages"
if step bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if step > /dev/null 2>&1; then fail "accepted no argument"; fi

# (2) All missing: plan lists four installs and runs no apt-get; apply runs one apt-get for all four.
reset
set_installed
[ "$(step plan)" = "$(printf '%s\n' 'would: install bind9' 'would: install bind9-utils' 'would: install unbound' 'would: install chrony' 'changes: 4')" ] \
  || fail "plan with all missing did not list four installs and changes: 4"
[ "$(apt_calls)" -eq 0 ] || fail "plan ran apt-get"
[ "$(step apply)" = "$(printf '%s\n' 'done: install bind9' 'done: install bind9-utils' 'done: install unbound' 'done: install chrony' 'changes: 4')" ] \
  || fail "apply with all missing did not print four done lines and changes: 4"
[ "$(update_calls)" -eq 1 ] && [ "$(apt_calls)" -eq 2 ] || fail "apply did not run apt-get update once and install once"
grep -Fxq 'apt-get update DEBIAN_FRONTEND=noninteractive' "$T/calls" || fail "apply did not refresh the index non-interactively"
grep -Fxq 'apt-get install -y bind9 bind9-utils unbound chrony DEBIAN_FRONTEND=noninteractive' "$T/calls" \
  || fail "apply did not install the four packages non-interactively"
grep -Fxq 'root env DEBIAN_FRONTEND=noninteractive apt-get install -y bind9 bind9-utils unbound chrony' "$T/calls" \
  || fail "apt-get did not go through CORE_SUDO"

# (3) A rerun and the plan after it change nothing: changes: 0 and no second apt-get.
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ "$(apt_calls)" -eq 2 ] || fail "rerun ran apt-get again"

# (4) One missing: only that package is named.
reset
set_installed bind9 bind9-utils unbound
[ "$(step plan)" = "$(printf '%s\n' 'would: install chrony' 'changes: 1')" ] || fail "plan with one missing did not list chrony"
[ "$(apt_calls)" -eq 0 ] || fail "plan with one missing ran apt-get"
[ "$(step apply)" = "$(printf '%s\n' 'done: install chrony' 'changes: 1')" ] || fail "apply with one missing did not print one done line"
[ "$(update_calls)" -eq 1 ] && [ "$(apt_calls)" -eq 2 ] || fail "apply with one missing did not run apt-get update once and install once"
grep -Fxq 'apt-get install -y chrony DEBIAN_FRONTEND=noninteractive' "$T/calls" || fail "apply with one missing installed the wrong packages"

# (5) None missing: changes: 0 and no apt-get, in plan or apply.
reset
set_installed bind9 bind9-utils unbound chrony
[ "$(step plan)" = "changes: 0" ] || fail "plan with none missing did not end changes: 0"
[ "$(step apply)" = "changes: 0" ] || fail "apply with none missing did not end changes: 0"
[ "$(apt_calls)" -eq 0 ] || fail "none missing ran apt-get"

# (6) systemd-resolved is never touched: no systemctl call in any case above.
! grep -Eq '^systemctl' "$T/calls" || fail "10-packages ran systemctl"

# (7) An apt-get failure stops the step before any done line.
reset
set_installed
touch "$T/apt_fail"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed when apt-get failed"; fi
! grep -q '^done:' "$T/out" || fail "apply printed done after apt-get failed"

# (8) A failed index refresh is one error line and exit 1: no install runs and nothing is counted.
reset
set_installed
touch "$T/update_fail"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed when apt-get update failed"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "failed update did not print exactly one error line"
! grep -q '^changes:' "$T/out" || fail "failed update printed a changes line"
! grep -q '^apt-get install' "$T/calls" || fail "install ran after the update failed"

echo "ok: core-packages.test"
