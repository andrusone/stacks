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

# unbound-checkconf: fails when $STUB_DIR/checkconf_fail exists; logs the file it was given.
cat > "$T/bin/unbound-checkconf" <<'STUB'
#!/usr/bin/env bash
echo "unbound-checkconf $*" >> "$STUB_DIR/calls"
if [ -f "$STUB_DIR/checkconf_fail" ]; then echo "$1: stub error: bad option" >&2; exit 1; fi
# Like the real checker: a stub-addr on localhost is only used when do-not-query-localhost is no (ST444).
if grep -q 'stub-addr: 127.0.0.1' "$1" && ! grep -Fxq '	do-not-query-localhost: no' "$1"; then
  echo "$1: warning: stub-addr: '127.0.0.1@5353' is specified for stub-zone, but do-not-query-localhost: yes means that the address will not be used for lookups." >&2
fi
echo "$1: no errors"
STUB
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_DIR/calls"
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
chmod +x "$T/bin/unbound-checkconf" "$T/bin/systemctl" "$T/bin/ip" "$T/bin/rootcmd"
export PATH="$T/bin:$PATH"

ZONE=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2')

step() { bash "$STEP" "$@"; }
# env_for <lan> [addr]: the env file, with CORE_ADDR only when given.
env_for() {
  printf 'CORE_LAN=%s\n' "$1" > "$CORE_ENV"
  if [ -n "${2:-}" ]; then printf 'CORE_ADDR=%s\n' "$2" >> "$CORE_ENV"; fi
}
reset() { rm -rf "$T/root"; rm -f "$T/checkconf_fail" "$T/ip_fail"; : > "$T/calls"; mkdir -p "$(dirname "$ZONE_COPY")"; printf '%s\n' "$ZONE" > "$ZONE_COPY"; }
count() { grep -c "^$1" "$T/calls" || true; }

# (1) The step is small, shellcheck-clean and rejects a bad or missing argument.
[ -x "$STEP" ] || fail "30-unbound is not executable"
[ "$(wc -l < "$STEP")" -le 120 ] || fail "30-unbound is over 120 lines"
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
grep -Fxq '	auto-trust-anchor-file: "/var/lib/unbound/root.key"' "$CONF" || fail "DNSSEC trust anchor is missing"
grep -Fxq '	private-domain: "core.andrusonline.com"' "$CONF" || fail "private-domain is not the zone"
grep -Fxq '	name: "core.andrusonline.com"' "$CONF" || fail "stub-zone does not name the zone"
grep -Fxq '	stub-addr: 127.0.0.1@5353' "$CONF" || fail "stub-zone does not point at BIND on 5353"
grep -q '^unbound-checkconf ' "$T/calls" || fail "the config was not checked"
grep -Fxq 'root systemctl enable unbound' "$T/calls" || fail "unbound was not enabled through CORE_SUDO"
grep -Fxq 'root systemctl restart unbound' "$T/calls" || fail "unbound was not restarted through CORE_SUDO"

# (3) A rerun and the plan after it end changes: 0 and do not restart unbound again.
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ "$(count systemctl)" -eq 3 ] || fail "rerun stopped or restarted unbound"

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

echo "ok: core-unbound.test"
