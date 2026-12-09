#!/usr/bin/env bash
# MON-FR-10, MON-FR-11 (OC21 MVP 3, ST586): install.d/50-backup and check.d/50-backup in a temp unit folder, with
# systemctl, dpkg-query and apt-get stubbed. Nothing is written under /etc, and no real unit is enabled.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
M="$ROOT/stacks/monitor"
INSTALL="$M/install.d/50-backup"
CHECK="$M/check.d/50-backup"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$T/bin" "$T/units" "$T/lists"
# systemctl: is-enabled and is-active are true once enable --now has run (the "enabled" file stands for both).
cat > "$T/bin/systemctl" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$T/calls"
case "\$1" in
  is-enabled | is-active) [ -f "$T/enabled" ] ;;
  enable) touch "$T/enabled" ;;
  daemon-reload) ;;
  *) echo "stub: unexpected systemctl \$*" >&2; exit 1 ;;
esac
STUB
# dpkg-query: sqlite3 is installed unless the "no-sqlite3" file exists.
cat > "$T/bin/dpkg-query" <<STUB
#!/usr/bin/env bash
[ -f "$T/no-sqlite3" ] && exit 1
printf 'install ok installed'
STUB
# apt-get: records its calls and succeeds.
cat > "$T/bin/apt-get" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$T/apt-calls"
STUB
# A sudo stub records any call; MON_SUDO is empty, so the steps must make none.
printf '#!/bin/sh\necho "$*" >> "%s"\nexit 1\n' "$T/sudo-calls" > "$T/bin/sudo"
# mountpoint: /nas/cloud-backup is a mount point only while the "mounted" file exists (MON-FR-12).
cat > "$T/bin/mountpoint" <<STUB
#!/usr/bin/env bash
[ -f "$T/mounted" ]
STUB
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
export STK_UNIT_DIR="$T/units" MON_SUDO='' MON_APT_LISTS="$T/lists" MON_BACKUP_DIR="$T/nas/services/monitor"
F="$MON_BACKUP_DIR"
S="$T/units/monitor-backup.service"
TM="$T/units/monitor-backup.timer"
G="$T/units/gatus.service"

# The gatus unit is present before anything runs, and must stay byte-identical.
printf '%s\n' '[Service]' 'User=monitor' 'AmbientCapabilities=CAP_NET_RAW' > "$G"
cp "$G" "$T/gatus.before"

install_step() { bash "$INSTALL" "$@"; }
check_step() { bash "$CHECK"; }

# (1) Small, shellcheck-clean, and rejects a bad or missing argument.
[ "$(wc -l < "$INSTALL")" -le 120 ] || fail "50-backup is over 120 lines (MON-NFR-01)"
shellcheck "$INSTALL" "$CHECK" || fail "shellcheck on 50-backup or check 50-backup"
if install_step bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if install_step > /dev/null 2>&1; then fail "accepted no argument"; fi

# (2) check fails first: with no service file and no timer, it says not ok.
if check_step > "$T/check-before" 2>&1; then fail "check passed before anything was installed"; fi
grep -Fq 'not ok: unit:' "$T/check-before" || fail "check did not print a not ok line"

# (3) Plan on an empty folder counts the service, the timer and the enable; it writes nothing.
[ "$(install_step plan | tail -n 1)" = "changes: 3" ] || fail "plan on an empty folder did not count 3"
[ ! -e "$S" ] && [ ! -e "$TM" ] || fail "plan wrote a unit"
plan_out="$(install_step plan)"  # captured, not piped: grep -q would close the pipe early and fail the step with SIGPIPE
grep -Fxq 'would: write unit '"$S" <<< "$plan_out" || fail "plan did not say it would write the service"
grep -Fxq 'would: enable monitor-backup.timer' <<< "$plan_out" || fail "plan did not say it would enable the timer"

# (4) Apply installs both units and enables the timer.
[ "$(install_step apply | tail -n 1)" = "changes: 3" ] || fail "apply on an empty folder did not count 3"
grep -Fxq 'Type=oneshot' "$S" || fail "service is not oneshot"
grep -Fq "ExecStart=$(cd "$M/tools" && pwd -P)/backup.sh /svr/monitor /nas/cloud-backup/services/monitor" "$S" \
  || fail "service ExecStart does not run backup.sh on the monitor data into the NAS folder"
grep -Fxq 'RequiresMountsFor=/svr /nas/cloud-backup' "$S" || fail "service lacks RequiresMountsFor"
! grep -Eq '^(Restart|User|Group)=' "$S" || fail "service sets Restart, User or Group (it must run as root with no restart)"
grep -Fxq 'OnCalendar=daily' "$TM" || fail "timer is not daily"
grep -Fxq 'Persistent=true' "$TM" || fail "timer is not Persistent=true"
grep -Fxq 'WantedBy=timers.target' "$TM" || fail "timer is not wanted by timers.target"
grep -Fxq 'enable --now monitor-backup.timer' "$T/calls" || fail "the timer was not enabled"
grep -Fxq 'daemon-reload' "$T/calls" || fail "daemon-reload was not run"
[ ! -e "$T/sudo-calls" ] || fail "a step called sudo with MON_SUDO empty"

# (5) A second apply and a plan after it end changes: 0, and check is ok.
[ "$(install_step apply | tail -n 1)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(install_step plan | tail -n 1)" = "changes: 0" ] || fail "plan after apply did not end changes: 0"
[ -z "$(check_step)" ] || fail "check is not ok after apply"
check_step > /dev/null || fail "check exited non-zero after apply"

# (6) gatus.service is untouched by all of it.
cmp -s "$T/gatus.before" "$G" || fail "gatus.service changed"

# (7) A unit that differs is rewritten and counted, and check says not ok for a missing timer.
rm -f "$T/enabled"
[ "$(install_step plan | tail -n 1)" = "changes: 1" ] || fail "plan with the timer not enabled did not count 1"
check_step > "$T/check-disabled" 2>&1 && fail "check passed with the timer not enabled"
grep -Fq 'not ok: unit: monitor-backup.timer is not enabled' "$T/check-disabled" || fail "check did not name the timer"
[ "$(install_step apply | tail -n 1)" = "changes: 1" ] || fail "apply with the timer not enabled did not count 1"
check_step > /dev/null || fail "check not ok after the timer was re-enabled"
echo "Restart=on-failure" >> "$S"
[ "$(install_step plan | tail -n 1)" = "changes: 1" ] || fail "plan of a changed service did not count 1"
[ "$(install_step apply | tail -n 1)" = "changes: 1" ] || fail "apply of a changed service did not count 1"
! grep -Fxq 'Restart=on-failure' "$S" || fail "changed service was not rewritten"
[ "$(install_step plan | tail -n 1)" = "changes: 0" ] || fail "plan after the rewrite did not end changes: 0"

# (8) A missing service file is one not ok line for the service, and the step rewrites it.
rm -f "$S"
check_step > "$T/check-nosvc" 2>&1 && fail "check passed with the service file missing"
grep -Fq "not ok: unit: $S is missing" "$T/check-nosvc" || fail "check did not name the missing service file"
install_step apply > /dev/null
check_step > /dev/null || fail "check not ok after the service was rewritten"

# (9) sqlite3 missing: plan counts it, apply refreshes the apt index (no recent list) and installs it.
touch "$T/no-sqlite3"
grep -Fxq 'would: install sqlite3' <<< "$(install_step plan)" || fail "plan did not say it would install sqlite3"
[ "$(install_step plan | tail -n 1)" = "changes: 1" ] || fail "plan with sqlite3 missing did not count 1"
[ "$(install_step apply | tail -n 1)" = "changes: 1" ] || fail "apply with sqlite3 missing did not count 1"
grep -Fxq 'update' "$T/apt-calls" || fail "apt-get update was not run before the install"
grep -Fxq 'install -y sqlite3' "$T/apt-calls" || fail "apt-get install -y sqlite3 was not run"
rm -f "$T/no-sqlite3"

# (10) The NAS folder (MON-FR-12): made once when /nas/cloud-backup is a mount point; with it absent, a note and no folder.
touch "$T/mounted"
[ ! -e "$F" ] || fail "the NAS folder exists before apply"
grep -Fxq "would: make folder $F" <<< "$(install_step plan)" || fail "plan did not say it would make the NAS folder"
[ "$(install_step plan | tail -n 1)" = "changes: 1" ] || fail "plan without the NAS folder did not count 1"
[ ! -e "$F" ] || fail "plan made the NAS folder"
[ "$(install_step apply | tail -n 1)" = "changes: 1" ] || fail "apply did not count the NAS folder"
[ -d "$F" ] || fail "apply did not make the NAS folder"
[ "$(stat -c %a "$F")" = 775 ] || fail "NAS folder mode is not 0775"
[ "$(install_step apply | tail -n 1)" = "changes: 0" ] || fail "rerun after the NAS folder did not end changes: 0"
[ "$(install_step plan | tail -n 1)" = "changes: 0" ] || fail "dry run after the NAS folder did not end changes: 0"
rm -rf "$T/nas" && rm -f "$T/mounted"
install_step apply > "$T/nomount"
grep -Eq '^note: .*not mounted' "$T/nomount" || fail "no note when /nas/cloud-backup is not mounted"
[ ! -e "$T/nas" ] || fail "a folder was made with /nas/cloud-backup not mounted"
[ "$(tail -n 1 "$T/nomount")" = "changes: 0" ] || fail "an unmounted NAS counted a change"
touch "$T/mounted"

echo "ok: monitor-backup-unit.test"
