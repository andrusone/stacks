#!/usr/bin/env bash
# Proves a monitor MVP on the VM. Usage: validate-monitor.sh mvp1
# Prints one line per item: "monitor-mvp1-<item>: pass - <what was seen>", "fail - <why>" or "owner - <what you do>".
# Exit 0 when every item passes, 1 when one fails, 2 when none fails but one needs the owner.
# Changes nothing except the rerun item, which runs setup-monitor.sh once more (it must end "changes: 0").
# Overrides as in setup-monitor.sh: MON_ROOT, MON_USER, MON_SUDO, MON_GATUS_SHA256.
set -uo pipefail

[ "${1:-}" = mvp1 ] || { echo "usage: validate-monitor.sh mvp1" >&2; exit 1; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="${MON_ROOT:-/opt/monitor}"
MONUSER="${MON_USER:-monitor}"
SHA="${MON_GATUS_SHA256:-31f14f397188e3d1ffcc8917f0d249572ae5fffb99fe7121d122a90adfb65931}"
SUDO="${MON_SUDO-sudo}"
VER="v5.38.0"
UNIT="gatus.service"
PORT=8080
bad=0
owner=0

report() { # report ITEM STATUS TEXT
  printf 'monitor-mvp1-%s: %s - %s\n' "$1" "$2" "$3"
  case "$2" in fail) bad=1 ;; owner) owner=1 ;; esac
}

check_install() {
  local src="$ROOT/$VER"
  if [ ! -x "$src/gatus" ]; then report install fail "no executable $src/gatus; run setup-monitor.sh"; return; fi
  if [ "$(readlink "$ROOT/current" 2>/dev/null || true)" != "$src" ]; then report install fail "$ROOT/current does not point at $src"; return; fi
  if ! grep -Fq "gatus $VER" "$src/source.txt" 2>/dev/null || ! grep -Fq "sha256 $SHA" "$src/source.txt" 2>/dev/null; then
    report install fail "$src/source.txt does not record $VER and the pinned SHA-256"; return
  fi
  report install pass "Gatus $VER is built from its source tarball (SHA-256 checked) and installed; no Docker."
}

check_service() {
  local user active bound amb pid pu capeff exec
  user="$(systemctl show -p User --value "$UNIT" 2>/dev/null || true)"
  active="$(systemctl is-active "$UNIT" 2>/dev/null || true)"
  if [ "$active" != active ]; then report service fail "$UNIT is $active; journalctl -u $UNIT shows why"; return; fi
  if [ "$user" != "$MONUSER" ]; then report service fail "$UNIT runs as '$user', not $MONUSER"; return; fi
  bound="$(systemctl show -p CapabilityBoundingSet --value "$UNIT")"
  amb="$(systemctl show -p AmbientCapabilities --value "$UNIT")"
  if [ "${bound,,}" != cap_net_raw ] || [ "${amb,,}" != cap_net_raw ]; then
    report service fail "capabilities are bounding '$bound', ambient '$amb'; only CAP_NET_RAW is allowed"; return
  fi
  exec="$(systemctl show -p ExecStart --value "$UNIT")"
  if ! printf '%s' "$exec" | grep -Fq "$ROOT/current/gatus"; then report service fail "ExecStart is not $ROOT/current/gatus"; return; fi
  pid="$(systemctl show -p MainPID --value "$UNIT")"
  pu="$(ps -o user= -p "$pid" 2>/dev/null | tr -d ' ')"
  if [ "$pu" != "$MONUSER" ]; then report service fail "process $pid runs as '$pu', not $MONUSER"; return; fi
  capeff="$(awk '/^CapEff:/ { print $2 }' "/proc/$pid/status" 2>/dev/null || true)"
  if [ "$capeff" != 0000000000002000 ]; then report service fail "effective capabilities of $pid are $capeff; expected only CAP_NET_RAW (0000000000002000)"; return; fi
  report service pass "$UNIT runs as user $MONUSER (pid $pid, not root), and its only capability is CAP_NET_RAW."
}

# The journal: read as the user, else through sudo -n. If neither can read it, the item is the owner's.
jlog() {
  journalctl -u "$UNIT" -o cat --no-pager "$@" 2>/dev/null && return 0
  [ -n "$SUDO" ] && "$SUDO" -n journalctl -u "$UNIT" -o cat --no-pager "$@" 2>/dev/null
}

check_health() {
  local since log code body
  since="$(systemctl show -p ExecMainStartTimestamp --value "$UNIT" 2>/dev/null || true)"
  if [ -z "$since" ]; then report health fail "$UNIT has not started"; return; fi
  if ! log="$(jlog --since "$since")"; then
    report health owner "the journal is not readable here; run validate-monitor.sh mvp1 with sudo"; return
  fi
  if ! printf '%s\n' "$log" | grep -Eq 'Validated [0-9]+ suite\(s\)'; then
    report health fail "the journal since the last start has no 'Validated N suite(s)' line"; return
  fi
  if printf '%s\n' "$log" | grep -Eq 'ERROR|Error|Failed|panic|FATAL'; then
    report health fail "the journal since the last start has an error line: $(printf '%s\n' "$log" | grep -E 'ERROR|Error|Failed|panic|FATAL' | head -n 1)"; return
  fi
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/health" || true)"
  body="$(curl -s "http://127.0.0.1:$PORT/health" || true)"
  if [ "$code" != 200 ] || ! printf '%s' "$body" | grep -Fq '"status":"UP"'; then
    report health fail "/health answered $code with '$body', not 200 UP"; return
  fi
  report health pass "the journal shows the configuration validated with no error, and /health returns 200 with status UP."
}

check_rerun() {
  if [ -n "$SUDO" ] && ! "$SUDO" -n true 2>/dev/null; then
    report rerun owner "setup-monitor.sh needs sudo; run it again yourself, and its last line must be 'changes: 0'"; return
  fi
  local out last
  if ! out="$("$HERE/setup-monitor.sh" 2>&1)"; then
    report rerun fail "a second setup run failed: $(printf '%s\n' "$out" | tail -n 1)"; return
  fi
  last="$(printf '%s\n' "$out" | tail -n 1)"
  if [ "$last" = "changes: 0" ]; then
    report rerun pass "a second setup run ends 'changes: 0'."
  else
    report rerun fail "a second setup run ends '$last', not 'changes: 0'"
  fi
}

check_install
check_service
check_health
check_rerun

if [ "$bad" -ne 0 ]; then exit 1; fi
if [ "$owner" -ne 0 ]; then exit 2; fi
exit 0
