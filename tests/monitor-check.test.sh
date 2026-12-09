#!/usr/bin/env bash
# MON-FR-07 (ST319): the monitor's check step with each part broken in turn, in a temp root with stub systemctl and ss.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
M="$ROOT/stacks/monitor"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: paths point into the temp folder and PATH finds the stubs first.
export MON_ROOT="$T/opt" MON_CONFIG_DIR="$T/config" STK_UNIT_DIR="$T/units" STUB_DIR="$T" PATH="$T/bin:$PATH" MON_SUDO=
mkdir -p "$MON_ROOT/v5.38.0" "$T/bin" "$STK_UNIT_DIR"
# The backup service file is in place for the good root (50-backup checks it, ST586).
printf '[Unit]\n' > "$STK_UNIT_DIR/monitor-backup.service"
printf '#!/bin/sh\n' > "$MON_ROOT/v5.38.0/gatus" && chmod +x "$MON_ROOT/v5.38.0/gatus"
ln -s "$MON_ROOT/v5.38.0" "$MON_ROOT/current"
# 30-config's chown to monitor needs root; a stub stands in here, since MON_SUDO is empty.
printf '#!/bin/sh\nexit 0\n' > "$T/bin/chown" && chmod +x "$T/bin/chown"
# 30-config restarts gatus after a changed config.yaml; a stub keeps that off the real systemd.
printf '#!/bin/sh\nexit 0\n' > "$T/bin/systemctl" && chmod +x "$T/bin/systemctl"
bash "$M/install.d/30-config" apply > /dev/null

# The stubs fail only for the part a case breaks: a marker file in STUB_DIR says what to break.
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  is-enabled)
    if [ "$3" = monitor-backup.timer ]; then [ ! -f "$STUB_DIR/backup-timer-off" ]; else [ ! -f "$STUB_DIR/not-enabled" ]; fi ;;
  is-active) [ ! -f "$STUB_DIR/inactive" ] ;;
  restart) ;;
  *) echo "stub: unexpected systemctl $*" >&2; exit 1 ;;
esac
STUB
cat > "$T/bin/ss" <<'STUB'
#!/usr/bin/env bash
echo "State  Recv-Q Send-Q Local Address:Port Peer Address:Port"
echo "LISTEN 0      4096   127.0.0.1:22        0.0.0.0:*"
if [ ! -f "$STUB_DIR/no-listener" ]; then echo "LISTEN 0      4096   0.0.0.0:8080        0.0.0.0:*"; fi
STUB
chmod +x "$T/bin/systemctl" "$T/bin/ss"

# expect_ok: the check prints exactly ok and exits 0.
expect_ok() {
  local out rc=0
  out="$(bash "$M/check" 2>&1)" || rc=$?
  [ "$rc" -eq 0 ] || fail "$1: check exited $rc: $out"
  [ "$out" = "ok" ] || fail "$1: check did not print ok: $out"
}
# expect_bad LABEL NAMED: the check exits 1 and prints a line naming NAMED with a "not ok:" prefix.
expect_bad() {
  local out rc=0
  out="$(bash "$M/check" 2>&1)" || rc=$?
  [ "$rc" -eq 1 ] || fail "$1: check exited $rc, not 1: $out"
  grep -Fq "not ok: $2" <<< "$out" || fail "$1: no 'not ok: $2' line: $out"
  ! grep -Fxq ok <<< "$out" || fail "$1: check printed ok with a fault"
}

# (1) The good root passes.
expect_ok "good root"

# (2) Each part broken in turn names that part and is undone by putting it back.
rm "$MON_ROOT/current"
expect_bad "link removed" "binary:"
ln -s "$MON_ROOT/v5.38.0" "$MON_ROOT/current"
expect_ok "link restored"

touch "$T/inactive"
expect_bad "unit inactive" "unit: gatus.service is not active"
rm "$T/inactive"

touch "$T/not-enabled"
expect_bad "unit not enabled" "unit: gatus.service is not enabled"
rm "$T/not-enabled"
expect_ok "unit restored"

touch "$T/backup-timer-off"
expect_bad "backup timer not enabled" "unit: monitor-backup.timer is not enabled"
rm "$T/backup-timer-off"
expect_ok "backup timer restored"

rm "$STK_UNIT_DIR/monitor-backup.service"
expect_bad "backup service missing" "unit: $STK_UNIT_DIR/monitor-backup.service is missing"
printf '[Unit]\n' > "$STK_UNIT_DIR/monitor-backup.service"
expect_ok "backup service restored"

echo "# changed" >> "$MON_CONFIG_DIR/config.yaml"
expect_bad "config changed" "config: config.yaml"
bash "$M/install.d/30-config" apply > /dev/null
expect_ok "config restored"

sed -i '/storage:/d' "$MON_CONFIG_DIR/storage.yaml"
expect_bad "storage line missing" "config: storage.yaml"
bash "$M/install.d/30-config" apply > /dev/null
expect_ok "storage restored"

touch "$T/no-listener"
expect_bad "no listener" "listen: nothing listens on TCP 8080"
rm "$T/no-listener"
expect_ok "listener restored"

echo "ok: monitor-check.test"
