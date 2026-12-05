#!/usr/bin/env bash
# CORE-FR-05 (ST400): the core stack's install step 40-chrony, with a temp root, a temp env file and a stub systemctl.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/40-chrony"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
has() { grep -Fxq -- "$2" "$1" || fail "$1 lacks line: $2"; }

# Nothing here may touch the real system: root commands run without sudo, the path is under the temp root, and systemctl is a stub that logs its calls.
# The stub keeps chrony's state in $STUB_STATE (an enabled and an active marker): enable and start set them, is-enabled and is-active read them.
# chronyc (ST459) prints $STUB_STATE/sources, which holds one selected source by default.
export CORE_SUDO="" CORE_ROOT="$T/root" CORE_ENV="$T/core.env" STUB_CALLS="$T/calls" STUB_STATE="$T/state"
export PATH="$T/bin:$PATH"
mkdir -p "$T/bin" "$CORE_ROOT" "$STUB_STATE"
printf '%s\n' '^* ntp.example.net 2 6 377 12 +1ms[+1ms] +/- 5ms' > "$STUB_STATE/sources"
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_CALLS"
case "$*" in
  "is-enabled --quiet chrony") [ -e "$STUB_STATE/enabled" ] ;;
  "is-active --quiet chrony") [ -e "$STUB_STATE/active" ] ;;
  "enable chrony") touch "$STUB_STATE/enabled" ;;
  "start chrony" | "restart chrony") touch "$STUB_STATE/active" ;;
esac
STUB
# shellcheck disable=SC2016 # the $STUB_STATE is stub text, read when chronyc runs
printf '%s\n' '#!/usr/bin/env bash' 'cat "$STUB_STATE/sources"' > "$T/bin/chronyc"
chmod +x "$T/bin/systemctl" "$T/bin/chronyc"
conf="$CORE_ROOT/etc/chrony/conf.d/core.conf"

set_lan() { printf 'CORE_ROLE=primary\nCORE_LAN=%s\n' "$1" > "$CORE_ENV"; }

# (1) A missing env file or a CORE_LAN that is not an IPv4 CIDR is refused with one line and exit 1, and nothing is written.
rm -f "$CORE_ENV"
if bash "$STEP" apply > /dev/null 2> "$T/err"; then fail "accepted a missing env file"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a missing env file did not give one line"
for bad in "" "192.0.2.0" "192.0.2.0/33" "256.0.0.0/8" "lan" "2001:db8::/64"; do
  set_lan "$bad"
  if bash "$STEP" apply > /dev/null 2> "$T/err"; then fail "accepted CORE_LAN=$bad"; fi
  [ "$(wc -l < "$T/err")" -eq 1 ] || fail "CORE_LAN=$bad did not give one line"
  [ ! -e "$conf" ] || fail "CORE_LAN=$bad wrote the file"
done
if bash "$STEP" bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi

# (2) plan writes nothing and counts the change; apply writes the two lines, then enables and restarts chrony.
set_lan "192.0.2.0/24"
[ "$(bash "$STEP" plan)" = "$(printf 'would: write %s, then restart chrony\nchanges: 1' "$conf")" ] || fail "plan output is wrong"
[ ! -e "$conf" ] || fail "plan wrote the file"
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 1" ] || fail "apply did not end changes: 1"
has "$conf" 'allow 192.0.2.0/24'
[ "$(wc -l < "$conf")" -eq 1 ] || fail "core.conf does not hold exactly one line (ST459: no pool line)"
has "$STUB_CALLS" 'systemctl enable chrony'
has "$STUB_CALLS" 'systemctl restart chrony'

# (3) A rerun changes nothing, writes nothing and calls no systemctl.
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "rerun did not end changes: 0"
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 0" ] || fail "plan after apply did not end changes: 0"
grep -Eq 'systemctl (enable|start|restart)' "$STUB_CALLS" && fail "a rerun changed the chrony service"

# (4) A changed CORE_LAN rewrites the file and restarts chrony.
set_lan "192.0.2.128/25"
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 1" ] || fail "a changed CORE_LAN did not end changes: 1"
has "$conf" 'allow 192.0.2.128/25'
has "$STUB_CALLS" 'systemctl restart chrony'

# (5) ST452: the file is right and chrony is off (disabled and inactive): plan says both, apply enables and starts it, two changes.
rm -f "$STUB_STATE/enabled" "$STUB_STATE/active"
: > "$STUB_CALLS"
[ "$(bash "$STEP" plan)" = "$(printf 'would: enable chrony\nwould: start chrony\nchanges: 2')" ] || fail "plan with the file right and chrony off is wrong"
grep -Eq 'systemctl (enable|start|restart)' "$STUB_CALLS" && fail "plan changed the chrony service"
[ "$(bash "$STEP" apply)" = "$(printf 'done: enable chrony\ndone: start chrony\nchanges: 2')" ] || fail "apply with the file right and chrony off is wrong"
has "$STUB_CALLS" 'systemctl enable chrony'
has "$STUB_CALLS" 'systemctl start chrony'
[ -e "$STUB_STATE/enabled" ] && [ -e "$STUB_STATE/active" ] || fail "chrony is not enabled and active after apply"

# (6) ST452: the file is right and chrony is enabled but inactive: one change, a start.
rm -f "$STUB_STATE/active"
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 1" ] || fail "enabled but inactive did not end changes: 1"
has "$STUB_CALLS" 'systemctl start chrony'
grep -Fq 'systemctl enable chrony' "$STUB_CALLS" && fail "apply enabled chrony again"

# (7) ST452: the file is right and chrony is enabled and active: no change, no service call, and a rerun is the same.
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "enabled and active did not end changes: 0"
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 0" ] || fail "plan with chrony enabled and active did not end changes: 0"
grep -Eq 'systemctl (enable|start|restart)' "$STUB_CALLS" && fail "a file right with chrony on called a service change"

# (8) ST459: chrony runs with no selected or combined source (^? is unreachable): plan says restart, apply restarts, one change.
printf '%s\n' '^? 192.0.2.1 0 6 0 - +0ns[+0ns] +/- 0ns' > "$STUB_STATE/sources"
: > "$STUB_CALLS"
[ "$(bash "$STEP" plan)" = "$(printf 'would: restart chrony (no resolved source)\nchanges: 1')" ] || fail "plan with no resolved source is wrong"
grep -Eq 'systemctl (enable|start|restart)' "$STUB_CALLS" && fail "plan restarted chrony"
[ "$(bash "$STEP" apply)" = "$(printf 'done: restart chrony (no resolved source)\nchanges: 1')" ] || fail "apply with no resolved source is wrong"
has "$STUB_CALLS" 'systemctl restart chrony'

# (9) ST459: a combined source (+) is resolved: a rerun changes nothing and does not restart chrony.
printf '%s\n' '^+ ntp.example.net 2 6 377 12 +1ms[+1ms] +/- 5ms' > "$STUB_STATE/sources"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "a combined source did not end changes: 0"

# (10) ST459: a core.conf that still has the old pool line is rewritten without it: one counted change, and chrony restarts.
printf 'allow 192.0.2.128/25\npool ntp.ubuntu.com iburst maxsources 4\n' > "$conf"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 1" ] || fail "apply with the old pool line did not end changes: 1"
[ "$(cat "$conf")" = 'allow 192.0.2.128/25' ] || fail "the old pool line was not removed"

# (11) ST485: the ST475 push timer, its service and token file are removed when present, one counted change each; absent, nothing is printed.
[ "$(bash "$STEP" apply)" = "changes: 0" ] || fail "with no push units, apply printed or changed something"
push_units="$CORE_ROOT/etc/systemd/system"
mkdir -p "$push_units" "$CORE_ROOT/etc/stacks"
touch "$push_units/core-chrony-push.timer" "$push_units/core-chrony-push.service" "$CORE_ROOT/etc/stacks/core-push.token"
[ "$(bash "$STEP" plan)" = "$(printf 'would: disable and remove core-chrony-push.timer\nwould: remove core-chrony-push.service\nwould: remove the push token file\nchanges: 3')" ] || fail "plan with the push units is wrong"
[ -e "$push_units/core-chrony-push.timer" ] || fail "plan removed the timer"
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply)" = "$(printf 'done: disable and remove core-chrony-push.timer\ndone: remove core-chrony-push.service\ndone: remove the push token file\nchanges: 3')" ] || fail "apply with the push units is wrong"
[ ! -e "$push_units/core-chrony-push.timer" ] && [ ! -e "$push_units/core-chrony-push.service" ] && [ ! -e "$CORE_ROOT/etc/stacks/core-push.token" ] || fail "the push units were not removed"
has "$STUB_CALLS" 'systemctl disable --now core-chrony-push.timer'
has "$STUB_CALLS" 'systemctl daemon-reload'
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "rerun after the push units were removed did not end changes: 0"

[ "$(wc -l < "$STEP")" -le 120 ] || fail "40-chrony is over 120 lines"

echo "ok: core-chrony.test"
