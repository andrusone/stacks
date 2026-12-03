#!/usr/bin/env bash
# PLEX-FR-02 (ST405): the plex stack's install step 10-plex, with a temp root, a temp env file, a local .deb and stubs for curl, dpkg-query, apt-get, systemctl and sudo.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/plex/install.d/10-plex"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
has() { grep -Fxq -- "$2" "$1" || fail "$1 lacks line: $2"; }
PIN="1.43.5.11029-6bf8af3f0"
OTHER="1.43.4.10000-aaaaaaaa"

# Nothing here may touch the real system: paths are under the temp root, the env file is the temp one, and every tool is a stub that logs its calls.
export PLEX_ROOT="$T/root" PLEX_ENV="$T/plex.env" PLEX_SUDO="" STUB_CALLS="$T/calls" STUB_STATE="$T/state"
export STUB_DEB="$T/good.deb" STUB_INSTALL_AS="$PIN"
export PATH="$T/bin:$PATH"
mkdir -p "$T/bin"
printf 'a plex package for the test\n' > "$STUB_DEB"
GOOD_SHA="$(sha256sum "$STUB_DEB" | cut -d' ' -f1)"
conf="$PLEX_ROOT/etc/systemd/system/plexmediaserver.service.d/stack.conf"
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

reset() {
  rm -rf "$STUB_STATE" "$PLEX_ROOT" "$PLEX_ENV"
  mkdir -p "$STUB_STATE" "$PLEX_ROOT"
  : > "$STUB_CALLS"
}
changed_system() { grep -Eq '^(apt-get|curl|systemctl (enable|start|daemon-reload))' "$STUB_CALLS"; }

# (1) A wrong checksum is refused with one line and exit 1: nothing is downloaded into the system, installed or written.
reset
unset PLEX_DEB_SHA256
if bash "$STEP" apply > /dev/null 2> "$T/err"; then fail "accepted a wrong checksum"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a wrong checksum did not give one line"
! grep -q '^apt-get' "$STUB_CALLS" || fail "a wrong checksum ran apt-get"
[ ! -e "$conf" ] || fail "a wrong checksum wrote the drop-in"
export PLEX_DEB_SHA256="$GOOD_SHA"

# (2) plan changes nothing and counts three changes on a fresh root.
reset
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 3" ] || fail "plan did not end changes: 3"
[ ! -e "$conf" ] || fail "plan wrote the drop-in"
! changed_system || fail "plan changed the system"

# (3) apply with the right checksum installs the pin, writes the drop-in, reloads, enables and starts.
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 3" ] || fail "apply did not end changes: 3"
grep -q '^apt-get install -y /.*plexmediaserver\.deb$' "$STUB_CALLS" || fail "apt-get did not install the downloaded file"
[ "$(cat "$STUB_STATE/version")" = "$PIN" ] || fail "the pin is not installed"
has "$conf" '[Service]'
has "$conf" 'Environment="PLEX_MEDIA_SERVER_APPLICATION_SUPPORT_DIR=/svr/plex/data"'
[ "$(wc -l < "$conf")" -eq 2 ] || fail "stack.conf does not hold exactly two lines"
has "$STUB_CALLS" 'systemctl daemon-reload'
has "$STUB_CALLS" 'systemctl enable plexmediaserver'
has "$STUB_CALLS" 'systemctl start plexmediaserver'

# (4) A rerun finds the pin, the drop-in and the service in place: changes 0, and no install, write or systemctl change.
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "rerun did not end changes: 0"
! changed_system || fail "a rerun changed the system"

# (5) Another version installed counts as one change (the install); the drop-in and service are already right.
printf '%s' "$OTHER" > "$STUB_STATE/version"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 1" ] || fail "another version did not end changes: 1"
[ "$(cat "$STUB_STATE/version")" = "$PIN" ] || fail "another version was not replaced by the pin"

# (6) The checksum and URL come from PLEX_ENV when the environment does not set them: quotes, spaces and a CR are stripped.
reset
unset PLEX_DEB_SHA256
printf 'PLEX_DEB_SHA256="%s" \r\n' "$GOOD_SHA" > "$PLEX_ENV"
bash "$STEP" apply > /dev/null || fail "PLEX_ENV checksum with quotes and CR was not read"
grep -q '^apt-get install' "$STUB_CALLS" || fail "PLEX_ENV checksum did not reach apt-get"
export PLEX_DEB_SHA256="$GOOD_SHA"

# (7) PLEX_SUDO with several words runs each root command through them; an empty value runs none.
reset
PLEX_SUDO="$T/bin/sudo -n" bash "$STEP" apply > /dev/null || fail "apply with a multi-word PLEX_SUDO failed"
grep -q '^sudo -n apt-get install -y ' "$STUB_CALLS" || fail "apt-get did not run through PLEX_SUDO"
has "$STUB_CALLS" 'sudo -n systemctl daemon-reload'

# (8) An unknown argument is refused.
if bash "$STEP" bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi

echo "ok: plex-plex.test"
