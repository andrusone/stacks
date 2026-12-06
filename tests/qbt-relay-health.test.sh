#!/usr/bin/env bash
# QBT-FR-17 (ST419): the qbt stack's install step 50-relay-health with a temp root, a logging sudo wrapper and a stub systemctl.
# The installed script then runs against the repo's mullvad and curl stubs (qbt/test/stub), with its relay list and lock in the temp folder.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/qbt/install.d/50-relay-health"
DEPLOYED="$ROOT/stacks/qbt/ops/mullvad-health.sh"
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
      "enable mullvad-health.timer") touch "$STUB_DIR/enabled" ;;
      "start mullvad-health.timer") touch "$STUB_DIR/active" ;;
    esac ;;
esac
STUB
chmod +x "$T/bin"/*
export STUB_DIR="$T" QBT_ROOT="$T/root" QBT_SUDO="$T/bin/rootcmd -n"
BIN="$T/root/usr/local/sbin/mullvad-health"
LIST="$T/root/svr/qbt/config/relays.list"
SVC="$T/root/etc/systemd/system/mullvad-health.service"
TMR="$T/root/etc/systemd/system/mullvad-health.timer"

step() { PATH="$T/bin:$PATH" bash "$STEP" "$@"; }
# reset: a clean host: nothing installed, timer not enabled or running.
reset() { rm -rf "$T/root" "$T/enabled" "$T/active" "$T/fail_"*; : > "$T/calls"; }
# deployed_relays: the RELAYS the deployed script names, one a line.
deployed_relays() { sed -n '/^RELAYS=(/,/^)/p' "$DEPLOYED" | sed -n 's/^[[:space:]]*"\([^"]*\)".*/\1/p'; }

# (1) Executable, small, shellcheck-clean, and rejects a bad or missing argument.
if ! { [ -x "$STEP" ] && [ "$(wc -l < "$STEP")" -le 120 ] && shellcheck "$STEP"; }; then fail "50-relay-health: not executable, over 120 lines, or not shellcheck-clean"; fi
if step bogus > /dev/null 2>&1 || step > /dev/null 2>&1; then fail "accepted a bad or missing argument"; fi

# (2) From a clean host, plan lists five changes and changes nothing.
reset
[ "$(step plan)" = "$(printf '%s\n' "would: write $BIN" "would: write $LIST from the deployed RELAYS" \
  "would: write $SVC and $TMR, daemon-reload" 'would: enable mullvad-health.timer' 'would: start mullvad-health.timer' \
  'changes: 5')" ] || fail "plan from clean is wrong: $(step plan)"
[ ! -e "$BIN" ] && [ ! -e "$LIST" ] && [ ! -s "$T/calls" ] || fail "plan changed something"

# (3) Apply from clean writes the script, the list, the units, reloads, enables and starts the timer.
[ "$(step apply | tail -n 1)" = "changes: 5" ] || fail "apply from clean did not end changes: 5"
[ -x "$BIN" ] && [ "$(stat -c %a "$BIN")" = 755 ] || fail "the script is not 0755"
[ "$(cat "$LIST")" = "$(deployed_relays)" ] || fail "the list is not the deployed RELAYS"
for line in 'OnBootSec=10s' 'OnUnitActiveSec=5min' 'Persistent=true'; do grep -qx "$line" "$TMR" || fail "the timer lacks $line"; done
for line in 'Requires=mullvad-daemon.service' 'Type=oneshot'; do grep -qx "$line" "$SVC" || fail "the service lacks $line"; done
grep -q 'MULLVAD_HEALTH_RELAYS:-/svr/qbt/config/relays.list' "$BIN" || fail "the script does not read the list"
! grep -q '"us-chi-wg-201"' "$BIN" || fail "the script still carries the deployed RELAYS"
# shellcheck disable=SC2016
grep -q 'FAILOVER: moved from ${CURRENT_RELAY:-none} to ${ACTUAL_RELAY}.' "$BIN" || fail "the script lacks the moved-from journal line"
[ "$(grep '^systemctl' "$T/calls")" = "$(printf '%s\n' 'systemctl daemon-reload' 'systemctl enable mullvad-health.timer' \
  'systemctl start mullvad-health.timer')" ] || fail "systemctl order is wrong: $(cat "$T/calls")"

# (4) A rerun, and a plan after it, change nothing.
: > "$T/calls"
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ ! -s "$T/calls" ] || fail "rerun ran a change: $(cat "$T/calls")"

# (5) An existing list is never overwritten.
printf '%s\n' custom-one.example custom-two.example > "$LIST"
step apply > /dev/null
[ "$(cat "$LIST")" = "$(printf '%s\n' custom-one.example custom-two.example)" ] || fail "an existing list was overwritten"

# (6) The installed script runs against the stubs. Healthy: nothing moves. Failing first relay: it moves to the next, and says so.
export STUB_STATE="$T/state" MULLVAD_HEALTH_LOCK_FILE="$T/lock" MULLVAD_HEALTH_RELAYS="$LIST" INVOCATION_ID=test
export PATH="$ROOT/qbt/test/stub:$PATH"
mkdir -p "$STUB_STATE"
printf '%s\n' alpha-1.example beta-2.example gamma-3.example > "$LIST"
mullvad relay set location alpha-1.example > /dev/null
mullvad connect > /dev/null
: > "$STUB_STATE/bad-relays"
OUT="$(bash "$BIN")" || fail "the healthy run failed: $OUT"
[ "$(cat "$STUB_STATE/relay")" = alpha-1.example ] || fail "a healthy tunnel moved"
grep -q 'HEALTH: connection healthy via alpha-1.example' <<< "$OUT" || fail "a healthy run did not say so: $OUT"

printf '%s\n' alpha-1.example > "$STUB_STATE/bad-relays"
OUT="$(bash "$BIN")" || fail "the failover run failed: $OUT"
[ "$(cat "$STUB_STATE/relay")" = beta-2.example ] || fail "the failing relay did not move to the next: $OUT"
# shellcheck disable=SC2016
grep -q 'FAILOVER: moved from alpha-1.example to beta-2.example' <<< "$OUT" || fail "the journal line does not name both relays: $OUT"

# (7) A failing systemctl prints one line and exits 1.
unset STUB_STATE MULLVAD_HEALTH_LOCK_FILE MULLVAD_HEALTH_RELAYS INVOCATION_ID
reset; touch "$T/fail_enable"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed when enable failed"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a failed enable did not print one line"

# (8) An empty QBT_SUDO means no wrapper: plan still runs.
reset
[ "$(QBT_SUDO='' step plan | tail -n 1)" = "changes: 5" ] || fail "empty QBT_SUDO did not run directly"

echo "ok: qbt-relay-health.test"
