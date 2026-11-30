#!/usr/bin/env bash
# MON-FR-06 (ST318, ST358): the monitor's prove-restart.sh with stub systemctl and curl in a temp folder.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/monitor/prove-restart.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: root commands run without sudo, the page is a stub, and the poll waits 2 seconds, not 30.
export MON_SUDO="" PROVE_URL="http://stub.invalid:8080" PROVE_WAIT=2 STUB_DIR="$T"
mkdir -p "$T/bin"

# Stubs log each call to $STUB_DIR/calls. The files sick, restart_fails, statuses and empty_polls are the state they read:
# empty_polls is how many suites polls answer an empty list before statuses is served.
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_DIR/calls"
case "$1 $2" in
  "restart gatus.service") [ ! -f "$STUB_DIR/restart_fails" ] ;;
  *) echo "stub: unexpected systemctl $*" >&2; exit 1 ;;
esac
STUB
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_DIR/calls"
case "$*" in
  *"/health"*) if [ -f "$STUB_DIR/sick" ]; then printf 503; else printf 200; fi ;;
  *"/api/v1/suites/statuses"*)
    n="$(cat "$STUB_DIR/empty_polls" 2>/dev/null || echo 0)"
    if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$STUB_DIR/empty_polls"; printf '[]'; else cat "$STUB_DIR/statuses"; fi ;;
  *) echo "stub: unexpected curl $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$T/bin/systemctl" "$T/bin/curl"
export PATH="$T/bin:$PATH"

step() { bash "$STEP" > "$T/out" 2> "$T/err"; }
reset() { rm -f "$T/calls" "$T/sick" "$T/restart_fails" "$T/empty_polls"; : > "$T/out"; : > "$T/err"; }
result() { printf '{"status":200,"timestamp":"%s"}' "$1"; }
statuses() { printf '[{"name":"site","group":"","key":"site","results":[%s]}]\n' "$1" > "$T/statuses"; }
old="$(date -u -d '-1 day' +%Y-%m-%dT%H:%M:%S.123456789Z)"
new="$(date -u -d '+1 hour' +%Y-%m-%dT%H:%M:%S.987654321Z)"

# expect_fail <text>: the step exits 1 with exactly one FAIL: line on stderr that says <text>, and prints no ok.
expect_fail() {
  if step; then fail "passed, expected a FAIL line about: $1"; fi
  [ "$(wc -l < "$T/err")" -eq 1 ] || fail "FAIL did not print exactly one line"
  grep -Fq 'FAIL: ' "$T/err" || fail "line does not start with FAIL:"
  grep -Fq -- "$1" "$T/err" || fail "FAIL line does not say: $1"
  [ ! -s "$T/out" ] || fail "printed ok on a failure"
}

# (1) The script is small, shellcheck-clean and executable.
[ -x "$STEP" ] || fail "prove-restart.sh is not executable"
[ "$(wc -l < "$STEP")" -le 60 ] || fail "prove-restart.sh is over 60 lines"
shellcheck "$STEP" || fail "shellcheck on prove-restart.sh"

# (2) An old result beside a new one: ok restart, one restart of gatus, and no reboot.
reset
statuses "$(result "$old"),$(result "$new")"
step || fail "an old result did not pass: $(cat "$T/err")"
[ "$(cat "$T/out")" = "ok restart" ] || fail "an old result did not print exactly ok restart"
[ ! -s "$T/err" ] || fail "an old result printed on stderr"
[ "$(grep -c '^systemctl restart gatus.service$' "$T/calls")" -eq 1 ] || fail "restart of gatus was not run exactly once"
! grep -Eq 'reboot|shutdown' "$T/calls" || fail "the script rebooted or shut down"
! grep -Fq 'endpoints/statuses' "$T/calls" || fail "read the endpoints list instead of the suites list"

# (3) Only new results: FAIL, because nothing from before the restart is on the page.
reset
statuses "$(result "$new")"
expect_fail "older than the restart"

# (4) No results at all: FAIL with the same reason.
reset
statuses ""
expect_fail "older than the restart"

# (5) A down page: /health never answers 200, so FAIL names /health even though old results exist.
reset
statuses "$(result "$old")"
touch "$T/sick"
expect_fail "/health"

# (6) A restart that fails: FAIL names the restart, and /health is not polled.
reset
statuses "$(result "$old")"
touch "$T/restart_fails"
expect_fail "systemctl restart"
! grep -Fq '/health' "$T/calls" || fail "polled /health after the restart failed"

# (7) The suites list is empty on the first two polls and holds an old result on the third: ok restart, and the script
# waited for the third poll before it restarted gatus.
reset
statuses "$(result "$old")"
echo 2 > "$T/empty_polls"
PROVE_WAIT=3 step || fail "a list that filled on the third poll did not pass: $(cat "$T/err")"
[ "$(cat "$T/out")" = "ok restart" ] || fail "a list that filled on the third poll did not print exactly ok restart"
[ "$(sed '/^systemctl restart/q' "$T/calls" | grep -c 'suites/statuses')" -eq 3 ] || fail "did not poll the suites list three times before the restart"

echo "ok: monitor-restart.test"
