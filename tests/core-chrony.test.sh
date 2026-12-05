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
printf 'Leap status     : Normal\nReference ID    : C0A80101 (192.168.1.1)\n' > "$STUB_STATE/tracking"
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_CALLS"
case "$*" in
  "is-enabled --quiet chrony") [ -e "$STUB_STATE/enabled" ] ;;
  "is-active --quiet chrony") [ -e "$STUB_STATE/active" ] ;;
  "enable chrony") touch "$STUB_STATE/enabled" ;;
  "start chrony" | "restart chrony") touch "$STUB_STATE/active" ;;
  "is-enabled --quiet core-chrony-push.timer") [ -e "$STUB_STATE/timer_enabled" ] ;;
  "is-active --quiet core-chrony-push.timer") [ -e "$STUB_STATE/timer_active" ] ;;
  "enable --now core-chrony-push.timer") touch "$STUB_STATE/timer_enabled" "$STUB_STATE/timer_active" ;;
esac
STUB
# chronyc: `tracking` prints $STUB_STATE/tracking (ST475); anything else prints the sources.
# shellcheck disable=SC2016 # the $STUB_STATE is stub text, read when chronyc runs
printf '%s\n' '#!/usr/bin/env bash' 'if [ "${1:-}" = tracking ]; then cat "$STUB_STATE/tracking"; else cat "$STUB_STATE/sources"; fi' > "$T/bin/chronyc"
# curl (ST475): logs its arguments, keeps what it reads on stdin (the token header), and fails when $STUB_STATE/curl_fail exists.
# shellcheck disable=SC2016 # stub text, run later
printf '%s\n' '#!/usr/bin/env bash' 'echo "$*" >> "$STUB_STATE/curl_args"' 'cat >> "$STUB_STATE/curl_stdin"' '[ ! -e "$STUB_STATE/curl_fail" ]' > "$T/bin/curl"
chmod +x "$T/bin/systemctl" "$T/bin/chronyc" "$T/bin/curl"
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

# (11) ST475: with CORE_MONITOR_URL set, plan says write the script and two units and enable the timer (four changes); apply writes them,
# reloads systemd and enables the timer; a rerun changes nothing and calls no systemd change.
# SENTINEL is a made-up value the push must never print or pass in argv; it is not a credential.
SENTINEL="sentinel-$$"
PUSH="$CORE_ROOT/usr/local/sbin/core-chrony-push"
UNITS="$CORE_ROOT/etc/systemd/system"
set_lan "192.0.2.128/25"
printf 'CORE_MONITOR_URL=http://192.0.2.9:8080\nCORE_PUSH_KEY=core-services_vpnx01-chrony-sync\nCORE_PUSH_TOKEN_FILE=%s\n' "$T/push.token" >> "$CORE_ENV"
rm -f "$STUB_STATE/timer_enabled" "$STUB_STATE/timer_active"
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 4" ] || fail "plan with a monitor URL did not end changes: 4"
[ ! -e "$PUSH" ] || fail "plan wrote the push script"
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 4" ] || fail "apply with a monitor URL did not end changes: 4"
[ "$(stat -c %a "$PUSH")" = 755 ] || fail "the push script is not mode 755"
has "$UNITS/core-chrony-push.service" "EnvironmentFile=$CORE_ENV"
has "$UNITS/core-chrony-push.timer" "OnUnitActiveSec=60s"
has "$STUB_CALLS" 'systemctl daemon-reload'
has "$STUB_CALLS" 'systemctl enable --now core-chrony-push.timer'
[ -e "$STUB_STATE/timer_enabled" ] && [ -e "$STUB_STATE/timer_active" ] || fail "the push timer is not enabled and active"
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "rerun with a monitor URL did not end changes: 0"
grep -Eq 'daemon-reload|systemctl (enable|start|restart)' "$STUB_CALLS" && fail "a rerun changed systemd"

# (12) ST475: the push reads the token from its file and gives it to curl on stdin, never in argv or output. Synchronised sends success=true;
# no source sends success=false with a reason; a curl failure makes the script fail, so the unit shows it.
set -a
# shellcheck disable=SC1090 # the env file is the test's own, written above
. "$CORE_ENV"
set +a
printf '%s\n' "$SENTINEL" > "$T/push.token"; chmod 600 "$T/push.token"
rm -f "$STUB_STATE/curl_args" "$STUB_STATE/curl_stdin"
out="$(bash "$PUSH" 2>&1)" || fail "push failed when synchronised: $out"
[ -z "$out" ] || fail "push printed output when synchronised: $out"
has "$STUB_STATE/curl_args" "-fsS -K - -X POST -o /dev/null http://192.0.2.9:8080/api/v1/endpoints/core-services_vpnx01-chrony-sync/external?success=true"
has "$STUB_STATE/curl_stdin" "header = \"Authorization: Bearer $SENTINEL\""
! grep -Fq "$SENTINEL" "$STUB_STATE/curl_args" || fail "the token was in curl's arguments"
printf 'Leap status     : Not synchronised\nReference ID    : 00000000 ()\n' > "$STUB_STATE/tracking"
rm -f "$STUB_STATE/curl_args"
bash "$PUSH" > /dev/null 2>&1 || fail "push failed when not synchronised"
has "$STUB_STATE/curl_args" "-fsS -K - -X POST -o /dev/null http://192.0.2.9:8080/api/v1/endpoints/core-services_vpnx01-chrony-sync/external?success=false&error=chrony-not-synchronised"
printf 'Leap status     : Normal\nReference ID    : C0A80101 (192.168.1.1)\n' > "$STUB_STATE/tracking"
touch "$STUB_STATE/curl_fail"
if bash "$PUSH" > /dev/null 2>&1; then fail "a failed push exited 0"; fi
rm -f "$STUB_STATE/curl_fail"

# (13) ST475: a token file that is not mode 600 is refused with one line that does not show the token, and nothing is sent.
chmod 644 "$T/push.token"
rm -f "$STUB_STATE/curl_args"
if bash "$PUSH" > /dev/null 2> "$T/err"; then fail "push accepted a token file that is not mode 600"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a bad token file did not give one line"
! grep -Fq "$SENTINEL" "$T/err" || fail "the refusal showed the token"
[ ! -e "$STUB_STATE/curl_args" ] || fail "a bad token file still sent a push"
chmod 600 "$T/push.token"

# (14) ST475: check 45-chrony reports a push timer that is off, then a token file that is not mode 600; it passes with both right.
CHECK="$ROOT/stacks/core/check.d/45-chrony"
rm -f "$STUB_STATE/timer_enabled" "$STUB_STATE/timer_active"
out="$(CORE_CHECK_WAIT=0 bash "$CHECK" 2>&1)" && fail "check passed with the push timer off"
case "$out" in *"push timer is not enabled and active"*) ;; *) fail "check did not name the push timer: $out" ;; esac
touch "$STUB_STATE/timer_enabled" "$STUB_STATE/timer_active"
chmod 644 "$T/push.token"
out="$(CORE_CHECK_WAIT=0 bash "$CHECK" 2>&1)" && fail "check passed with a token file that is not mode 600"
case "$out" in *"not mode 600"*) ;; *) fail "check did not name the token file: $out" ;; esac
chmod 600 "$T/push.token"
[ -z "$(CORE_CHECK_WAIT=0 bash "$CHECK" 2>&1)" ] || fail "check did not pass with the timer and token right"
# (15) ST475: a quoted CORE_PUSH_TOKEN_FILE is read without its quotes (as 40-chrony reads CORE_MONITOR_URL): the check passes on the mode-600 file.
printf '%s\n' "CORE_PUSH_TOKEN_FILE=\"$T/push.token\"" >> "$CORE_ENV"
[ -z "$(CORE_CHECK_WAIT=0 bash "$CHECK" 2>&1)" ] || fail "check did not strip the quotes from CORE_PUSH_TOKEN_FILE"

[ "$(wc -l < "$STEP")" -le 120 ] || fail "40-chrony is over 120 lines"

echo "ok: core-chrony.test"
