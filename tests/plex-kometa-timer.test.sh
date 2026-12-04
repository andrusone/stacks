#!/usr/bin/env bash
# PLEX-FR-04 (ST407): the plex stack's install step 30-kometa-timer, with a temp root, an env file and stubs for sudo, systemctl, install and chown.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/plex/install.d/30-kometa-timer"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
has() { grep -Fq -- "$2" "$1" || fail "$1 lacks: $2"; }

# Nothing here touches the real system: every root command goes through a sudo stub, systemctl, install and chown are stubs
# that log, and "enabled" is a flag file. Settings come from the temp env file, not the caller's environment.
unset TMDB_API_KEY MDBLIST_API_KEY RADARR_URL RADARR_API_KEY
mkdir -p "$T/bin"
cat > "$T/bin/sudo" << 'STUB'
#!/usr/bin/env bash
[ "$1" = -n ] && shift
case "$1" in cmp | test) ;; *) echo "sudo $*" >> "$STUB_CALLS" ;; esac # read-only probes are not changes
exec "$@"
STUB
cat > "$T/bin/systemctl" << 'STUB'
#!/usr/bin/env bash
if [ "$1" = is-enabled ]; then [ -e "$T_ENABLED" ]; exit; fi
if [ "$1" = is-active ]; then [ -e "$T_ACTIVE" ]; exit; fi
echo "systemctl $*" >> "$STUB_CALLS"
case "$1 $2" in
  "enable --now") touch "$T_ENABLED" "$T_ACTIVE" ;;
  "start kometa.timer") touch "$T_ACTIVE" ;;
esac
exit 0
STUB
cat > "$T/bin/install" << 'STUB'
#!/usr/bin/env bash
echo "install $*" >> "$STUB_CALLS"
cp "${@: -2:1}" "${@: -1}"
STUB
cat > "$T/bin/chown" << 'STUB'
#!/usr/bin/env bash
echo "chown $*" >> "$STUB_CALLS"
STUB
chmod +x "$T"/bin/*

export STUB_CALLS="$T/calls" T_ENABLED="$T/enabled" T_ACTIVE="$T/active" PLEX_ROOT="$T/root" PLEX_ENV="$T/plex.env" PLEX_SUDO="$T/bin/sudo -n"
export PATH="$T/bin:$PATH"
: > "$STUB_CALLS"

# The env file has quotes, spaces and CRLF, so the values read are the bare ones.
{
  printf 'PLEX_CLAIM=\n'
  printf 'TMDB_API_KEY="fixture-tmdb"\r\n'
  printf "MDBLIST_API_KEY='fixture-mdb'   \r\n"
  printf 'RADARR_URL= "http://radarr.test:7878" \r\n'
  printf 'RADARR_API_KEY=fixture-radarr\r\n'
} > "$T/plex.env"

CFG="$T/root/svr/plex/config/kometa.yml"
UNITS="$T/root/etc/systemd/system"

# (1) A newline in a value is refused with one line before anything is written.
if RADARR_API_KEY=$'a\nb' bash "$STEP" apply > /dev/null 2> "$T/err"; then fail "accepted a value with a newline"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a newline value did not give one line"
[ ! -e "$T/root" ] || fail "a refused value wrote under the root"

# (2) plan writes nothing and counts the five pieces: config, two units, state folder, enable.
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 5" ] || fail "plan did not end changes: 5"
[ ! -e "$T/root" ] || fail "plan wrote under the root"

# (3) apply: the config with the env values unquoted and the placeholders, mode and owner set in one install.
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 5" ] || fail "apply did not end changes: 5"
has "$CFG" '  url: "http://127.0.0.1:32400"'
has "$CFG" '  token: "REPLACE_AFTER_CLAIM"'
has "$CFG" '  apikey: "fixture-tmdb"'
has "$CFG" '  apikey: "fixture-mdb"'
has "$CFG" '  url: "http://radarr.test:7878"'
has "$CFG" '  token: "fixture-radarr"'
has "$CFG" 'libraries: {}'
has "$STUB_CALLS" "install -m 0640 -o root -g kometa"
has "$STUB_CALLS" "chown kometa $T/root/svr/plex/data/kometa-state"
[ -d "$T/root/svr/plex/data/kometa-state" ] || fail "apply did not create the state folder"

# (4) The two units with the expected lines, a daemon-reload, and the timer enabled.
has "$UNITS/kometa.service" "User=kometa"
has "$UNITS/kometa.service" "Type=oneshot"
has "$UNITS/kometa.service" "ExecStart=/opt/plex/kometa/current/venv/bin/python /opt/plex/kometa/current/app/kometa.py --config /svr/plex/config/kometa.yml --read-only-config --run"
has "$UNITS/kometa.service" "NoNewPrivileges=true"
has "$UNITS/kometa.service" "ProtectSystem=strict"
has "$UNITS/kometa.service" "ReadWritePaths=/svr/plex/logs /svr/plex/data/kometa-state"
has "$UNITS/kometa.timer" "OnCalendar=*-*-* 06:00:00 UTC"
has "$UNITS/kometa.timer" "RandomizedDelaySec=5min"
has "$UNITS/kometa.timer" "Persistent=true"
has "$STUB_CALLS" "systemctl daemon-reload"
has "$STUB_CALLS" "systemctl enable --now kometa.timer"

# (5) An existing config is left alone, and a rerun with everything in place changes nothing and runs no change command.
echo "sentinel: keep" > "$CFG"
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "rerun did not end changes: 0"
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 0" ] || fail "plan after apply did not end changes: 0"
has "$CFG" "sentinel: keep"
[ ! -s "$STUB_CALLS" ] || fail "a rerun called a change command"

# (5b) Enabled but not active: one change, a start and no enable; a rerun then changes nothing.
rm -f "$T_ACTIVE"
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 1" ] || fail "plan with an inactive timer did not end changes: 1"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 1" ] || fail "apply with an inactive timer did not end changes: 1"
has "$STUB_CALLS" "systemctl start kometa.timer"
! grep -q "systemctl enable" "$STUB_CALLS" || fail "an enabled timer was enabled again"
[ -e "$T_ACTIVE" ] || fail "the timer was not started"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "rerun after start did not end changes: 0"

# (6) The step and this test stay small.
[ "$(wc -l < "$STEP")" -le 120 ] || fail "30-kometa-timer is over 120 lines"
[ "$(wc -l < "$0")" -le 150 ] || fail "plex-kometa-timer.test.sh is over 150 lines"

echo "ok: plex-kometa-timer.test"
