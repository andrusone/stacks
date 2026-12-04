#!/usr/bin/env bash
# CORE-FR-08 (ST402): the core stack's check.d steps, each run healthy and then broken in turn, with stubs for dpkg-query, systemctl, dig and named-checkzone under a temp CORE_ROOT.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
CHECK="$ROOT/stacks/core/check.d"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: CORE_ROOT points into the temp folder and the tools are stubs.
export STUB_DIR="$T" CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="" CORE_CHECK_WAIT=10
mkdir -p "$T/bin"
ZONE_FILE=db.core.andrusonline.com
ZONE_COPY="$T/root/svr/core/data/zone/$ZONE_FILE"

# dpkg-query: a package is installed when it is listed in $STUB_DIR/installed.
cat > "$T/bin/dpkg-query" <<'STUB'
#!/usr/bin/env bash
echo "dpkg-query $*" >> "$STUB_DIR/calls"
pkg="${!#}"
if [ -f "$STUB_DIR/installed" ] && grep -Fxq "$pkg" "$STUB_DIR/installed"; then
  echo "install ok installed"
else
  echo "dpkg-query: no packages found matching $pkg" >&2
  exit 1
fi
STUB
# systemctl: is-enabled and is-active read $STUB_DIR/enabled and $STUB_DIR/active.
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_DIR/calls"
case "$1" in
  is-enabled) grep -Fxq "$3" "$STUB_DIR/enabled" 2> /dev/null ;;
  is-active) grep -Fxq "$3" "$STUB_DIR/active" 2> /dev/null ;;
  *) echo "stub: unexpected systemctl $*" >&2; exit 1 ;;
esac
STUB
# dig: prints the answer in $STUB_DIR/dig_answer, nothing when that file is absent.
cat > "$T/bin/dig" <<'STUB'
#!/usr/bin/env bash
echo "dig $*" >> "$STUB_DIR/calls"
if [ -f "$STUB_DIR/dig_answer" ]; then cat "$STUB_DIR/dig_answer"; fi
STUB
# named-checkzone: passes unless the zone holds the word "broken".
cat > "$T/bin/named-checkzone" <<'STUB'
#!/usr/bin/env bash
echo "named-checkzone $*" >> "$STUB_DIR/calls"
if grep -q broken "$2"; then echo "zone $1: broken record in $2" >&2; exit 1; fi
echo "zone $1/IN: loaded serial 1 OK"
STUB
# ufw prints $STUB_DIR/ufw_status, as ufw status verbose would.
printf '%s\n' '#!/usr/bin/env bash' 'cat "$STUB_DIR/ufw_status"' > "$T/bin/ufw"
# chronyc (ST459) prints chrony_sources from poll chrony_ready_at + 1 on; sleep records its wait and returns at once.
cat > "$T/bin/chronyc" <<'STUB'
#!/usr/bin/env bash
n=$(($(cat "$STUB_DIR/chrony_polls" 2> /dev/null || echo 0) + 1)); echo "$n" > "$STUB_DIR/chrony_polls"
[ "$n" -gt "$(cat "$STUB_DIR/chrony_ready_at" 2> /dev/null || echo 0)" ] && cat "$STUB_DIR/chrony_sources"
STUB
printf '%s\n' '#!/usr/bin/env bash' 'echo "sleep $*" >> "$STUB_DIR/calls"' > "$T/bin/sleep"
chmod +x "$T/bin/dpkg-query" "$T/bin/systemctl" "$T/bin/dig" "$T/bin/named-checkzone" "$T/bin/ufw" "$T/bin/chronyc" "$T/bin/sleep"
export PATH="$T/bin:$PATH"

ZONE=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2')
BROKEN=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' 'broken IN A not-an-address')

# healthy: every subject is in place. Each case below breaks one thing.
healthy() {
  rm -rf "$T/root" "$T/installed" "$T/enabled" "$T/active" "$T/dig_answer" "$T/calls" "$CORE_ENV"
  : > "$T/calls"
  rm -f "$T/chrony_polls" "$T/chrony_ready_at"
  printf '%s\n' '^* ntp.example.net 2 6 377 12 +1ms[+1ms] +/- 5ms' > "$T/chrony_sources"
  printf '%s\n' bind9 bind9-utils unbound chrony > "$T/installed"
  printf '%s\n' named unbound chrony > "$T/enabled"
  printf '%s\n' named unbound chrony > "$T/active"
  printf '%s\n' 10.10.0.2 > "$T/dig_answer"
  for d in data logs config backup; do mkdir -p "$T/root/svr/core/$d"; done
  mkdir -p "$(dirname "$ZONE_COPY")"
  printf '%s\n' "$ZONE" > "$ZONE_COPY"
  printf 'CORE_ROLE=primary\n' > "$CORE_ENV"
  printf '%s\n' 'Status: active' 'Default: deny (incoming), allow (outgoing), disabled (routed)' > "$T/ufw_status"
}
# run <check file>: sets rc to the exit status and out to everything it printed.
run() { rc=0; out="$(bash "$CHECK/$1" 2>&1)" || rc=$?; }
# expect_fail <label> [text]: the last run exited 1 with exactly one line, and that line contains text when given.
expect_fail() {
  [ "$rc" -eq 1 ] || fail "$1: exit $rc, expected 1"
  [ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ] || fail "$1: did not print exactly one line"
  if [ -n "${2:-}" ]; then printf '%s\n' "$out" | grep -Fq -- "$2" || fail "$1: the line does not say '$2'"; fi
}

# (1) Each file is small, shellcheck-clean and executable.
for f in 10-packages 20-zone 30-units 35-address 40-answer 45-chrony 50-firewall; do
  p="$CHECK/$f"
  [ -x "$p" ] || fail "$f is not executable"
  [ "$(wc -l < "$p")" -le 60 ] || fail "$f is over 60 lines"
  shellcheck "$p" || fail "shellcheck on $f"
done

# (2) Healthy: each file prints nothing and exits 0.
for f in 10-packages 20-zone 30-units 35-address 40-answer 45-chrony 50-firewall; do
  healthy
  run "$f"
  [ "$rc" -eq 0 ] && [ -z "$out" ] || fail "$f on a healthy machine: rc $rc, output '$out'"
done

# (3) 10-packages: one line per missing package, exit 1.
healthy
printf '%s\n' bind9 bind9-utils unbound > "$T/installed"
run 10-packages
expect_fail "missing chrony" "not ok: chrony is not installed"
healthy
: > "$T/installed"
run 10-packages
[ "$rc" -eq 1 ] || fail "four missing packages: exit $rc, expected 1"
[ "$(printf '%s\n' "$out" | grep -c .)" -eq 4 ] || fail "four missing packages did not give four lines"

# (4) 20-zone: a copy that fails named-checkzone, a missing copy, and a missing env file are each one line and exit 1.
healthy
printf '%s\n' "$BROKEN" > "$ZONE_COPY"
run 20-zone
expect_fail "zone fails the check" "named-checkzone fails"
healthy
rm -f "$ZONE_COPY"
run 20-zone
expect_fail "zone copy missing" "no zone copy"
healthy
rm -f "$CORE_ENV"
run 20-zone
expect_fail "env file missing" "is missing"

# (5) 30-units: a unit not active and a unit not enabled, each one line and exit 1.
healthy
printf '%s\n' unbound chrony > "$T/active"
run 30-units
expect_fail "named not active" "not ok: named is not active"
healthy
printf '%s\n' named unbound > "$T/enabled"
run 30-units
expect_fail "chrony not enabled" "not ok: chrony is not enabled"
grep -q '^systemctl is-enabled --quiet named' "$T/calls" || fail "30-units did not ask systemctl about named"

# (6) 40-answer: a missing folder, a missing answer, a wrong answer, and a zone with no A record, each one line and exit 1.
healthy
rmdir "$T/root/svr/core/backup"
run 40-answer
expect_fail "backup folder missing" "not ok: /svr/core/backup is missing"
healthy
rm -f "$T/dig_answer"
run 40-answer
expect_fail "dig gives no answer" "did not return 10.10.0.2"
healthy
printf '%s\n' 10.99.0.1 > "$T/dig_answer"
run 40-answer
expect_fail "dig gives a wrong answer" "did not return 10.10.0.2"
healthy
printf '%s\n' '$ORIGIN core.andrusonline.com.' '@ IN NS ns1.core.andrusonline.com.' > "$ZONE_COPY"
run 40-answer
expect_fail "no A record" "no A record"
# A trailing comment after the A record must not hide it.
healthy
printf '%s\n' '$ORIGIN core.andrusonline.com.' '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2 ; the primary' > "$ZONE_COPY"
run 40-answer
[ "$rc" -eq 0 ] && [ -z "$out" ] || fail "A record with a trailing comment: rc $rc, output '$out'"
grep -Fxq 'dig +short @127.0.0.1 ns1.core.andrusonline.com.' "$T/calls" || fail "A record with a trailing comment: did not ask for ns1"
healthy
run 40-answer
grep -Fxq 'dig +short @127.0.0.1 ns1.core.andrusonline.com.' "$T/calls" || fail "40-answer did not ask 127.0.0.1 for the first A record's full name"

# (7) 40-answer on a closed core folder: the folder is mode 000 for this user, as /svr/core is for core on the host. rootcmd (standing in
# for sudo) opens it only while its command runs. The zone is there, so a read without root would say "no A record" for a correct zone.
healthy
chmod 000 "$T/root/svr/core/data"
printf '%s\n' '#!/usr/bin/env bash' 'chmod u+rwx "$STUB_DIR/root/svr/core/data" 2> /dev/null; "$@"; rc=$?; chmod 000 "$STUB_DIR/root/svr/core/data" 2> /dev/null; exit $rc' > "$T/bin/rootcmd"
chmod +x "$T/bin/rootcmd"
export CORE_SUDO="$T/bin/rootcmd"
run 40-answer
export CORE_SUDO=""
chmod u+rwx "$T/root/svr/core/data"
[ "$rc" -eq 0 ] && [ -z "$out" ] || fail "closed core folder, zone read through root: rc $rc, output '$out'"

# (8) 35-address (ST458): core.conf's node address must be this host's. ip (the route to 1.1.1.1) answers $STUB_DIR/host_addr.
printf '%s\n' 10.10.0.2 > "$T/host_addr"
cat > "$T/bin/ip" <<'STUB'
#!/usr/bin/env bash
echo "ip $*" >> "$STUB_DIR/calls"
echo "1.1.1.1 via 10.10.0.1 dev eth0 src $(cat "$STUB_DIR/host_addr")"
STUB
chmod +x "$T/bin/ip"
# core_conf <addr>: core.conf as 30-unbound writes it, with the loopback line and the node address.
core_conf() { mkdir -p "$T/root/etc/unbound/unbound.conf.d"; printf '%s\n' 'server:' '	interface: 127.0.0.1' "	interface: $1" > "$T/root/etc/unbound/unbound.conf.d/core.conf"; }
healthy
core_conf 10.10.0.2
run 35-address
[ "$rc" -eq 0 ] && [ -z "$out" ] || fail "core.conf with this host's address: rc $rc, output '$out'"
healthy
core_conf 10.10.0.9
run 35-address
expect_fail "core.conf with an old address" "not ok: unbound is configured for 10.10.0.9 but this host has 10.10.0.2: rerun --apply"
healthy
run 35-address
[ "$rc" -eq 0 ] && [ -z "$out" ] || fail "no core.conf yet: rc $rc, output '$out'"
# (11) 50-firewall (ST460): inactive ufw, or a default of allow, is one line and exit 1; a sudo that asks for a password is one note and passes.
healthy; printf '%s\n' 'Status: inactive' > "$T/ufw_status"; run 50-firewall
expect_fail "ufw inactive" "not ok: ufw is inactive"
healthy; printf '%s\n' 'Status: active' 'Default: allow (incoming), allow (outgoing)' > "$T/ufw_status"; run 50-firewall
expect_fail "default allow" "not ok: ufw default is not deny incoming"
printf '%s\n' '#!/usr/bin/env bash' 'echo "sudo: a password is required" >&2; exit 1' > "$T/bin/needpw"; chmod +x "$T/bin/needpw"
healthy; CORE_SUDO="$T/bin/needpw" run 50-firewall
[ "$rc" -eq 0 ] && [ "$out" = "note: ufw not checked, needs sudo" ] || fail "sudo asks for a password: rc $rc, output '$out'"

# (12) 45-chrony (ST459): a source on the third poll passes; none in the wait is one line and exit 1, after two 5-second waits.
healthy; printf '%s\n' 2 > "$T/chrony_ready_at"; run 45-chrony
[ "$rc" -eq 0 ] && [ -z "$out" ] && [ "$(cat "$T/chrony_polls")" -eq 3 ] || fail "source on the third poll: rc $rc, output '$out'"
healthy; printf '%s\n' 99 > "$T/chrony_ready_at"; run 45-chrony
expect_fail "no resolved source" "not ok: chrony has no resolved source: sudo systemctl restart chrony"
[ "$(grep -c '^sleep 5$' "$T/calls")" -eq 2 ] || fail "no resolved source: expected two 5-second waits"

echo "ok: core-check.test"
