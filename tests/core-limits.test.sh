#!/usr/bin/env bash
# CORE-FR-13 (ST550): install step 02-limits prints one blocked: line per limit it can test (DNS never this node, the gateway answers one ping) and one note: line per limit no step can test. resolvectl, ip and ping are stubs on PATH; nothing real is touched.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/02-limits"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

[ -f "$STEP" ] || fail "no install.d/02-limits in stacks/core"

# Stubs: resolvectl prints $STUB_RESOLVECTL (or fails with $STUB_RESOLVECTL_RC); ip answers addr and route from $STUB_ADDR and $STUB_ROUTE; ping logs its arguments and exits $STUB_PING_RC.
mkdir -p "$T/bin"
cat > "$T/bin/resolvectl" <<'STUB'
#!/usr/bin/env bash
[ "${STUB_RESOLVECTL_RC:-0}" -eq 0 ] || exit "$STUB_RESOLVECTL_RC"
printf '%s\n' "$STUB_RESOLVECTL"
STUB
cat > "$T/bin/ip" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *addr*) printf '%s\n' "$STUB_ADDR" ;;
  *route*) printf '%s\n' "$STUB_ROUTE" ;;
esac
STUB
cat > "$T/bin/ping" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_PING_LOG"
exit "${STUB_PING_RC:-0}"
STUB
chmod +x "$T/bin/resolvectl" "$T/bin/ip" "$T/bin/ping"

export PATH="$T/bin:$PATH"
export STUB_PING_LOG="$T/ping.log"
export CORE_RESOLV_CONF="$T/resolv.conf"

# defaults: a good node. Its own address 10.10.20.5, DNS 1.1.1.1 and 9.9.9.9, gateway 10.10.20.1 answers.
defaults() {
  STUB_ADDR=$'2: eth0    inet 10.10.20.5/24 brd 10.10.20.255 scope global eth0\n1: lo    inet 127.0.0.1/8 scope host lo'
  STUB_ROUTE='default via 10.10.20.1 dev eth0 proto dhcp'
  STUB_RESOLVECTL=$'Global:\nLink 2 (eth0): 1.1.1.1 9.9.9.9'
  STUB_RESOLVECTL_RC=0
  STUB_PING_RC=0
  printf 'nameserver 1.1.1.1\nnameserver 9.9.9.9\n' > "$CORE_RESOLV_CONF"
  : > "$STUB_PING_LOG"
  export STUB_ADDR STUB_ROUTE STUB_RESOLVECTL STUB_RESOLVECTL_RC STUB_PING_RC
}

# run <plan|apply>: the step's output in OUT, its exit status in RC.
run() {
  RC=0
  OUT="$(bash "$STEP" "$1" 2>&1)" || RC=$?
}

NOTE_SVR="note: /svr must be a local disk, never a NAS LUN: no step checks this (docs/RUNBOOK-core.md section 1)"
NOTE_ZONE="note: CORE_ZONE_URL must carry no key or token: no step checks this (example.env; docs/RUNBOOK-core.md section 3)"
DNS_LINE="blocked: DNS server 10.10.20.5 is this node's own address; core must not need DNS to start, so set the node's DNS servers to 1.1.1.1 and 9.9.9.9 (docs/RUNBOOK-core.md section 1)"
GW_LINE="blocked: default gateway 10.10.20.1 does not answer one ping; the switch port's Native Network must not be the service VLAN, set it to the default (1) (docs/RUNBOOK-core.md section 1)"
ROUTE_LINE="blocked: no default gateway in ip -4 route; the switch port's Native Network must not be the service VLAN, set it to the default (1) (docs/RUNBOOK-core.md section 1)"

# expect_clean: plan and apply exit 0 and print no blocked: line, only the two notes.
expect_clean() {
  local mode
  for mode in plan apply; do
    run "$mode"
    [ "$RC" -eq 0 ] || fail "$mode exited $RC, want 0: $OUT"
    [ "$OUT" = "$(printf '%s\n%s' "$NOTE_SVR" "$NOTE_ZONE")" ] || fail "$mode: want only the two notes: $OUT"
  done
}

# expect_blocked <count> <exact line>...: plan and apply exit 1, print exactly <count> blocked: lines including each given line, and still print the two notes.
expect_blocked() {
  local count="$1" mode line
  shift
  for mode in plan apply; do
    run "$mode"
    [ "$RC" -eq 1 ] || fail "$mode exited $RC, want 1: $OUT"
    [ "$(grep -c '^blocked: ' <<< "$OUT")" -eq "$count" ] || fail "$mode: want $count blocked lines: $OUT"
    for line in "$@"; do
      grep -qxF -- "$line" <<< "$OUT" || fail "$mode: want '$line': $OUT"
    done
    grep -qxF -- "$NOTE_SVR" <<< "$OUT" || fail "$mode: the /svr note is missing: $OUT"
    grep -qxF -- "$NOTE_ZONE" <<< "$OUT" || fail "$mode: the CORE_ZONE_URL note is missing: $OUT"
  done
}

# (0) a bad mode is refused.
defaults
RC=0
OUT="$(bash "$STEP" bogus 2>&1)" || RC=$?
[ "$RC" -eq 1 ] || fail "bogus mode exited $RC, want 1"

# (1) a good node: DNS is not this node, and the gateway answers; the gateway is the one pinged.
defaults
expect_clean
grep -q -- '10.10.20.1' "$STUB_PING_LOG" || fail "the gateway 10.10.20.1 was not pinged"

# (2) DNS from resolvectl names this node's own address.
defaults
STUB_RESOLVECTL=$'Global:\nLink 2 (eth0): 10.10.20.5 9.9.9.9'
export STUB_RESOLVECTL
expect_blocked 1 "$DNS_LINE"

# (3) resolvectl fails: DNS comes from the nameserver lines of resolv.conf, and one of them is this node.
defaults
STUB_RESOLVECTL_RC=1
export STUB_RESOLVECTL_RC
printf 'nameserver 10.10.20.5\nnameserver 9.9.9.9\n' > "$CORE_RESOLV_CONF"
expect_blocked 1 "$DNS_LINE"

# (4) the gateway does not answer one ping.
defaults
STUB_PING_RC=1
export STUB_PING_RC
expect_blocked 1 "$GW_LINE"

# (5) no default route, so no gateway to ping.
defaults
STUB_ROUTE=''
export STUB_ROUTE
expect_blocked 1 "$ROUTE_LINE"

# (6) both limits at once: each gets its own line.
defaults
STUB_RESOLVECTL=$'Global:\nLink 2 (eth0): 10.10.20.5'
STUB_PING_RC=1
export STUB_RESOLVECTL STUB_PING_RC
expect_blocked 2 "$DNS_LINE" "$GW_LINE"

echo "core-limits: ok"
