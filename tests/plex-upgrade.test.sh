#!/usr/bin/env bash
# PLEX-FR-11 (ST597): the plex stack's install step 10-plex plans and applies an upgrade as "update plex from vX to vY", not "install", and changes only the package.
# Temp root, temp env file, a stub dpkg-query that reports the installed version, and stubs for curl, apt-get, systemctl and sudo that log their calls.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/plex/install.d/10-plex"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
PIN="1.43.5.11029-6bf8af3f0"
OLD="1.43.4.10000-aaaaaaaa"

# (0) The step is at most 125 lines (ST597 lifts the 120-line cap for this step).
[ "$(wc -l < "$STEP")" -le 125 ] || fail "10-plex is over 125 lines"

# Nothing here may touch the real system: paths are under the temp root, the env file is the temp one, and every tool is a stub.
export PLEX_ROOT="$T/root" PLEX_ENV="$T/plex.env" PLEX_SUDO="" PLEX_APT_LISTS="$T/lists"
export STUB_CALLS="$T/calls" STUB_STATE="$T/state" STUB_DEB="$T/good.deb" STUB_INSTALL_AS="$PIN"
export PATH="$T/bin:$PATH"
mkdir -p "$T/bin" "$PLEX_APT_LISTS"
touch "$PLEX_APT_LISTS/fresh_Packages"
printf 'a plex package for the test\n' > "$STUB_DEB"
GOOD_SHA="$(sha256sum "$STUB_DEB" | cut -d" " -f1)"
export PLEX_DEB_SHA256="$GOOD_SHA"

cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_CALLS"
out=""
while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done
cp "$STUB_DEB" "$out"
STUB
cat > "$T/bin/dpkg-query" <<'STUB'
#!/usr/bin/env bash
[ -f "$STUB_STATE/version" ] || exit 1
cat "$STUB_STATE/version"
STUB
cat > "$T/bin/apt-get" <<'STUB'
#!/usr/bin/env bash
echo "apt-get $*" >> "$STUB_CALLS"
[ "$1" = install ] && printf '%s' "$STUB_INSTALL_AS" > "$STUB_STATE/version"
exit 0
STUB
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_CALLS"
case "$1" in
  is-enabled) [ -e "$STUB_STATE/enabled" ] ;;
  is-active) [ -e "$STUB_STATE/active" ] ;;
  enable) touch "$STUB_STATE/enabled" ;;
  start) touch "$STUB_STATE/active" ;;
esac
STUB
cat > "$T/bin/sudo" <<'STUB'
#!/usr/bin/env bash
echo "sudo $*" >> "$STUB_CALLS"
[ "$1" = -n ] && shift
exec "$@"
STUB
chmod +x "$T/bin/"*

# The data folder is never a step's business; it holds a file that must survive every run unchanged.
DATA="$PLEX_ROOT/svr/plex/data"
reset() {
  rm -rf "$STUB_STATE" "$PLEX_ROOT" "$PLEX_ENV"
  mkdir -p "$STUB_STATE" "$DATA"
  printf 'library\n' > "$DATA/keep.db"
  : > "$STUB_CALLS"
}
# installed_at_pin: a root where the pin, the drop-in and the service are all in place, so only the package can differ.
installed_at_pin() {
  reset
  bash "$STEP" apply > /dev/null
  : > "$STUB_CALLS"
}
changed_system() { grep -Eq '^(apt-get (install|update)|curl|systemctl (enable|start|daemon-reload))' "$STUB_CALLS"; }
data_intact() { [ "$(cat "$DATA/keep.db")" = library ] && [ "$(find "$DATA" -type f | wc -l)" -eq 1 ]; }

# (1) Installed older than the pin: plan prints the update line and no install line, and ends changes: 1.
installed_at_pin
printf '%s' "$OLD" > "$STUB_STATE/version"
out="$(bash "$STEP" plan)"
[ "$(printf '%s\n' "$out" | tail -n 1)" = "changes: 1" ] || fail "older plan did not end changes: 1"
printf '%s\n' "$out" | grep -Fxq "would: update plex from $OLD to $PIN" || fail "older plan lacks the update line"
! grep -q 'would: install' <<< "$out" || fail "older plan still says install"
[ "$(cat "$STUB_STATE/version")" = "$OLD" ] || fail "plan changed the installed package"
! changed_system || fail "plan changed the system"

# (2) apply of the same state: the done line says update, only the package changes, the data folder is untouched, and the pin is installed.
out="$(bash "$STEP" apply)"
[ "$(printf '%s\n' "$out" | tail -n 1)" = "changes: 1" ] || fail "older apply did not end changes: 1"
printf '%s\n' "$out" | grep -Fxq "done: update plex from $OLD to $PIN" || fail "older apply lacks the done update line"
[ "$(cat "$STUB_STATE/version")" = "$PIN" ] || fail "older apply did not install the pin"
grep -Eq "^apt-get install -y /.*plexmediaserver\.deb$" "$STUB_CALLS" || fail "older apply did not install the downloaded file"
! grep -Eq '^systemctl (enable|start|daemon-reload)' "$STUB_CALLS" || fail "older apply changed the service"
[ "$(grep -c '^apt-get' "$STUB_CALLS")" -eq 1 ] || fail "older apply ran apt-get more than once"
data_intact || fail "older apply touched the Plex data folder"

# (3) Nothing installed: plan and apply still say install, not update.
reset
out="$(bash "$STEP" plan)"
[ "$(printf '%s\n' "$out" | tail -n 1)" = "changes: 3" ] || fail "fresh plan did not end changes: 3"
printf '%s\n' "$out" | grep -Fxq "would: install plexmediaserver $PIN from its pinned .deb" || fail "fresh plan lacks the install line"
! grep -q 'update plex' <<< "$out" || fail "fresh plan says update"
out="$(bash "$STEP" apply)"
printf '%s\n' "$out" | grep -Fxq "done: install plexmediaserver $PIN from its pinned .deb" || fail "fresh apply lacks the done install line"

# (4) Installed at the pin: changes: 0 and no update line.
installed_at_pin
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 0" ] || fail "pin installed plan did not end changes: 0"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "pin installed apply did not end changes: 0"
! changed_system || fail "a pinned install changed the system"
data_intact || fail "a pinned rerun touched the Plex data folder"

echo "ok: plex-upgrade.test"
