#!/usr/bin/env bash
# CORE-FR-02 (ST397), SI-FR-05 (ST473): the core stack's install step 10-packages with stub dpkg-query, apt-get, systemctl and a root wrapper in a temp folder.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/10-packages"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: root commands go through a wrapper that only runs the stubs, and the index is a folder in $T.
export STUB_DIR="$T"
export CORE_SUDO="$T/bin/rootcmd"
export CORE_APT_LISTS="$T/lists"
mkdir -p "$T/bin"

# Stubs log each call to $STUB_DIR/calls. "installed" lists the packages dpkg reports as installed; "apt_fail" makes apt-get install fail with a non-404 error.
# A successful update writes a fresh list file, as apt does. Install fails with 404 until an update has run (or the "updated" marker is set).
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
  touch "$STUB_DIR/updated"; touch "$CORE_APT_LISTS/stub_Packages"; exit 0
fi
[ "$1" = install ] || { echo "stub: unexpected apt-get $*" >&2; exit 1; }
# With a stale index (no update before) install fails as it does on a snapshot-reverted VM: 404 Not Found.
if [ ! -f "$STUB_DIR/updated" ] || [ -f "$STUB_DIR/install_404" ]; then echo "E: Failed to fetch 404 Not Found" >&2; exit 100; fi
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
# reset: no packages, no update yet, an empty index (stale). lists_fresh and lists_stale set the index's age.
reset() { rm -f "$T/installed" "$T/apt_fail" "$T/update_fail" "$T/updated" "$T/install_404";rm -rf "$CORE_APT_LISTS"; mkdir -p "$CORE_APT_LISTS"; : > "$T/calls"; }
lists_fresh() { rm -rf "$CORE_APT_LISTS"; mkdir -p "$CORE_APT_LISTS"; touch "$CORE_APT_LISTS/stub_Packages"; }
lists_stale() { rm -rf "$CORE_APT_LISTS"; mkdir -p "$CORE_APT_LISTS"; touch -d '2 days ago' "$CORE_APT_LISTS/stub_Packages"; }
set_installed() { : > "$T/installed"; for p in "$@"; do echo "$p" >> "$T/installed"; done; }
apt_calls() { grep -c '^apt-get ' "$T/calls" || true; }
update_calls() { grep -c '^apt-get update' "$T/calls" || true; }

# (1) The step is small, shellcheck-clean and rejects a bad or missing argument.
[ "$(wc -l < "$STEP")" -le 120 ] || fail "10-packages is over 120 lines"
shellcheck "$STEP" || fail "shellcheck on 10-packages"
if step bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if step > /dev/null 2>&1; then fail "accepted no argument"; fi

# (2) All missing, index older than 24 hours: plan lists four installs and runs no apt-get; apply refreshes once, then installs all four in one apt-get.
reset
lists_stale
set_installed
[ "$(step plan)" = "$(printf '%s\n' 'would: install bind9' 'would: install bind9-utils' 'would: install unbound' 'would: install chrony' 'changes: 4')" ] \
  || fail "plan with all missing did not list four installs and changes: 4"
[ "$(apt_calls)" -eq 0 ] || fail "plan ran apt-get"
[ "$(step apply)" = "$(printf '%s\n' 'done: install bind9' 'done: install bind9-utils' 'done: install unbound' 'done: install chrony' 'changes: 4')" ] \
  || fail "apply with all missing did not print four done lines and changes: 4"
[ "$(update_calls)" -eq 1 ] && [ "$(apt_calls)" -eq 2 ] || fail "stale apply did not run apt-get update once and install once"
[ "$(grep -m1 '^apt-get ' "$T/calls")" = 'apt-get update DEBIAN_FRONTEND=noninteractive' ] || fail "stale apply did not refresh the index before installing"
grep -Fxq 'apt-get install -y bind9 bind9-utils unbound chrony DEBIAN_FRONTEND=noninteractive' "$T/calls" \
  || fail "apply did not install the four packages non-interactively"
grep -Fxq 'root env DEBIAN_FRONTEND=noninteractive apt-get install -y bind9 bind9-utils unbound chrony' "$T/calls" \
  || fail "apt-get did not go through CORE_SUDO"

# (3) A rerun and the plan after it change nothing: changes: 0 and no second apt-get.
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ "$(apt_calls)" -eq 2 ] || fail "rerun ran apt-get again"

# (4) One missing, index older than 24 hours: only that package is named, and the index is refreshed once first.
reset
lists_stale
set_installed bind9 bind9-utils unbound
[ "$(step plan)" = "$(printf '%s\n' 'would: install chrony' 'changes: 1')" ] || fail "plan with one missing did not list chrony"
[ "$(apt_calls)" -eq 0 ] || fail "plan with one missing ran apt-get"
[ "$(step apply)" = "$(printf '%s\n' 'done: install chrony' 'changes: 1')" ] || fail "apply with one missing did not print one done line"
[ "$(update_calls)" -eq 1 ] && [ "$(apt_calls)" -eq 2 ] || fail "apply with one missing did not run apt-get update once and install once"
grep -Fxq 'apt-get install -y chrony DEBIAN_FRONTEND=noninteractive' "$T/calls" || fail "apply with one missing installed the wrong packages"

# (5) None missing: changes: 0 and no apt-get, in plan or apply, whatever the age of the index.
reset
lists_stale
set_installed bind9 bind9-utils unbound chrony
[ "$(step plan)" = "changes: 0" ] || fail "plan with none missing did not end changes: 0"
[ "$(step apply)" = "changes: 0" ] || fail "apply with none missing did not end changes: 0"
[ "$(apt_calls)" -eq 0 ] || fail "none missing ran apt-get"

# (6) systemd-resolved is never touched: no systemctl call in any case above.
! grep -Eq '^systemctl' "$T/calls" || fail "10-packages ran systemctl"

# (7) An apt-get failure after the refresh stops the step before any done line.
reset
lists_stale
set_installed
touch "$T/apt_fail"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed when apt-get failed"; fi
! grep -q '^done:' "$T/out" || fail "apply printed done after apt-get failed"

# (8) A failed index refresh is one error line and exit 1: no install runs and nothing is counted.
reset
lists_stale
set_installed
touch "$T/update_fail"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed when apt-get update failed"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "failed update did not print exactly one error line"
! grep -q '^changes:' "$T/out" || fail "failed update printed a changes line"
! grep -q '^apt-get install' "$T/calls" || fail "install ran after the update failed"

# (9) Index fresh (written in the last 24 hours): no refresh up front. The install is tried first, gets a 404, and the step refreshes once and retries once.
reset
lists_fresh
set_installed
[ "$(step apply)" = "$(printf '%s\n' 'done: install bind9' 'done: install bind9-utils' 'done: install unbound' 'done: install chrony' 'changes: 4')" ] \
  || fail "fresh index: apply with all missing did not print four done lines and changes: 4"
[ "$(update_calls)" -eq 1 ] && [ "$(apt_calls)" -eq 3 ] || fail "fresh index: expected install, update, install"
[ "$(grep -m1 '^apt-get ' "$T/calls")" = 'apt-get install -y bind9 bind9-utils unbound chrony DEBIAN_FRONTEND=noninteractive' ] \
  || fail "fresh index: the first install was not tried before any update"

# (10) Index fresh, install fails with a non-404 error: no update at all, one install, exit 1, no done line.
reset
lists_fresh
set_installed
touch "$T/updated" "$T/apt_fail"
if step apply > "$T/out" 2> "$T/err"; then fail "fresh index: apply passed when install failed without a 404"; fi
[ "$(update_calls)" -eq 0 ] && [ "$(apt_calls)" -eq 1 ] || fail "fresh index: a non-404 failure ran apt-get update or retried"
! grep -q '^done:' "$T/out" || fail "fresh index: apply printed done after install failed"
grep -q 'error: apt-get install failed' "$T/err" || fail "fresh index: no install error line"

# (11) Index fresh, 404 then the retry also fails: exactly one update and one retry, then exit 1.
reset
lists_fresh
set_installed
touch "$T/apt_fail"
if step apply > "$T/out" 2> "$T/err"; then fail "retry after a 404 passed when the retry failed"; fi
[ "$(update_calls)" -eq 1 ] && [ "$(apt_calls)" -eq 3 ] || fail "retry after a 404 did not stop after one update and one retry"
! grep -q '^done:' "$T/out" || fail "retry after a 404 printed done after the retry failed"

# (12) Index fresh and packages present: nothing runs, in plan or apply.
reset
lists_fresh
set_installed bind9 bind9-utils unbound chrony
[ "$(step apply)" = "changes: 0" ] || fail "fresh index, none missing: apply did not end changes: 0"
[ "$(apt_calls)" -eq 0 ] || fail "fresh index, none missing: ran apt-get"

# (13) Index stale, so the step refreshes first; the install still gets a 404. No second update: one update, one install, exit 1, one error line.
reset
lists_stale
set_installed
touch "$T/install_404"
if step apply > "$T/out" 2> "$T/err"; then fail "stale index: apply passed when install gave 404 after the refresh"; fi
[ "$(update_calls)" -eq 1 ] && [ "$(apt_calls)" -eq 2 ] || fail "stale index: a 404 after the refresh ran a second update or a retry"
! grep -q '^done:' "$T/out" || fail "stale index: apply printed done after the install failed"
grep -q 'error: apt-get install failed' "$T/err" || fail "stale index: no install error line"

echo "ok: core-packages.test"
