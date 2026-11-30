#!/usr/bin/env bash
# MON-FR-05 (ST317): the monitor's install step 40-listen with stub systemctl, ufw and curl in a temp folder.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/monitor/install.d/40-listen"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: root commands run without sudo, and the paths point into the temp folder.
export MON_SUDO="" MON_ROOT="$T/opt" MON_CONFIG_DIR="$T/config" STK_UNIT_DIR="$T/units"
export STUB_DIR="$T"
mkdir -p "$T/bin"

# Stubs log each call to $STUB_DIR/calls. "active" and "rule" are the state the stubs keep.
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_DIR/calls"
case "$1" in
  is-active) [ -f "$STUB_DIR/active" ] ;;
  start) touch "$STUB_DIR/active" ;;
  *) echo "stub: unexpected systemctl $*" >&2; exit 1 ;;
esac
STUB
cat > "$T/bin/ufw" <<'STUB'
#!/usr/bin/env bash
echo "ufw $*" >> "$STUB_DIR/calls"
case "$1" in
  status)
    echo "Status: active"
    if [ -f "$STUB_DIR/rule" ]; then echo "8080/tcp                   ALLOW       10.10.0.0/16"; fi ;;
  allow) touch "$STUB_DIR/rule" ;;
  *) echo "stub: unexpected ufw $*" >&2; exit 1 ;;
esac
STUB
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_DIR/calls"
if [ -f "$STUB_DIR/deaf" ]; then echo "curl: (7) Failed to connect" >&2; exit 7; fi
if [ -f "$STUB_DIR/late" ] && [ "$(cat "$STUB_DIR/late")" -gt 0 ]; then
  echo $(($(cat "$STUB_DIR/late") - 1)) > "$STUB_DIR/late"
  echo "curl: (7) Failed to connect" >&2; exit 7
fi
if [ -f "$STUB_DIR/sick" ]; then echo DOWN; else echo UP; fi
STUB
chmod +x "$T/bin/systemctl" "$T/bin/ufw" "$T/bin/curl"
export PATH="$T/bin:$PATH"

step() { bash "$STEP" "$@"; }
reset() { rm -f "$T/active" "$T/rule" "$T/sick" "$T/deaf" "$T/late" "$T/calls"; }

# (1) The step is small, shellcheck-clean and rejects a bad or missing argument.
[ "$(wc -l < "$STEP")" -le 120 ] || fail "40-listen is over 120 lines"
shellcheck "$STEP" || fail "shellcheck on 40-listen"
if step bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if step > /dev/null 2>&1; then fail "accepted no argument"; fi

# (2) Plan on a fresh machine counts two changes and runs no change: no start, no allow, no curl.
reset
[ "$(step plan | tail -n 1)" = "changes: 2" ] || fail "plan on a fresh machine did not count 2"
[ ! -e "$T/active" ] && [ ! -e "$T/rule" ] || fail "plan changed the state"
! grep -Eq '^(systemctl start|ufw allow|curl)' "$T/calls" || fail "plan ran start, allow or curl"

# (3) Apply starts the service, adds exactly one LAN rule for 8080/tcp, asks /health and ends changes: 2.
[ "$(step apply | tail -n 1)" = "changes: 2" ] || fail "apply on a fresh machine did not count 2"
grep -Fxq 'systemctl start gatus.service' "$T/calls" || fail "start was not run"
[ "$(grep -c '^ufw allow' "$T/calls")" -eq 1 ] || fail "ufw allow was not run exactly once"
grep -Fxq 'ufw allow from 10.10.0.0/16 to any port 8080 proto tcp' "$T/calls" || fail "ufw allow has the wrong rule"
! grep -Eq '^ufw (enable|disable|reset)' "$T/calls" || fail "step changed ufw's state"
grep -Fxq 'curl -fsS http://127.0.0.1:8080/health' "$T/calls" || fail "apply did not ask /health"

# (4) A rerun and the plan after it end changes: 0.
[ "$(step apply | tail -n 1)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan | tail -n 1)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"

# (5) A health reply that does not say UP fails the step with one line.
reset
step apply > /dev/null
touch "$T/sick"
if LISTEN_WAIT=2 step apply > /dev/null 2> "$T/err"; then fail "apply passed with a health reply that is not UP"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "health failure did not print exactly one line"
grep -Fq 'gatus' "$T/err" || fail "health failure line does not name gatus"

# (6) Gatus refuses the first two asks and listens on the third: apply still passes, after three asks.
reset
echo 2 > "$T/late"
[ "$(step apply | tail -n 1)" = "changes: 2" ] || fail "apply did not pass when /health answered UP on the third ask"
[ "$(grep -c '^curl ' "$T/calls")" -eq 3 ] || fail "apply did not ask /health three times"

# (7) Gatus never listens: apply exits 1 with one line after LISTEN_WAIT=2 asks.
reset
touch "$T/deaf"
if LISTEN_WAIT=2 step apply > /dev/null 2> "$T/err"; then fail "apply passed when /health never answered"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "silent /health did not print exactly one line"
[ "$(grep -c '^curl ' "$T/calls")" -eq 2 ] || fail "apply did not stop after LISTEN_WAIT=2 asks"

echo "ok: monitor-listen.test"
