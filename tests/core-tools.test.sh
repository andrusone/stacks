#!/usr/bin/env bash
# CORE-FR-09 (ST462): stacks/core/tools/check-core.sh, run healthy and then broken in turn, with stubs for dig, chronyc, systemctl, ss, sudo and ufw under a temp folder and a temp core.conf (CORE_CONF).
# shellcheck disable=SC2016 # the stub bodies are written to files and expand there
set -euo pipefail

TOOL="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)/stacks/core/tools/check-core.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: the tools are stubs and the chrony file is in the temp folder.
export STUB_DIR="$T" CORE_CONF="$T/core.conf"
mkdir -p "$T/bin" "$T/empty"

# dig: the answer depends on the query, from files in $STUB_DIR.
cat > "$T/bin/dig" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *"-p 5353"*) cat "$STUB_DIR/dig_bind" ;;
  *cloudflare.com*) cat "$STUB_DIR/dig_signed" ;;
  *dnssec-failed.org*) cat "$STUB_DIR/dig_broken" ;;
  *example.com*) cat "$STUB_DIR/dig_public" ;;
  *SOA*) cat "$STUB_DIR/dig_soa" ;;
esac
STUB
# chronyc: tracking and sources print $STUB_DIR/chrony_tracking and chrony_sources.
cat > "$T/bin/chronyc" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  tracking) cat "$STUB_DIR/chrony_tracking" ;;
  sources) cat "$STUB_DIR/chrony_sources" ;;
esac
STUB
# systemctl: is-enabled and is-active read $STUB_DIR/enabled and $STUB_DIR/active.
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  is-enabled) grep -Fxq "$3" "$STUB_DIR/enabled" ;;
  is-active) grep -Fxq "$3" "$STUB_DIR/active" ;;
  *) exit 1 ;;
esac
STUB
# ss: prints $STUB_DIR/ss_out for every call.
printf '%s\n' '#!/usr/bin/env bash' 'cat "$STUB_DIR/ss_out"' > "$T/bin/ss"
# sudo runs its command as is; ufw prints $STUB_DIR/ufw_status, as ufw status does.
printf '%s\n' '#!/usr/bin/env bash' '"$@"' > "$T/bin/sudo"
printf '%s\n' '#!/usr/bin/env bash' 'cat "$STUB_DIR/ufw_status"' > "$T/bin/ufw"
chmod +x "$T"/bin/*; export PATH="$T/bin:$PATH"

# healthy: every answer is the one a working node gives. Each case below breaks one thing.
healthy() {
  rm -f "$T"/active "$T"/enabled "$T"/dig_* "$T"/chrony_* "$T"/ss_out "$T"/ufw_status "$CORE_CONF"
  printf '%s\n' named unbound chrony > "$T/active"
  printf '%s\n' core-zone-sync.timer > "$T/enabled"
  printf '%s\n' ';; flags: qr aa rd ra; QUERY: 1' > "$T/dig_bind"
  printf '%s\n' 'ns1.core.andrusonline.com.' > "$T/dig_soa"
  printf '%s\n' '93.184.216.34' > "$T/dig_public"
  printf '%s\n' ';; flags: qr rd ra ad; QUERY: 1' > "$T/dig_signed"
  printf '%s\n' ';; ->>HEADER<<- opcode: QUERY, status: SERVFAIL, id: 1' > "$T/dig_broken"
  printf '%s\n' 'Leap status     : Normal' > "$T/chrony_tracking"
  printf '%s\n' '^* ntp1.example.net    2   6   377   12   -1ms[-1ms] +/-   10ms' > "$T/chrony_sources"
  printf '%s\n' 'allow 10.10.0.0/24' > "$CORE_CONF"
  printf '%s\n' 'LISTEN 0 4096 127.0.0.1:5353 0.0.0.0:* users:(("named",pid=1,fd=5))' 'LISTEN 0 4096 127.0.0.1:53 0.0.0.0:* users:(("unbound",pid=2,fd=4))' 'UNCONN 0 0 0.0.0.0:123 0.0.0.0:*' > "$T/ss_out"
  printf '%s\n' 'Status: active' '53/tcp ALLOW IN 10.10.0.0/24' '53/udp ALLOW IN 10.10.0.0/24' '123/udp ALLOW IN 10.10.0.0/24' > "$T/ufw_status"
}
# run: rc is the exit status and out is what the tool printed. count <prefix>: how many lines of out start with it.
run() { rc=0; out="$(bash "$TOOL" 2>&1)" || rc=$?; }
count() { printf '%s\n' "$out" | grep -c "^$1" || true; }
# expect_fail <FAIL text>: exit 1, exactly that one FAIL line, 14 ok lines, and core: NOT OK.
expect_fail() {
  [ "$rc" -eq 1 ] || fail "$1: exit $rc, expected 1"
  [ "$(count FAIL)" -eq 1 ] || fail "$1: expected one FAIL line"
  printf '%s\n' "$out" | grep -Fxq "FAIL  $1" || fail "$1: no 'FAIL  $1' line"
  [ "$(count ok)" -eq 14 ] || fail "$1: expected 14 ok lines, got $(count ok)"
  printf '%s\n' "$out" | grep -Fxq 'core: NOT OK' || fail "$1: no 'core: NOT OK' line"
}

# (1) healthy: 15 ok lines, core: ok, exit 0. The script has 15 checks; the owner's "13" in ST462 was a miscount.
healthy; run
[ "$rc" -eq 0 ] || fail "healthy: exit $rc"
[ "$(count ok)" -eq 15 ] || fail "healthy: $(count ok) ok lines, expected 15"
[ "$(count FAIL)" -eq 0 ] || fail "healthy: has a FAIL line"
printf '%s\n' "$out" | grep -Fxq 'core: ok' || fail "healthy: no 'core: ok' line"

# (2) each failing family in turn: exactly its FAIL line.
healthy; printf '%s\n' unbound chrony > "$T/active"; run
expect_fail "named is active"
healthy; printf '%s\n' 'LISTEN 0 4096 127.0.0.1:53 0.0.0.0:* users:(("named",pid=1,fd=5))' 'UNCONN 0 0 0.0.0.0:123 0.0.0.0:*' > "$T/ss_out"; run
expect_fail "BIND does not listen on port 53"
healthy; printf '%s\n' ';; flags: qr rd ra; QUERY: 1' > "$T/dig_signed"; run
expect_fail "Unbound validates DNSSEC: a signed name sets ad"
healthy; printf '%s\n' ';; flags: qr rd ra; ANSWER: 1' > "$T/dig_broken"; run
expect_fail "Unbound rejects a broken DNSSEC name (SERVFAIL)"
healthy; printf '%s\n' 'Leap status     : Not synchronised' > "$T/chrony_tracking"; run
expect_fail "chrony is synchronised (Leap status Normal)"
healthy; printf '%s\n' '^? ntp1.example.net    0   6     0    -     +0ns[   +0ns] +/-   10ms' > "$T/chrony_sources"; run
expect_fail "chrony has a selected upstream source"

# (3) the other checks, each on its own: the timer, BIND's authority, the LAN allow, 123/udp and ufw.
healthy; : > "$T/enabled"; run
expect_fail "core-zone-sync.timer is enabled"
healthy; printf '%s\n' ';; flags: qr rd ra; QUERY: 1' > "$T/dig_bind"; run
expect_fail "BIND answers the zone SOA directly on 127.0.0.1:5353, authoritative (aa)"
healthy; printf '%s\n' '# no allow line' > "$CORE_CONF"; run
expect_fail "chrony allows the LAN"
healthy; printf '%s\n' 'LISTEN 0 4096 127.0.0.1:5353 0.0.0.0:*' 'LISTEN 0 4096 127.0.0.1:53 0.0.0.0:*' > "$T/ss_out"; run
expect_fail "chrony listens on 123/udp"
healthy; printf '%s\n' 'Status: active' '123/udp ALLOW IN 10.10.0.0/24' > "$T/ufw_status"; run
expect_fail "ufw allows 53 and 123 from the LAN"

# (4) no dig: one install line, exit 1. PATH has no dig here, so the script must find none.
rc=0; out="$(PATH="$T/empty" "$BASH" "$TOOL" 2>&1)" || rc=$?
[ "$rc" -eq 1 ] || fail "no dig: exit $rc, expected 1"
printf '%s\n' "$out" | grep -Fxq 'FAIL  dig is missing: sudo apt-get install -y bind9-dnsutils' || fail "no dig: no install line"
[ "$(count ok)" -eq 0 ] || fail "no dig: printed ok lines"

echo "ok: core-tools.test"
