#!/usr/bin/env bash
# PLEX-FR-07 (ST410): the plex stack's check.d steps, each run healthy and then with each part broken in turn, with stubs for dpkg-query, systemctl, curl, ufw and findmnt under a temp PLEX_ROOT.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
CHECK="$ROOT/stacks/plex/check.d"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: PLEX_ROOT is a temp folder, PLEX_SUDO is empty, and every tool is a stub that logs its calls.
export STUB_DIR="$T" PLEX_ROOT="$T/root" PLEX_SUDO=""
export PATH="$T/bin:$PATH"
mkdir -p "$T/bin"
cat > "$T/bin/dpkg-query" <<'STUB'
#!/usr/bin/env bash
echo "dpkg-query $*" >> "$STUB_DIR/calls"
if [ -f "$STUB_DIR/dpkg" ]; then cat "$STUB_DIR/dpkg"; fi
STUB
# systemctl: is-enabled and is-active read $STUB_DIR/enabled and $STUB_DIR/active, one unit per line.
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_DIR/calls"
case "$1" in
  is-enabled) grep -Fxq "$3" "$STUB_DIR/enabled" 2> /dev/null ;;
  is-active) grep -Fxq "$3" "$STUB_DIR/active" 2> /dev/null ;;
  *) echo "stub: unexpected systemctl $*" >&2; exit 1 ;;
esac
STUB
# curl: answers when $STUB_DIR/identity exists. /:/prefs (ST598) prints $STUB_DIR/prefs as id=value Setting elements, or fails when it is absent.
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_DIR/calls"
case "$*" in
  *"/:/prefs"*)
    [ -f "$STUB_DIR/prefs" ] || exit 7
    echo '<MediaContainer size="0">'
    while IFS='=' read -r id val; do printf '<Setting id="%s" value="%s" />\n' "$id" "$val"; done < "$STUB_DIR/prefs"
    echo '</MediaContainer>'
    ;;
  *) [ -f "$STUB_DIR/identity" ] ;;
esac
STUB
# ufw: prints $STUB_DIR/ufw, which is the status text.
cat > "$T/bin/ufw" <<'STUB'
#!/usr/bin/env bash
echo "ufw $*" >> "$STUB_DIR/calls"
if [ -f "$STUB_DIR/ufw" ]; then cat "$STUB_DIR/ufw"; fi
STUB
# findmnt: prints the target in $STUB_DIR/findmnt, nothing when that file is absent.
cat > "$T/bin/findmnt" <<'STUB'
#!/usr/bin/env bash
echo "findmnt $*" >> "$STUB_DIR/calls"
if [ -f "$STUB_DIR/findmnt" ]; then cat "$STUB_DIR/findmnt"; fi
STUB
# wrap: a PLEX_SUDO stand-in that drops -n and logs the command it runs.
cat > "$T/bin/wrap" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = -n ] && shift
echo "wrap $*" >> "$STUB_DIR/calls"
exec "$@"
STUB
chmod +x "$T"/bin/*

# healthy: every part is in place. Each case below breaks one part.
healthy() {
  rm -rf "$T/root" "$T/calls" "$T/dpkg" "$T/enabled" "$T/active" "$T/identity" "$T/ufw" "$T/findmnt" "$T/prefs"
  : > "$T/calls"
  echo 'install ok installed 1.43.5.11029-6bf8af3f0' > "$T/dpkg"
  printf '%s\n' plexmediaserver.service kometa.timer > "$T/enabled"
  printf '%s\n' plexmediaserver.service > "$T/active"
  : > "$T/identity"
  printf '%s\n' 'Status: active' '' 'To                         Action      From' \
    '32400/tcp                   ALLOW       10.10.0.0/16' > "$T/ufw"
  echo / > "$T/findmnt"
  mkdir -p "$T/root/opt/plex/kometa/current/venv/bin" "$T/root/svr/plex/config" "$T/root/svr/plex/data"
  printf '#!/bin/sh\n' > "$T/root/opt/plex/kometa/current/venv/bin/python"
  chmod +x "$T/root/opt/plex/kometa/current/venv/bin/python"
  : > "$T/root/svr/plex/config/kometa.yml"
  mkdir -p "$T/root/svr/plex/data/Plex Media Server"
  printf '<Preferences PlexOnlineToken="token-for-test-only" />\n' > "$T/root/svr/plex/data/Plex Media Server/Preferences.xml"
  printf '%s\n' 'autoEmptyTrash=0' 'PublishServerOnPlexOnlineKey=0' 'LanNetworksBandwidth=10.10.0.0/16' 'FriendlyName=Andrus Plex' > "$T/prefs"
}
# run <check file>: sets rc to the exit status and out to everything it printed.
run() { rc=0; out="$(bash "$CHECK/$1" 2>&1)" || rc=$?; }
# expect_fail <label> [text]: the last run exited 1 with exactly one line, and that line contains text when given.
expect_fail() {
  [ "$rc" -eq 1 ] || fail "$1: exit $rc, expected 1"
  [ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ] || fail "$1: did not print exactly one line"
  if [ -n "${2:-}" ]; then printf '%s\n' "$out" | grep -Fq -- "$2" || fail "$1: the line does not say '$2'"; fi
}

PARTS="10-package 20-units 30-identity 40-kometa 50-firewall 60-folders 70-settings"

# (1) Each file is small, executable and shellcheck-clean.
for f in $PARTS; do
  p="$CHECK/$f"
  [ -x "$p" ] || fail "$f is not executable"
  [ "$(wc -l < "$p")" -le 60 ] || fail "$f is over 60 lines"
  shellcheck "$p" || fail "shellcheck on $f"
done

# (2) Healthy: each file prints nothing and exits 0.
for f in $PARTS; do
  healthy
  run "$f"
  [ "$rc" -eq 0 ] && [ -z "$out" ] || fail "$f on a healthy machine: rc $rc, output '$out'"
done

# (3) Each part broken in turn: one line and exit 1.
break_part() {
  case "$1" in
    10-package) echo 'install ok installed 1.43.4.0-1' > "$T/dpkg" ;;
    20-units) printf '%s\n' kometa.timer > "$T/enabled" ;;
    30-identity) rm -f "$T/identity" ;;
    40-kometa) rm -f "$T/root/svr/plex/config/kometa.yml" ;;
    50-firewall) echo 'Status: inactive' > "$T/ufw" ;;
    60-folders) echo /nas/plex > "$T/findmnt" ;;
    70-settings) sed -i 's/^autoEmptyTrash=0$/autoEmptyTrash=1/' "$T/prefs" ;;
  esac
}
for f in $PARTS; do
  healthy
  break_part "$f"
  run "$f"
  expect_fail "$f broken" "not ok:"
done

# (4) Specific cases: each names its part.
healthy; echo 'install ok installed 1.43.4.0-1' > "$T/dpkg"; run 10-package
expect_fail "wrong version" "not installed at 1.43.5.11029-6bf8af3f0"
healthy; printf '%s\n' kometa.timer > "$T/enabled"; run 20-units
expect_fail "plexmediaserver not enabled" "plexmediaserver.service is not enabled"
healthy; : > "$T/active"; run 20-units
expect_fail "plexmediaserver not active" "plexmediaserver.service is not active"
healthy; printf '%s\n' plexmediaserver.service > "$T/enabled"; run 20-units
expect_fail "kometa.timer not enabled" "kometa.timer is not enabled"
healthy; rm -f "$T/identity"; run 30-identity
expect_fail "identity does not answer" "identity does not answer"
healthy; run 30-identity
grep -Fxq 'curl -fsS http://127.0.0.1:32400/identity' "$T/calls" || fail "30-identity did not ask 127.0.0.1:32400/identity"
healthy; chmod -x "$T/root/opt/plex/kometa/current/venv/bin/python"; run 40-kometa
expect_fail "kometa python not executable" "not executable"
healthy; rm -f "$T/root/svr/plex/config/kometa.yml" "$T/root/opt/plex/kometa/current/venv/bin/python"; run 40-kometa
[ "$rc" -eq 1 ] && [ "$(printf '%s\n' "$out" | grep -c .)" -eq 2 ] || fail "python and config both missing: want two lines and exit 1"
healthy; printf '%s\n' 'Status: active' '32400/tcp ALLOW 192.168.1.0/24' > "$T/ufw"; run 50-firewall
expect_fail "rule from the wrong network" "does not allow 32400/tcp from 10.10.0.0/16"
healthy; rm -f "$T/ufw"; run 50-firewall
expect_fail "ufw gives no status" "ufw is not active"
healthy; rm -f "$T/findmnt"; run 60-folders
expect_fail "no mount found" "cannot find"
healthy; echo /nasty > "$T/findmnt"; run 60-folders
[ "$rc" -eq 0 ] && [ -z "$out" ] || fail "a mount named /nasty counted as under /nas"
healthy; sed -i 's/^autoEmptyTrash=0$/autoEmptyTrash=1/' "$T/prefs"; run 70-settings
expect_fail "EmptyTrash on" "not ok: autoEmptyTrash is 1, want 0"
healthy; rm -f "$T/prefs"; run 70-settings
expect_fail "Plex does not answer" "does not answer with its token"
healthy; rm -f "$T/root/svr/plex/data/Plex Media Server/Preferences.xml"; run 70-settings
expect_fail "no token" "no Plex token"
healthy; PLEX_SUDO="wrap -n" bash "$CHECK/50-firewall" > /dev/null 2>&1
grep -Fxq 'wrap ufw status' "$T/calls" || fail "PLEX_SUDO='wrap -n' did not run ufw through the wrapper"
healthy; run 50-firewall
grep -Fxq 'ufw status' "$T/calls" || fail "empty PLEX_SUDO did not run ufw directly"

# (5) ST430: /svr/plex is mode 750 owned by plex, so the caller cannot read into config. rootrun stands in for sudo: it opens config for the command it runs and closes it again.
cat > "$T/bin/rootrun" <<'STUB'
#!/usr/bin/env bash
echo "rootrun $*" >> "$STUB_DIR/calls"
chmod 700 "$LOCKED_DIR"
"$@"; rc=$?
chmod 000 "$LOCKED_DIR"
exit "$rc"
STUB
chmod +x "$T/bin/rootrun"
export LOCKED_DIR="$T/root/svr/plex/config"
healthy; chmod 000 "$LOCKED_DIR"
PLEX_SUDO=rootrun; run 40-kometa; PLEX_SUDO=""
[ "$rc" -eq 0 ] && [ -z "$out" ] || fail "kometa.yml in an unreadable folder, read as root: rc $rc, output '$out'"
grep -Fxq "rootrun test -f $LOCKED_DIR/kometa.yml" "$T/calls" || fail "40-kometa did not test kometa.yml through PLEX_SUDO"
chmod 755 "$LOCKED_DIR"
healthy; rm -f "$LOCKED_DIR/kometa.yml"; PLEX_SUDO=rootrun; run 40-kometa; PLEX_SUDO=""
expect_fail "absent, read as root" "/svr/plex/config/kometa.yml is missing"

echo "ok: plex-check.test"
