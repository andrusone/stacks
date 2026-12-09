#!/usr/bin/env bash
# CORE-FR-04 (ST399): the core stack's install step 30-unbound with stub unbound-checkconf, systemctl and ip, under a temp CORE_ROOT.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/30-unbound"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: CORE_ROOT points into the temp folder and root commands run as the stubs.
export STUB_DIR="$T" CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="$T/bin/rootcmd"
mkdir -p "$T/bin"
ZONE_FILE=db.core.andrusonline.com
ZONE_COPY="$T/root/svr/core/data/zone/$ZONE_FILE"
CONF="$T/root/etc/unbound/unbound.conf.d/core.conf"
PKG="$T/root/etc/unbound/unbound.conf.d/root-auto-trust-anchor-file.conf" # ST457: Ubuntu's file sets the anchor; reset puts it back

# unbound-checkconf: fails when $STUB_DIR/checkconf_fail exists; logs the file it was given (its last argument, as with -o options).
cat > "$T/bin/unbound-checkconf" <<'STUB'
#!/usr/bin/env bash
echo "unbound-checkconf $*" >> "$STUB_DIR/calls"
f="${*: -1}"
if [ -f "$STUB_DIR/checkconf_fail" ]; then echo "$f: stub error: bad option" >&2; exit 1; fi
# Like the real checker: a stub-addr on localhost is only used when do-not-query-localhost is no (ST444).
if grep -q 'stub-addr: 127.0.0.1' "$f" && ! grep -Fxq '	do-not-query-localhost: no' "$f"; then
  echo "$f: warning: stub-addr: '127.0.0.1@5353' is specified for stub-zone, but do-not-query-localhost: yes means that the address will not be used for lookups." >&2
fi
echo "$f: no errors"
STUB
# systemctl: a restart fails while $STUB_DIR/restart_fail exists (ST448). ST454: enabled and active are markers that enable and start set; a failed unit
# ($STUB_DIR/failed) or start_fail makes start fail, and reset-failed clears the failure (the start limit).
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_DIR/calls"
case "$*" in
  "is-enabled --quiet unbound") [ -e "$STUB_DIR/enabled" ] ;;
  "is-active --quiet unbound") [ -e "$STUB_DIR/active" ] ;;
  "enable unbound") touch "$STUB_DIR/enabled" ;;
  "reset-failed unbound") rm -f "$STUB_DIR/failed" ;;
  "stop unbound") rm -f "$STUB_DIR/active" ;;
  "start unbound") [ ! -e "$STUB_DIR/failed" ] && [ ! -e "$STUB_DIR/start_fail" ] && touch "$STUB_DIR/active" ;;
  "restart unbound") [ ! -e "$STUB_DIR/restart_fail" ] && touch "$STUB_DIR/active" ;;
esac
STUB
# ss (ST448): shows a rogue listener on [::1]:53 for the first $STUB_DIR/ss_held calls (none when the file is absent); counts its calls in ss_polls.
cat > "$T/bin/ss" <<'STUB'
#!/usr/bin/env bash
echo "ss $*" >> "$STUB_DIR/calls"
n=$(( $(cat "$STUB_DIR/ss_polls" 2> /dev/null || echo 0) + 1 ))
echo "$n" > "$STUB_DIR/ss_polls"
if [ "$n" -le "$(cat "$STUB_DIR/ss_held" 2> /dev/null || echo 0)" ]; then
  echo 'tcp LISTEN 0 4096 [::1]:53 [::]:* users:(("rogue",pid=4242,fd=5))'
fi
STUB
# journalctl (ST448): one fixed line, so the test can see the journal tail is printed.
cat > "$T/bin/journalctl" <<'STUB'
#!/usr/bin/env bash
echo "journalctl $*" >> "$STUB_DIR/calls"
echo "journal: unbound stub line"
STUB
# ip: prints the route to 1.1.1.1 through 10.10.0.2 unless $STUB_DIR/ip_fail exists.
cat > "$T/bin/ip" <<'STUB'
#!/usr/bin/env bash
echo "ip $*" >> "$STUB_DIR/calls"
if [ -f "$STUB_DIR/ip_fail" ]; then exit 1; fi
echo "1.1.1.1 via 10.10.0.1 dev eth0 src 10.10.0.2 uid 0"
STUB
cat > "$T/bin/rootcmd" <<'STUB'
#!/usr/bin/env bash
echo "root $*" >> "$STUB_DIR/calls"
exec "$@"
STUB
chmod +x "$T/bin/unbound-checkconf" "$T/bin/systemctl" "$T/bin/ip" "$T/bin/rootcmd" "$T/bin/ss" "$T/bin/journalctl"
export PATH="$T/bin:$PATH"
export CORE_WAIT=0 # ST448: the port-53 poll sleeps this long between tries; no real waiting in tests

ZONE=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2')

step() { bash "$STEP" "$@"; }
# env_for <lan> [addr]: the env file, with CORE_ADDR only when given.
env_for() {
  printf 'CORE_LAN=%s\n' "$1" > "$CORE_ENV"
  if [ -n "${2:-}" ]; then printf 'CORE_ADDR=%s\n' "$2" >> "$CORE_ENV"; fi
}
reset() { rm -rf "$T/root"; rm -f "$T/checkconf_fail" "$T/ip_fail" "$T/restart_fail" "$T/start_fail" "$T/ss_held" "$T/ss_polls" "$T/enabled" "$T/active" "$T/failed"; : > "$T/calls"; mkdir -p "$(dirname "$ZONE_COPY")"; printf '%s\n' "$ZONE" > "$ZONE_COPY"; mkdir -p "$(dirname "$PKG")"; printf 'server:\n\tauto-trust-anchor-file: "/var/lib/unbound/root.key"\n' > "$PKG"; }
count() { grep -c "^$1" "$T/calls" || true; }

# (1) The step is small, shellcheck-clean and rejects a bad or missing argument.
[ -x "$STEP" ] || fail "30-unbound is not executable"
[ "$(wc -l < "$STEP")" -le 120 ] || fail "30-unbound is over 120 lines (CORE-NFR-01; ST457 trimmed it to fit)"
shellcheck "$STEP" || fail "shellcheck on 30-unbound"
if step bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if step > /dev/null 2>&1; then fail "accepted no argument"; fi

# (2) Fresh: plan names a write and a restart and writes nothing; apply writes the expected lines and restarts unbound.
reset
env_for 10.10.0.0/16 10.10.0.2
[ "$(step plan)" = "$(printf '%s\n' 'would: stop unbound' 'would: write /etc/unbound/unbound.conf.d/core.conf' 'would: restart unbound' 'changes: 3')" ] \
  || fail "plan on a fresh machine did not name a stop, a write and a restart"
[ ! -e "$CONF" ] || fail "plan wrote the config"
[ "$(count systemctl)" -eq 0 ] || fail "plan restarted unbound"
[ "$(step apply)" = "$(printf '%s\n' 'done: stop unbound' 'done: write /etc/unbound/unbound.conf.d/core.conf' 'done: restart unbound' 'changes: 3')" ] \
  || fail "apply on a fresh machine did not print a stop, a write and a restart with changes: 3"
grep -Fxq '	do-ip6: no' "$CONF" || fail "IPv6 is not off for unbound"
grep -Fxq '	do-not-query-localhost: no' "$CONF" || fail "do-not-query-localhost is not no, so the stub on 127.0.0.1 is never queried"
grep -q '::1' "$CONF" && fail "the config still names ::1"
# The package's default instance is stopped before the config is copied into place.
stop_at="$(grep -nFx 'root systemctl stop unbound' "$T/calls" | head -n 1 | cut -d: -f1)"
copy_at="$(grep -nF 'root cp ' "$T/calls" | head -n 1 | cut -d: -f1)"
[ -n "$stop_at" ] && [ -n "$copy_at" ] && [ "$stop_at" -lt "$copy_at" ] || fail "unbound was not stopped before the config was written"
grep -Fxq '	interface: 127.0.0.1' "$CONF" || fail "no interface 127.0.0.1"
grep -Fxq '	interface: 10.10.0.2' "$CONF" || fail "no interface for the node address"
grep -Fxq '	port: 53' "$CONF" || fail "port is not 53"
grep -Fxq '	access-control: 10.10.0.0/16 allow' "$CONF" || fail "CORE_LAN is not allowed"
grep -Fxq '	access-control: 127.0.0.0/8 allow' "$CONF" || fail "loopback is not allowed"
grep -Fxq '	access-control: 0.0.0.0/0 refuse' "$CONF" || fail "the rest is not refused"
grep -q 'auto-trust-anchor-file' "$CONF" && fail "core.conf sets the anchor the package's file already sets (ST457)"
grep -Fxq '	private-domain: "core.andrusonline.com"' "$CONF" || fail "private-domain is not the zone"
grep -Fxq '	name: "core.andrusonline.com"' "$CONF" || fail "stub-zone does not name the zone"
grep -Fxq '	stub-addr: 127.0.0.1@5353' "$CONF" || fail "stub-zone does not point at BIND on 5353"
grep -q '^unbound-checkconf ' "$T/calls" || fail "the config was not checked"
grep -Fxq 'root systemctl enable unbound' "$T/calls" || fail "unbound was not enabled through CORE_SUDO"
grep -Fxq 'root systemctl restart unbound' "$T/calls" || fail "unbound was not restarted through CORE_SUDO"

# (3) A rerun and the plan after it end changes: 0, do not stop or restart unbound, and make no ss call (ST448: no wait either).
[ "$(count ss)" -eq 1 ] || fail "a free port 53 on a fresh apply was not checked exactly once"
: > "$T/calls"
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
grep -Eq 'systemctl (stop|enable|start|restart) ' "$T/calls" && fail "rerun stopped, enabled, started or restarted unbound"
[ "$(count ss)" -eq 0 ] || fail "rerun checked port 53"

# (4) With no CORE_ADDR the node address is the source of the route to 1.1.1.1.
reset
env_for 10.10.0.0/16
[ "$(step apply)" = "$(printf '%s\n' 'done: stop unbound' 'done: write /etc/unbound/unbound.conf.d/core.conf' 'done: restart unbound' 'changes: 3')" ] \
  || fail "apply without CORE_ADDR did not write the config"
grep -Fxq '	interface: 10.10.0.2' "$CONF" || fail "the node address was not read from the route"
grep -q '^ip -4 route get 1.1.1.1' "$T/calls" || fail "the route was not asked for"

# (5) No node address at all is one line, and nothing is written.
reset
env_for 10.10.0.0/16
touch "$T/ip_fail"
if step apply > /dev/null 2> "$T/err"; then fail "apply passed with no node address"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "missing node address did not print exactly one line"
[ ! -e "$CONF" ] || fail "missing node address wrote the config"

# (6) A CORE_LAN that is not an IPv4 CIDR is refused with one line, and nothing runs.
for bad in 10.10.0.0 10.10.0.0/33 fd00::/64 10.10.0/16 999.0.0.0/8 256.1.1.1/24 ''; do
  reset
  if [ -n "$bad" ]; then env_for "$bad" 10.10.0.2; else printf 'CORE_ADDR=10.10.0.2\n' > "$CORE_ENV"; fi
  if step apply > /dev/null 2> "$T/err"; then fail "apply passed with CORE_LAN '$bad'"; fi
  [ "$(wc -l < "$T/err")" -eq 1 ] || fail "CORE_LAN '$bad' did not print exactly one line"
  [ ! -e "$CONF" ] || fail "CORE_LAN '$bad' wrote the config"
  [ ! -s "$T/calls" ] || fail "CORE_LAN '$bad' ran a command"
done

# (7) A config that fails unbound-checkconf is an error: nothing is written and unbound is not restarted.
reset
env_for 10.10.0.0/16 10.10.0.2
touch "$T/checkconf_fail"
if step apply > /dev/null 2> "$T/err"; then fail "apply passed when unbound-checkconf failed"; fi
grep -Fq 'bad option' "$T/err" || fail "the checker's line did not come through"
[ ! -e "$CONF" ] || fail "a config that failed the check was written"
[ "$(count systemctl)" -eq 0 ] || fail "a config that failed the check restarted unbound"

# (8) A changed CORE_LAN rewrites the file and restarts unbound, and nothing else.
reset
env_for 10.10.0.0/16 10.10.0.2
step apply > /dev/null
env_for 10.20.0.0/16 10.10.0.2
[ "$(step apply)" = "$(printf '%s\n' 'done: stop unbound' 'done: write /etc/unbound/unbound.conf.d/core.conf' 'done: restart unbound' 'changes: 3')" ] \
  || fail "a changed CORE_LAN did not stop, rewrite and restart"
grep -Fxq '	access-control: 10.20.0.0/16 allow' "$CONF" || fail "the new CORE_LAN is not in the config"

# (8c) ST458: the node address changed (CORE_ADDR now 10.10.0.9, core.conf still says 10.10.0.2): plan names the rewrite and changes nothing; apply rewrites it.
reset
env_for 10.10.0.0/16 10.10.0.2
step apply > /dev/null
env_for 10.10.0.0/16 10.10.0.9
[ "$(step plan)" = "$(printf '%s\n' 'would: stop unbound' 'would: write /etc/unbound/unbound.conf.d/core.conf' 'would: restart unbound' 'changes: 3')" ] \
  || fail "plan after the node address changed did not name the rewrite of core.conf"
grep -Fxq '	interface: 10.10.0.2' "$CONF" || fail "plan rewrote core.conf"
[ "$(step apply | tail -n 1)" = "changes: 3" ] || fail "apply after the node address changed did not rewrite core.conf"
grep -Fxq '	interface: 10.10.0.9' "$CONF" || fail "the new node address is not in core.conf"

# (8b) ST444: the checker warns about the localhost stub only when the line is absent, so apply prints no such warning.
reset
env_for 10.10.0.0/16 10.10.0.2
step apply > /dev/null 2> "$T/err" || fail "apply failed"
grep -q 'do-not-query-localhost' "$T/err" && fail "apply printed the do-not-query-localhost warning"
sed '/do-not-query-localhost/d' "$CONF" > "$T/no-line.conf"
"$T/bin/unbound-checkconf" "$T/no-line.conf" 2> "$T/err" > /dev/null
grep -q 'do-not-query-localhost' "$T/err" || fail "the checker stub does not warn when the line is absent (test is not a real check)"

# (9) A missing zone copy is one line and nothing is written.
reset
env_for 10.10.0.0/16 10.10.0.2
rm -f "$ZONE_COPY"
if step apply > /dev/null 2> "$T/err"; then fail "apply passed with no zone copy"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "missing zone copy did not print exactly one line"
[ ! -e "$CONF" ] || fail "missing zone copy wrote the config"

# (10a) ST448: a rogue listener on ::1 port 53 for 3 polls, then free: the wait adds no output, the step restarts and counts 3.
reset
env_for 10.10.0.0/16 10.10.0.2
echo 3 > "$T/ss_held"
[ "$(step apply 2> "$T/err")" = "$(printf '%s\n' 'done: stop unbound' 'done: write /etc/unbound/unbound.conf.d/core.conf' 'done: restart unbound' 'changes: 3')" ] \
  || fail "apply that waited out a rogue listener did not print the usual lines with changes: 3"
[ ! -s "$T/err" ] || fail "the wait printed to stderr"
[ "$(count ss)" -eq 4 ] || fail "the wait did not poll until port 53 was free (4 polls for 3 held)"
[ "$(count 'systemctl restart')" -eq 1 ] || fail "the restart did not follow the free port"

# (10b) ST448: held for every poll: exit 1, the holder is named, nothing is restarted, and the config is not written, so a rerun tries again.
reset
env_for 10.10.0.0/16 10.10.0.2
echo 99 > "$T/ss_held"
if step apply > /dev/null 2> "$T/err"; then fail "apply passed with port 53 held on every poll"; fi
grep -Fq 'error: port 53 is held by: tcp LISTEN 0 4096 [::1]:53' "$T/err" || fail "the error does not name the holder"
grep -Fq 'rogue' "$T/err" || fail "the error does not name the process holding port 53"
[ "$(count ss)" -eq 10 ] || fail "the wait did not poll 10 times"
[ "$(count 'systemctl restart')" -eq 0 ] || fail "unbound was restarted while port 53 was held"
[ ! -e "$CONF" ] || fail "a held port 53 left the config written, so a rerun would see changes: 0"
rm -f "$T/ss_held"
[ "$(step apply)" = "$(printf '%s\n' 'done: stop unbound' 'done: write /etc/unbound/unbound.conf.d/core.conf' 'done: restart unbound' 'changes: 3')" ] \
  || fail "a rerun after port 53 was freed did not apply"

# (10c) ST448: a failing restart prints unbound's diagnostics, each line prefixed unbound:, and the journal tail, then exits 1.
reset
env_for 10.10.0.0/16 10.10.0.2
touch "$T/restart_fail"
if step apply > /dev/null 2> "$T/err"; then fail "apply passed when the restart failed"; fi
grep -Fq 'unbound: /' "$T/err" || fail "the checker's view of the config was not printed"
grep -Fq 'unbound: journal: unbound stub line' "$T/err" || fail "the journal tail was not printed"
grep -Fq 'error: 30-unbound failed: unbound did not start' "$T/err" || fail "the failed start was not named"
if grep -qv '^unbound: \|^error: 30-unbound failed' "$T/err"; then fail "a diagnostic line lacks the unbound: prefix"; fi

# (11) ST454: the file is right and unbound is off (disabled and inactive): plan says both, apply enables and starts it, two changes.
reset
env_for 10.10.0.0/16 10.10.0.2
step apply > /dev/null
rm -f "$T/enabled" "$T/active"
: > "$T/calls"
[ "$(step plan)" = "$(printf '%s\n' 'would: enable unbound' 'would: start unbound' 'changes: 2')" ] || fail "plan with the file right and unbound off is wrong"
grep -Eq 'systemctl (reset-failed|stop|enable|start|restart) ' "$T/calls" && fail "plan changed the unbound service"
[ "$(step apply)" = "$(printf '%s\n' 'done: enable unbound' 'done: start unbound' 'changes: 2')" ] || fail "apply with the file right and unbound off is wrong"

# (12) ST454: the file is right, unbound is enabled, and its unit failed (start limit hit): apply resets the failure before the start, one change.
reset
env_for 10.10.0.0/16 10.10.0.2
step apply > /dev/null
rm -f "$T/active"
touch "$T/failed"
: > "$T/calls"
[ "$(step apply | tail -n 1)" = "changes: 1" ] || fail "a failed unit with the file right did not end changes: 1"
rf="$(grep -nFx 'systemctl reset-failed unbound' "$T/calls" | head -n 1 | cut -d: -f1)"
st="$(grep -nFx 'systemctl start unbound' "$T/calls" | head -n 1 | cut -d: -f1)"
[ -n "$rf" ] && [ -n "$st" ] && [ "$rf" -lt "$st" ] || fail "a failed unit was not reset before the start"

# (13) ST454: the file is right and the service is on: no change, and no enable, start, stop or restart, in apply or plan.
reset
env_for 10.10.0.0/16 10.10.0.2
step apply > /dev/null
: > "$T/calls"
[ "$(step apply | tail -n 1)" = "changes: 0" ] || fail "file right with unbound on did not end changes: 0"
[ "$(step plan | tail -n 1)" = "changes: 0" ] || fail "plan with the file right and unbound on did not end changes: 0"
grep -Eq 'systemctl (stop|enable|start|restart) ' "$T/calls" && fail "a file right with unbound on changed the service"

# (14) ST454: the file is right and unbound will not start: exit 1 with the ST448 diagnostics, and no done: line for the start.
reset
env_for 10.10.0.0/16 10.10.0.2
step apply > /dev/null
rm -f "$T/enabled" "$T/active"
touch "$T/start_fail"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed when unbound would not start on a right file"; fi
grep -Fq 'unbound: journal: unbound stub line' "$T/err" || fail "the journal tail was not printed for a failed start"
grep -Fq 'error: 30-unbound failed: unbound did not start' "$T/err" || fail "the failed start was not named"

# (15) ST457: with Ubuntu's file present (the reset default) core.conf sets no anchor. With that file renamed .disabled (the owner's stopgap on vpnx02)
# nothing sets one, so core.conf must; a rerun then ends changes: 0. A trust-anchor-file in any other unbound .conf file counts as an anchor too.
reset
env_for 10.10.0.0/16 10.10.0.2
step apply > /dev/null
grep -q 'auto-trust-anchor-file' "$CONF" && fail "the package file is present but core.conf sets the anchor"
mv "$PKG" "$PKG.disabled"
[ "$(step plan | tail -n 1)" = "changes: 3" ] || fail "renaming the package file did not plan a rewrite of core.conf"
[ "$(step apply | tail -n 1)" = "changes: 3" ] || fail "renaming the package file did not rewrite core.conf"
grep -Fxq '	auto-trust-anchor-file: "/var/lib/unbound/root.key"' "$CONF" || fail "with the package file disabled, core.conf sets no anchor"
[ "$(step apply | tail -n 1)" = "changes: 0" ] || fail "a rerun with the package file disabled did not end changes: 0"
printf 'server:\n\ttrust-anchor-file: "/var/lib/unbound/other.key"\n' > "$T/root/etc/unbound/unbound.conf.d/other.conf"
[ "$(step apply | tail -n 1)" = "changes: 3" ] || fail "a trust-anchor-file in another file did not rewrite core.conf"
grep -q 'auto-trust-anchor-file' "$CONF" && fail "core.conf sets the anchor while another file sets trust-anchor-file"

# (16) ST591: a secondary holds no zone copy, so plan and apply need none: the zone is CORE_ZONE_FILE without db., and no error line is printed.
reset
env_for 10.10.0.0/16 10.10.0.2
printf '%s\n' 'CORE_ROLE=secondary' >> "$CORE_ENV"
rm -f "$ZONE_COPY"
step plan > "$T/out" 2> "$T/err" || fail "secondary plan with no zone copy failed"
[ "$(cat "$T/out")" = "$(printf '%s\n' 'would: stop unbound' 'would: write /etc/unbound/unbound.conf.d/core.conf' 'would: restart unbound' 'changes: 3')" ] \
  || fail "secondary plan with no zone copy did not name the three changes"
[ ! -s "$T/err" ] || fail "secondary plan with no zone copy printed to stderr"
step apply > "$T/out" 2> "$T/err" || fail "secondary apply with no zone copy failed"
[ ! -s "$T/err" ] || fail "secondary apply with no zone copy printed to stderr"
[ "$(tail -n 1 "$T/out")" = "changes: 3" ] || fail "secondary apply with no zone copy did not end changes: 3"
[ ! -e "$ZONE_COPY" ] || fail "secondary apply wrote a zone copy"
grep -Fxq '	private-domain: "core.andrusonline.com"' "$CONF" || fail "a secondary's private-domain is not its zone from CORE_ZONE_FILE"
grep -Fxq '	name: "core.andrusonline.com"' "$CONF" || fail "a secondary's stub-zone does not name its zone"
grep -Fxq '	access-control: 0.0.0.0/0 refuse' "$CONF" || fail "a secondary's unbound does not refuse 0.0.0.0/0"

echo "ok: core-unbound.test"
