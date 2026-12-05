#!/usr/bin/env bash
# MON-FR-07 (ST476): the reach note, with stub nc, ping and ip in a temp folder and a fixture config.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
R="$ROOT/stacks/monitor/tools/reach.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the network: PATH finds the stubs first.
export STUB_DIR="$T" PATH="$T/bin:$PATH"
mkdir -p "$T/bin"

# The stub nc and ping read marker files in STUB_DIR: "refuse" and "drop" each hold host:port (or host) lines.
cat > "$T/bin/nc" <<'STUB'
#!/usr/bin/env bash
echo "nc $*" >> "$STUB_DIR/calls"
target="${@: -2:1}:${@: -1}"
# Like the real netcat-openbsd: a refusal exits 1 at once with no text; a drop waits out the timeout first.
if grep -Fxq "$target" "$STUB_DIR/refuse" 2> /dev/null; then exit 1; fi
if grep -Fxq "$target" "$STUB_DIR/drop" 2> /dev/null; then sleep 1.5; exit 1; fi
exit 0
STUB
cat > "$T/bin/ping" <<'STUB'
#!/usr/bin/env bash
echo "ping $*" >> "$STUB_DIR/calls"
host="${@: -1}"
if grep -Fxq "$host" "$STUB_DIR/drop" 2> /dev/null; then exit 1; fi
exit 0
STUB
# A decoy interface comes first in the address list; the default route's source (10.10.30.104) must win.
cat > "$T/bin/ip" <<'STUB'
#!/usr/bin/env bash
if [ "$1 $2" = "-4 route" ]; then echo "1.1.1.1 via 10.10.30.1 dev eth0 src 10.10.30.104 uid 0"; exit 0; fi
echo "3: wlan0    inet 192.168.1.50/24 brd 192.168.1.255 scope global wlan0"
echo "2: eth0    inet 10.10.30.104/24 brd 10.10.30.255 scope global eth0"
STUB
chmod +x "$T/bin/nc" "$T/bin/ping" "$T/bin/ip"

# A fixture with each URL form: flow and block style, icmp, http with a port, https, tcp and a bare DNS address.
cat > "$T/config.yaml" <<'YAML'
suites:
  - name: fixture
    endpoints:
      - {name: gw ping, url: 'icmp://10.10.8.1', conditions: ['[CONNECTED] == true']}
      - {name: gw web, url: 'http://10.10.8.1:80/', client: {ignore-redirect: true}}
      - {name: nas tls, url: 'tcp://10.10.8.20:443', always-run: true}
      - name: dns
        url: '10.10.20.21'
        dns: {query-name: example.com, query-type: A}
      - name: tls web
        url: https://10.10.8.22/
YAML

step() { REACH_CONFIG="$T/config.yaml" bash "$R"; }
reset() { rm -f "$T/refuse" "$T/drop" "$T/calls"; }

# (1) The script is small and shellcheck-clean.
[ "$(wc -l < "$R")" -le 80 ] || fail "reach.sh is over 80 lines"
shellcheck "$R" || fail "shellcheck on reach.sh"

# (2) Everything reachable: one ok line each, the summary counts all five, and the exit is 0.
reset
out="$(step)" || fail "reach.sh exited non-zero with everything reachable"
grep -Fxq 'reach  10.10.8.1:icmp  ok' <<< "$out" || fail "icmp line missing"
grep -Fxq 'reach  10.10.8.1:80  ok' <<< "$out" || fail "http port line missing"
grep -Fxq 'reach  10.10.8.22:443  ok' <<< "$out" || fail "https default port line missing"
grep -Fxq 'reach  10.10.20.21:53  ok' <<< "$out" || fail "bare DNS address line missing"
[ "$(tail -n 1 <<< "$out")" = "5 of 5 targets reachable from this VM (10.10.30.104/24, subnet 10.10.30.0/24)" ] || fail "summary wrong: $(tail -n 1 <<< "$out")"

# (3) A drop reads as a timeout, a refusal as refused, and the summary counts the reachable ones; the exit stays 0.
reset
printf '%s\n' 10.10.8.20:443 10.10.20.21:53 10.10.8.1 > "$T/drop"
printf '%s\n' 10.10.8.1:80 > "$T/refuse"
out="$(step)" || fail "reach.sh exited non-zero with some unreachable"
grep -Fxq 'reach  10.10.8.1:80  refused' <<< "$out" || fail "refused line wrong"
grep -Fxq 'reach  10.10.8.20:443  unreachable from here (timeout)' <<< "$out" || fail "timeout line wrong"
grep -Fxq 'reach  10.10.8.1:icmp  unreachable from here (timeout)' <<< "$out" || fail "icmp timeout line wrong"
[ "$(tail -n 1 <<< "$out")" = "1 of 5 targets reachable from this VM (10.10.30.104/24, subnet 10.10.30.0/24)" ] || fail "summary wrong after drops: $(tail -n 1 <<< "$out")"

# (4) The real config: one reach line per url: value, with the stub answering everything.
reset
want="$(grep -c "url:" "$ROOT/stacks/monitor/config.yaml")"
got="$(bash "$R" | grep -c '^reach  ')"
[ "$got" -eq "$want" ] || fail "real config: $got reach lines, want $want"

# (5) A missing config is a fault of the reach run, not a silent pass.
if REACH_CONFIG="$T/none.yaml" bash "$R" > /dev/null 2>&1; then fail "reach.sh passed with no config"; fi

echo "ok: monitor-reach.test"
