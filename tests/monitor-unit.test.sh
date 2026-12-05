#!/usr/bin/env bash
# MON-FR-03 (ST314): the monitor's install step 20-unit writes gatus.service in a temp unit folder with systemctl stubbed.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/monitor/install.d/20-unit"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# The expected unit, written out here independently of the step.
cat > "$T/expected.unit" <<UNIT
[Unit]
Description=Gatus status page (monitor stack)
After=network-online.target
Wants=network-online.target
RequiresMountsFor=/svr

[Service]
User=monitor
Environment=GATUS_CONFIG_PATH=/svr/monitor/config
EnvironmentFile=$T/tokens.env
ExecStart=/opt/monitor/current/gatus
Restart=on-failure
AmbientCapabilities=CAP_NET_RAW
CapabilityBoundingSet=CAP_NET_RAW

[Install]
WantedBy=multi-user.target
UNIT

# A systemctl stub: records each call; is-enabled is true once enable has run.
mkdir -p "$T/bin" "$T/units"
cat > "$T/bin/systemctl" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$T/calls"
case "\$1" in
  is-enabled) [ -f "$T/enabled" ] ;;
  enable) touch "$T/enabled" ;;
  daemon-reload) ;;
  *) echo "stub: unexpected systemctl \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "$T/bin/systemctl"
# A sudo stub records any call; MON_SUDO is empty, so the step must make none.
printf '#!/bin/sh\necho "$*" >> "%s"\nexit 1\n' "$T/sudo-calls" > "$T/bin/sudo" && chmod +x "$T/bin/sudo"
export PATH="$T/bin:$PATH"
export STK_UNIT_DIR="$T/units" MON_SUDO= MON_TOKEN_FILE="$T/tokens.env"
U="$T/units/gatus.service"
TK="$T/tokens.env"

step() { bash "$STEP" "$@"; }

# (1) The step is small, shellcheck-clean and rejects a bad argument.
[ "$(wc -l < "$STEP")" -le 120 ] || fail "20-unit is over 120 lines"
shellcheck "$STEP" || fail "shellcheck on 20-unit"
if step bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if step > /dev/null 2>&1; then fail "accepted no argument"; fi

# (2) Plan on an empty folder counts the unit, the token file and the enable; apply does all three.
[ "$(step plan | tail -n 1)" = "changes: 3" ] || fail "plan on empty folder did not count 3"
[ ! -e "$U" ] && [ ! -e "$TK" ] || fail "plan wrote a file"
[ "$(step apply | tail -n 1)" = "changes: 3" ] || fail "apply on empty folder did not count 3"
cmp -s "$T/expected.unit" "$U" || fail "written unit differs from the expected text"
# ST475: the token file holds two placeholders (no real token), is mode 600, and the unit loads it.
[ "$(stat -c %a "$TK")" = 600 ] || fail "token file is not mode 600"
for n in 1 2; do grep -Eq "^MON_CHRONY_TOKEN_VPNX0$n=." "$TK" || fail "token file lacks a non-empty value for chrony token $n"; done
grep -Fxq 'daemon-reload' "$T/calls" || fail "daemon-reload was not run"
grep -Fxq 'enable gatus.service' "$T/calls" || fail "enable was not run"
! grep -Eq '(^| )(start|restart)( |$)' "$T/calls" || fail "step started the service"

# (3) A rerun and the plan after it end changes: 0.
[ "$(step apply | tail -n 1)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan | tail -n 1)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"

# (3b) ST475: a real token written by the owner survives a rerun; a token file that is not mode 600 is counted and fixed.
printf '%s=%s\n' MON_CHRONY_TOKEN_VPNX01 real-value MON_CHRONY_TOKEN_VPNX02 real-value-2 > "$TK"
[ "$(step apply | tail -n 1)" = "changes: 0" ] || fail "rerun rewrote the token file"
grep -Fxq "$(printf '%s=%s' MON_CHRONY_TOKEN_VPNX01 real-value)" "$TK" || fail "rerun lost the owner's token"
chmod 644 "$TK"
[ "$(step plan | tail -n 1)" = "changes: 1" ] || fail "plan of a token file not mode 600 did not count 1"
[ "$(stat -c %a "$TK")" = 644 ] || fail "plan changed the token file mode"
[ "$(step apply | tail -n 1)" = "changes: 1" ] || fail "apply of a token file not mode 600 did not count 1"
[ "$(stat -c %a "$TK")" = 600 ] || fail "apply did not set the token file to mode 600"

# (4) A unit that differs is rewritten and counted.
echo "Environment=GATUS_CONFIG_PATH=/tmp/other" > "$U"
[ "$(step plan | tail -n 1)" = "changes: 1" ] || fail "plan of a changed unit did not count 1"
[ "$(step apply | tail -n 1)" = "changes: 1" ] || fail "apply of a changed unit did not count 1"
cmp -s "$T/expected.unit" "$U" || fail "changed unit was not rewritten to the expected text"
[ "$(step plan | tail -n 1)" = "changes: 0" ] || fail "plan after the rewrite did not end changes: 0"

# (5) systemd-analyze verify, when it exists. Only lines about gatus count (the host's other units print their own
# warnings). The one allowed complaint is the missing binary: it is installed by a later story.
if command -v systemd-analyze >/dev/null 2>&1; then
  verify_out="$(systemd-analyze verify "$U" 2>&1 || true)"
  own="$(printf '%s\n' "$verify_out" | grep 'gatus' || true)"
  if printf '%s\n' "$own" | grep -v 'Command /opt/monitor/current/gatus is not executable' | grep -q .; then
    printf '%s\n' "$verify_out" >&2
    fail "systemd-analyze verify reports a problem with gatus.service other than the missing binary"
  fi
fi

# (5b) ST475: a token file whose folder does not exist yet (a host with no /etc/stacks) is created, with its folder.
MON_TOKEN_FILE="$T/nofolder/etc/tokens.env" step apply > /dev/null || fail "apply failed when the token file's folder is missing"
[ "$(stat -c %a "$T/nofolder/etc/tokens.env")" = 600 ] || fail "token file in a new folder is not mode 600"

# (6) With MON_SUDO empty no root command went through sudo.
[ ! -e "$T/sudo-calls" ] || fail "step called sudo with MON_SUDO empty: $(cat "$T/sudo-calls")"

echo "ok: monitor-unit.test"
