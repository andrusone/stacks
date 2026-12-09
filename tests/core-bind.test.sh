#!/usr/bin/env bash
# CORE-FR-03 (ST398): the core stack's install step 20-bind with stub named-checkzone, named-checkconf and systemctl, under a temp CORE_ROOT.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/20-bind"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: CORE_ROOT points into the temp folder and root commands run as the stubs.
export STUB_DIR="$T" CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="$T/bin/rootcmd"
mkdir -p "$T/bin"
ZONE_FILE=db.core.andrusonline.com
ZONE_COPY="$T/root/svr/core/data/zone/$ZONE_FILE"
BIND="$T/root/etc/bind"
OPTIONS="$BIND/named.conf.options"
LOCAL="$BIND/named.conf.local"
APP_PROFILE="$T/root/etc/apparmor.d/usr.sbin.named"
APP_LOCAL="$T/root/etc/apparmor.d/local/usr.sbin.named"

# named-checkzone: passes unless the zone holds the word "broken"; its error line goes to stderr.
cat > "$T/bin/named-checkzone" <<'STUB'
#!/usr/bin/env bash
echo "named-checkzone $*" >> "$STUB_DIR/calls"
if grep -q broken "$2"; then echo "zone $1: broken record in $2" >&2; exit 1; fi
echo "zone $1/IN: loaded serial 1 OK"
STUB
# named-checkconf: fails when $STUB_DIR/checkconf_fail exists.
cat > "$T/bin/named-checkconf" <<'STUB'
#!/usr/bin/env bash
echo "named-checkconf $*" >> "$STUB_DIR/calls"
if [ -f "$STUB_DIR/checkconf_fail" ]; then echo "named-checkconf: stub error in named.conf.options" >&2; exit 1; fi
STUB
# ST450: apparmor_parser is a stub too, so no real profile is ever loaded; it logs its arguments and fails once when $STUB_DIR/parser_fail_once exists.
cat > "$T/bin/apparmor_parser" <<'STUB'
#!/usr/bin/env bash
echo "apparmor_parser $*" >> "$STUB_DIR/calls"
if [ -f "$STUB_DIR/parser_fail_once" ]; then rm -f "$STUB_DIR/parser_fail_once"; echo "apparmor_parser: stub failure" >&2; exit 1; fi
STUB
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_DIR/calls"
STUB
cat > "$T/bin/rootcmd" <<'STUB'
#!/usr/bin/env bash
echo "root $*" >> "$STUB_DIR/calls"
exec "$@"
STUB
# ST440: zone-owner is the zone copy's owner (chown sets it, stat reports it); core-members is group core's members (usermod sets it).
cat > "$T/bin/getent" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "passwd bind") exit 0 ;;
  "group core") echo "core:x:990:$(cat "$STUB_DIR/core-members" 2> /dev/null)" ;;
  *) exit 2 ;;
esac
STUB
cat > "$T/bin/chown" <<'STUB'
#!/usr/bin/env bash
[ "$1" = bind ] && echo bind > "$STUB_DIR/zone-owner"
exit 0
STUB
cat > "$T/bin/stat" <<'STUB'
#!/usr/bin/env bash
case "$*" in "-c %U "*) cat "$STUB_DIR/zone-owner" 2> /dev/null || echo root ;; *) exec /usr/bin/stat "$@" ;; esac
STUB
cat > "$T/bin/usermod" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "-aG core" ] && printf %s "$3" > "$STUB_DIR/core-members"
exit 0
STUB
chmod +x "$T/bin/named-checkzone" "$T/bin/named-checkconf" "$T/bin/apparmor_parser" "$T/bin/systemctl" "$T/bin/rootcmd" "$T/bin/getent" "$T/bin/chown" "$T/bin/stat" "$T/bin/usermod"
export PATH="$T/bin:$PATH"

ZONE=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2')
BROKEN=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' 'broken IN A not-an-address')

step() { bash "$STEP" "$@"; }
env_for() { printf 'CORE_PEER=%s\nCORE_ADDR=10.10.0.2\n' "$1" > "$CORE_ENV"; }
put_zone() { mkdir -p "$(dirname "$ZONE_COPY")"; printf '%s\n' "$1" > "$ZONE_COPY"; }
reset() { rm -rf "$T/root"; rm -f "$T/checkconf_fail" "$T/parser_fail_once" "$T/zone-owner" "$T/core-members"; : > "$T/calls"; put_zone "$1"; mkdir -p "$(dirname "$APP_PROFILE")"; : > "$APP_PROFILE"; }
count() { grep -c "^$1" "$T/calls" || true; }

# (1) The step is small, shellcheck-clean and rejects a bad or missing argument.
[ -x "$STEP" ] || fail "20-bind is not executable"
[ "$(wc -l < "$STEP")" -le 150 ] || fail "20-bind is over 150 lines (ST591 lifted the cap from 120)"
shellcheck "$STEP" || fail "shellcheck on 20-bind"
if step bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if step > /dev/null 2>&1; then fail "accepted no argument"; fi

# (2) Fresh: plan names two writes and a restart and writes nothing; apply writes both files, checks them and restarts named.
reset "$ZONE"
env_for 10.10.0.3
[ "$(step plan)" = "$(printf '%s\n' "would: give $ZONE_COPY to bind" 'would: add bind to group core' 'would: write /etc/bind/named.conf.options' 'would: write /etc/bind/named.conf.local' 'would: apparmor: allow named to read the zone folder' 'would: restart named' 'changes: 6')" ] \
  || fail "plan on a fresh machine did not name the owner, the group, two writes, the AppArmor line and a restart"
[ ! -e "$OPTIONS" ] && [ ! -e "$LOCAL" ] && [ ! -e "$APP_LOCAL" ] || fail "plan wrote a file"
[ "$(count 'apparmor_parser')" -eq 0 ] || fail "plan ran apparmor_parser"
[ "$(count systemctl)" -eq 0 ] && [ "$(count named-checkconf)" -eq 0 ] || fail "plan restarted named or ran checkconf"
[ ! -e "$T/zone-owner" ] && [ ! -e "$T/core-members" ] || fail "plan changed the owner or the group"
[ "$(step apply)" = "$(printf '%s\n' "done: give $ZONE_COPY to bind" 'done: add bind to group core' 'done: write /etc/bind/named.conf.options' 'done: write /etc/bind/named.conf.local' 'done: apparmor: allow named to read the zone folder' 'done: restart named' 'changes: 6')" ] \
  || fail "apply on a fresh machine did not print the owner, the group, two writes, the AppArmor line and a restart with changes: 6"
grep -Fxq '# stacks core: the zone folder' "$APP_LOCAL" || fail "AppArmor local file has no comment line"
[ "$(grep -Fxc '/svr/core/data/zone/** r,' "$APP_LOCAL")" -eq 1 ] || fail "AppArmor local file does not hold the zone line once"
grep -Fxq "root apparmor_parser -r $APP_PROFILE" "$T/calls" || fail "the AppArmor profile was not reloaded with -r"
# named is restarted only after the profile is reloaded, so it picks up the new rule
[ "$(grep -n '^root apparmor_parser' "$T/calls" | cut -d: -f1)" -lt "$(grep -n '^root systemctl restart named' "$T/calls" | cut -d: -f1)" ] || fail "named restarted before the AppArmor reload"
[ "$(cat "$T/zone-owner")" = bind ] || fail "the zone copy is not owned by bind"
[ "$(cat "$T/core-members")" = bind ] || fail "bind is not in group core"
grep -Fq 'listen-on port 5353 { 127.0.0.1; };' "$OPTIONS" || fail "options do not listen on 127.0.0.1 port 5353"
grep -Fq 'listen-on-v6 { none; };' "$OPTIONS" || fail "options leave IPv6 listening"
grep -Fq 'recursion no;' "$OPTIONS" || fail "options do not turn recursion off"
grep -Fq 'allow-transfer { 10.10.0.3; };' "$OPTIONS" || fail "transfers are not allowed to CORE_PEER only"
grep -Fq 'zone "core.andrusonline.com" {' "$LOCAL" || fail "local file has no zone block for \$ORIGIN"
grep -Fq 'type primary;' "$LOCAL" || fail "zone block is not primary"
grep -Fq "file \"/svr/core/data/zone/$ZONE_FILE\";" "$LOCAL" || fail "zone block does not name the served copy"
grep -Fxq "named-checkzone core.andrusonline.com $ZONE_COPY" "$T/calls" || fail "the zone was not checked before it was written"
grep -Fxq 'named-checkconf ' "$T/calls" || fail "the config was not checked after it was written"
grep -Fxq 'root systemctl enable named' "$T/calls" || fail "named was not enabled through CORE_SUDO"
grep -Fxq 'root systemctl restart named' "$T/calls" || fail "named was not restarted through CORE_SUDO"

# (3) A rerun and the plan after it end changes: 0 and do not restart named again.
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ "$(count systemctl)" -eq 2 ] || fail "rerun restarted named"
[ "$(count named-checkconf)" -eq 1 ] || fail "rerun ran checkconf again"
[ "$(count 'root chown')" -eq 1 ] && [ "$(count 'root usermod')" -eq 1 ] || fail "rerun gave the zone or the group again"
[ "$(grep -Fxc '/svr/core/data/zone/** r,' "$APP_LOCAL")" -eq 1 ] || fail "rerun wrote the AppArmor line again"
[ "$(count 'root apparmor_parser')" -eq 1 ] || fail "rerun reloaded the AppArmor profile again"

# (4) A changed CORE_PEER rewrites only the options file, and names only that write and the restart.
env_for 10.10.0.9
[ "$(step plan)" = "$(printf '%s\n' 'would: write /etc/bind/named.conf.options' 'would: restart named' 'changes: 2')" ] \
  || fail "plan after a peer change did not name only the options file and the restart"
[ "$(step apply)" = "$(printf '%s\n' 'done: write /etc/bind/named.conf.options' 'done: restart named' 'changes: 2')" ] \
  || fail "apply after a peer change did not rewrite only the options file"
grep -Fq 'allow-transfer { 10.10.0.9; };' "$OPTIONS" || fail "options did not take the new peer"

# (5) A zone that fails named-checkzone stops the step before any write, in plan or apply.
reset "$BROKEN"
env_for 10.10.0.3
if step plan > /dev/null 2> "$T/err"; then fail "plan passed a zone that named-checkzone rejected"; fi
grep -Fq 'broken record' "$T/err" || fail "plan did not show the checker's line"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed a zone that named-checkzone rejected"; fi
grep -Fq 'broken record' "$T/err" || fail "apply did not show the checker's line"
[ ! -e "$OPTIONS" ] && [ ! -e "$LOCAL" ] && [ ! -e "$APP_LOCAL" ] || fail "a failing zone wrote a config file"
[ "$(count systemctl)" -eq 0 ] || fail "a failing zone restarted named"

# (6) A config that fails named-checkconf is an error, and named is not restarted.
reset "$ZONE"
env_for 10.10.0.3
touch "$T/checkconf_fail"
if step apply > /dev/null 2> "$T/err"; then fail "apply passed when named-checkconf failed"; fi
grep -Fq 'named was not restarted' "$T/err" || fail "checkconf failure did not say named was not restarted"
[ "$(count systemctl)" -eq 0 ] || fail "checkconf failure restarted named"

# (6b) ST450: a failed AppArmor reload takes the zone line back out and does not restart named; the rerun appends the line and reloads once more.
reset "$ZONE"; env_for 10.10.0.3; touch "$T/parser_fail_once"
if step apply > /dev/null 2> "$T/err"; then fail "apply passed when apparmor_parser failed"; fi
! grep -Fq 'zone' "$APP_LOCAL" 2> /dev/null && [ "$(count systemctl)" -eq 0 ] || fail "a failed reload left the zone line or restarted named"
[ "$(step apply | tail -n 1)" = "changes: 2" ] && [ "$(count 'root apparmor_parser')" -eq 2 ] && [ "$(grep -Fxc '/svr/core/data/zone/** r,' "$APP_LOCAL")" -eq 1 ] && [ "$(count systemctl)" -eq 2 ] || fail "the rerun after a failed reload did not append, reload once and restart named"

# (7) A missing zone copy is refused with one line, and nothing runs.
reset "$ZONE"
rm -f "$ZONE_COPY"
# ST440: before 05-zone has copied the zone, plan names the same five changes a fresh apply makes.
printf '%s\n' 'CORE_PEER=10.10.0.3' 'CORE_ADDR=10.10.0.2' 'CORE_ZONE_URL=/unused' > "$CORE_ENV"
[ "$(step plan | tail -n 1)" = "changes: 6" ] || fail "plan with no zone copy did not name changes: 6"
[ "$(step plan | grep -Fxc 'would: apparmor: allow named to read the zone folder')" -eq 1 ] || fail "plan with no zone copy did not name the AppArmor line"
[ ! -e "$APP_LOCAL" ] || fail "plan with no zone copy wrote the AppArmor file"
[ ! -e "$T/zone-owner" ] && [ ! -e "$T/core-members" ] || fail "plan with no zone copy changed the owner or the group"
env_for 10.10.0.3
if step apply > /dev/null 2> "$T/err"; then fail "apply passed with no zone copy"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "missing zone copy did not print exactly one line"
[ ! -e "$OPTIONS" ] && [ ! -e "$APP_LOCAL" ] || fail "missing zone copy wrote a file"
# ST461: a blank or missing CORE_PEER allows no transfers (none). A fresh apply writes that line and restarts named once (six changes, as with a peer); the rerun ends changes: 0 and does not restart named.
reset "$ZONE"
env_for ""
[ "$(step apply | tail -n 1)" = "changes: 6" ] || fail "apply with a blank CORE_PEER did not end changes: 6"
grep -Fq 'allow-transfer { none; };' "$OPTIONS" || fail "a blank CORE_PEER did not allow transfers to none"
[ "$(count systemctl)" -eq 2 ] || fail "a blank CORE_PEER did not restart named once"
[ "$(step apply)" = "changes: 0" ] && [ "$(count systemctl)" -eq 2 ] || fail "a rerun with a blank CORE_PEER changed something or restarted named"
reset "$ZONE"
printf '%s\n' 'CORE_ROLE=primary' > "$CORE_ENV"
[ "$(step apply | tail -n 1)" = "changes: 6" ] || fail "apply with CORE_PEER missing did not end changes: 6"
grep -Fq 'allow-transfer { none; };' "$OPTIONS" || fail "a missing CORE_PEER did not allow transfers to none"

# (8) A host without AppArmor (no profile file): no AppArmor line is written or reloaded, and the apply is the five changes it was before.
reset "$ZONE"
rm -f "$APP_PROFILE"
env_for 10.10.0.3
[ "$(step plan | tail -n 1)" = "changes: 5" ] || fail "a host without AppArmor did not plan changes: 5"
[ "$(step apply | tail -n 1)" = "changes: 5" ] || fail "a host without AppArmor did not apply changes: 5"
[ ! -e "$APP_LOCAL" ] && [ "$(count 'apparmor_parser')" -eq 0 ] || fail "a host without AppArmor touched AppArmor"

# (9) ST456: named-checkzone not installed yet (bind9-utils comes from 10-packages, after this step's plan): plan notes it, exits 0 and names the same six changes; apply still stops before any write.
# A host with bind9-utils has the real checker on the inherited PATH, so PATH gets a farm of every other tool there, not the real folders.
farm() { local d f n; mkdir -p "$T/farm"; for d in ${PATH//:/ }; do for f in "$d"/*; do n=${f##*/}; case " $* " in *" $n "*) continue ;; esac; if [ -x "$f" ] && [ ! -e "$T/farm/$n" ]; then ln -s "$f" "$T/farm/$n"; fi; done; done; }
farm named-checkzone named-checkconf
keep_path="$PATH"; export PATH="$T/bin:$T/farm"
reset "$ZONE"
env_for 10.10.0.3
mv "$T/bin/named-checkzone" "$T/bin/named-checkzone.off"
out="$(step plan)" || fail "plan with named-checkzone absent did not exit 0"
grep -Fxq 'note: named-checkzone is not installed yet; the zone is checked after 10-packages' <<< "$out" || fail "plan with named-checkzone absent did not print the note"
[ "$(tail -n 1 <<< "$out")" = "changes: 6" ] || fail "plan with named-checkzone absent did not end changes: 6"
[ ! -e "$OPTIONS" ] && [ ! -e "$LOCAL" ] || fail "plan with named-checkzone absent wrote a file"
if step apply > /dev/null 2> "$T/err"; then fail "apply passed with named-checkzone absent"; fi
grep -Fq 'error: named-checkzone is missing' "$T/err" || fail "apply with named-checkzone absent did not say it is missing"
[ ! -e "$OPTIONS" ] && [ ! -e "$LOCAL" ] && [ "$(count systemctl)" -eq 0 ] || fail "apply with named-checkzone absent wrote a file or restarted named"
mv "$T/bin/named-checkzone.off" "$T/bin/named-checkzone"
export PATH="$keep_path"

echo "ok: core-bind.test"
