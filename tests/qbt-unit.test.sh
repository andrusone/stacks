#!/usr/bin/env bash
# QBT-FR-14 (ST416): the qbt stack's install step 30-unit with a temp root, a logging sudo wrapper and a stub systemctl.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/qbt/install.d/30-unit"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here touches the real system: root commands go through a logging wrapper, and systemctl is a stub whose state is flag files.
mkdir -p "$T/bin"
cat > "$T/bin/rootcmd" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = -n ] && shift
echo "$*" >> "$STUB_DIR/calls"
exec "$@"
STUB
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  is-enabled) [ -f "$STUB_DIR/enabled" ] ;;
  is-active) [ -f "$STUB_DIR/active" ] ;;
  *)
    [ ! -f "$STUB_DIR/fail_$1" ] || { echo "stub: $*: failed" >&2; exit 1; }
    case "$*" in
      "enable qbittorrent-nox") touch "$STUB_DIR/enabled" ;;
      "start qbittorrent-nox") touch "$STUB_DIR/active" ;;
    esac ;;
esac
STUB
chmod +x "$T/bin"/*
export STUB_DIR="$T" QBT_ROOT="$T/root" QBT_SUDO="$T/bin/rootcmd -n" PATH="$T/bin:$PATH"
UNIT="$T/root/etc/systemd/system/qbittorrent-nox.service"

step() { bash "$STEP" "$@"; }
# reset: a clean host: no unit, not enabled, not running.
reset() { rm -rf "$T/root" "$T/enabled" "$T/active" "$T/fail_"* ; : > "$T/calls"; }
# has_all: every decided line of the unit is present as a whole line.
has_all() {
  local line
  for line in '[Unit]' 'Description=qBittorrent, behind the Mullvad tunnel' 'Requires=mullvad-daemon.service' \
    'After=network-online.target mullvad-daemon.service' 'Wants=network-online.target' 'RequiresMountsFor=/nas/plex/qbt' \
    '[Service]' 'User=qbt' 'Group=qbt' 'AmbientCapabilities=CAP_NET_RAW' 'CapabilityBoundingSet=CAP_NET_RAW' \
    'ExecStart=/usr/bin/qbittorrent-nox --profile=/svr/qbt --webui-port=8080 --confirm-legal-notice' 'Restart=on-failure' 'RestartSec=5' \
    "ExecStartPre=/usr/bin/timeout 120 /bin/sh -c 'until ip link show wg0-mullvad > /dev/null 2>&1; do sleep 1; done'" \
    '[Install]' 'WantedBy=multi-user.target'; do
    grep -Fxq -- "$line" "$UNIT" || fail "the unit lacks: $line"
  done
  ! grep -q -e '^Wants=mullvad' -e '^Restart=always' "$UNIT" || fail "the unit has Wants on the daemon or Restart=always"
}

# (1) Executable, small, shellcheck-clean, and rejects a bad or missing argument.
if ! { [ -x "$STEP" ] && [ "$(wc -l < "$STEP")" -le 120 ] && shellcheck "$STEP"; }; then fail "30-unit: not executable, over 120 lines, or not shellcheck-clean"; fi
if step bogus > /dev/null 2>&1 || step > /dev/null 2>&1; then fail "accepted a bad or missing argument"; fi

# (2) From a clean host, plan lists three changes and changes nothing.
reset
[ "$(step plan)" = "$(printf '%s\n' "would: write $UNIT, daemon-reload" 'would: enable qbittorrent-nox' \
  'would: start qbittorrent-nox' 'changes: 3')" ] || fail "plan from clean is wrong"
[ ! -e "$UNIT" ] && [ ! -s "$T/calls" ] || fail "plan changed something"

# (3) Apply from clean writes the unit, reloads, enables, starts; the unit has every decided line.
reset
[ "$(step apply)" = "$(printf '%s\n' "done: write $UNIT, daemon-reload" 'done: enable qbittorrent-nox' \
  'done: start qbittorrent-nox' 'changes: 3')" ] || fail "apply from clean is wrong"
has_all
[ "$(grep '^systemctl' "$T/calls")" = "$(printf '%s\n' 'systemctl daemon-reload' 'systemctl enable qbittorrent-nox' \
  'systemctl start qbittorrent-nox')" ] || fail "systemctl order is wrong: $(cat "$T/calls")"

# (4) A rerun, and a plan after it, change nothing.
: > "$T/calls"
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ ! -s "$T/calls" ] || fail "rerun ran a change: $(cat "$T/calls")"

# (5) A unit that differs is written again, with one daemon-reload; an enabled, running unit is left alone.
sed -i 's/^Restart=on-failure$/Restart=always/' "$UNIT"
[ "$(step plan)" = "$(printf '%s\n' "would: write $UNIT, daemon-reload" 'changes: 1')" ] || fail "a differing unit was not counted"
: > "$T/calls"; step apply > /dev/null
has_all
[ "$(grep '^systemctl' "$T/calls")" = 'systemctl daemon-reload' ] || fail "a rewritten unit did not reload once: $(cat "$T/calls")"

# (6) Enabled but not running: only the start is a change.
reset; step apply > /dev/null; rm -f "$T/active"
[ "$(step apply)" = "$(printf '%s\n' 'done: start qbittorrent-nox' 'changes: 1')" ] || fail "a stopped unit was not started alone"

# (7) A failing systemctl prints one line and exits 1.
reset; touch "$T/fail_enable"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed when enable failed"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a failed enable did not print one line"

# (8) An empty QBT_SUDO means no wrapper: plan still runs.
reset
[ "$(QBT_SUDO='' step plan | tail -n 1)" = "changes: 3" ] || fail "empty QBT_SUDO did not run directly"

# (9) ST525: the unit passes --confirm-legal-notice on ExecStart, so qBittorrent does not stop at its legal notice under systemd.
reset; step apply > /dev/null
grep -Fxq 'ExecStart=/usr/bin/qbittorrent-nox --profile=/svr/qbt --webui-port=8080 --confirm-legal-notice' "$UNIT" || fail "the unit lacks --confirm-legal-notice on ExecStart"

echo "ok: qbt-unit.test"
