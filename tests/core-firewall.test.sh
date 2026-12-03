#!/usr/bin/env bash
# CORE-FR-07 (ST401): the core stack's install step 50-firewall with a stub ufw that records its calls, in a temp folder.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/50-firewall"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: root commands go through a wrapper that only runs the stub.
export STUB_DIR="$T"
export CORE_ENV="$T/core.env"
export CORE_SUDO="$T/bin/rootcmd"
mkdir -p "$T/bin"
printf '%s\n' 'CORE_ROLE=primary' 'CORE_LAN=10.10.0.0/16' 'CORE_ADMIN=10.10.1.5' > "$CORE_ENV"

# The stub keeps the rules in $STUB_DIR/rules as "port ALLOW source" lines, and logs each call to $STUB_DIR/calls.
cat > "$T/bin/ufw" <<'STUB'
#!/usr/bin/env bash
echo "ufw $*" >> "$STUB_DIR/calls"
touch "$STUB_DIR/rules"
case "$1" in
  status)
    [ ! -f "$STUB_DIR/status_fail" ] || { echo "ERROR: stub status failure" >&2; exit 1; }
    echo "Status: active"
    while read -r port allow src; do printf '%-26s %-11s %s\n' "$port" "$allow" "$src"; done < "$STUB_DIR/rules" ;;
  allow)
    # ufw allow from <src> to any port <p> proto <proto>
    [ "$2" = from ] && [ "$4" = to ] && [ "$6" = port ] && [ "$8" = proto ] || { echo "stub: bad ufw allow $*" >&2; exit 1; }
    echo "$7/$9 ALLOW $3" >> "$STUB_DIR/rules" ;;
  *) echo "stub: unexpected ufw $*" >&2; exit 1 ;;
esac
STUB
cat > "$T/bin/rootcmd" <<'STUB'
#!/usr/bin/env bash
echo "root $*" >> "$STUB_DIR/calls"
exec "$@"
STUB
chmod +x "$T/bin/ufw" "$T/bin/rootcmd"
export PATH="$T/bin:$PATH"

step() { bash "$STEP" "$@"; }
reset() { rm -f "$T/rules" "$T/status_fail"; : > "$T/calls"; }
allow_calls() { grep -c '^ufw allow ' "$T/calls" || true; }

# (1) The step is small, shellcheck-clean and rejects a bad or missing argument.
[ -x "$STEP" ] || fail "50-firewall is not executable"
[ "$(wc -l < "$STEP")" -le 120 ] || fail "50-firewall is over 120 lines"
shellcheck "$STEP" || fail "shellcheck on 50-firewall"
if step bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if step > /dev/null 2>&1; then fail "accepted no argument"; fi

# (2) Fresh: plan lists four rules in order and allows nothing; apply adds the same four in order.
reset
[ "$(step plan)" = "$(printf '%s\n' \
  'would: allow 53/tcp from 10.10.0.0/16' \
  'would: allow 53/udp from 10.10.0.0/16' \
  'would: allow 123/udp from 10.10.0.0/16' \
  'would: allow 22/tcp from 10.10.1.5' \
  'changes: 4')" ] || fail "plan on a fresh firewall did not list four rules and changes: 4"
[ "$(allow_calls)" -eq 0 ] || fail "plan added a rule"
[ "$(step apply)" = "$(printf '%s\n' \
  'done: allow 53/tcp from 10.10.0.0/16' \
  'done: allow 53/udp from 10.10.0.0/16' \
  'done: allow 123/udp from 10.10.0.0/16' \
  'done: allow 22/tcp from 10.10.1.5' \
  'changes: 4')" ] || fail "apply on a fresh firewall did not print four done lines and changes: 4"
[ "$(grep '^ufw allow ' "$T/calls")" = "$(printf '%s\n' \
  'ufw allow from 10.10.0.0/16 to any port 53 proto tcp' \
  'ufw allow from 10.10.0.0/16 to any port 53 proto udp' \
  'ufw allow from 10.10.0.0/16 to any port 123 proto udp' \
  'ufw allow from 10.10.1.5 to any port 22 proto tcp')" ] || fail "apply did not add the four rules in order with the right ports"
[ "$(grep -c '^root ufw allow ' "$T/calls")" -eq 4 ] || fail "ufw allow did not go through CORE_SUDO"

# (3) A rerun and the plan after it change nothing.
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ "$(allow_calls)" -eq 4 ] || fail "rerun added a rule"

# (4) One rule missing: only that rule is named and added.
reset
printf '%s\n' '53/tcp ALLOW 10.10.0.0/16' '53/udp ALLOW 10.10.0.0/16' '22/tcp ALLOW 10.10.1.5' > "$T/rules"
[ "$(step plan)" = "$(printf '%s\n' 'would: allow 123/udp from 10.10.0.0/16' 'changes: 1')" ] || fail "plan with 123/udp missing did not list it"
[ "$(step apply)" = "$(printf '%s\n' 'done: allow 123/udp from 10.10.0.0/16' 'changes: 1')" ] || fail "apply with 123/udp missing did not add it alone"
[ "$(allow_calls)" -eq 1 ] || fail "apply with one missing added more than one rule"
grep -Fxq 'ufw allow from 10.10.0.0/16 to any port 123 proto udp' "$T/calls" || fail "wrong rule added for 123/udp"

# (5) A rule for the right port from the wrong source does not count as in place.
reset
printf '%s\n' '53/tcp ALLOW 10.20.0.0/16' '53/udp ALLOW 10.10.0.0/16' '123/udp ALLOW 10.10.0.0/16' '22/tcp ALLOW 10.10.1.5' > "$T/rules"
[ "$(step plan)" = "$(printf '%s\n' 'would: allow 53/tcp from 10.10.0.0/16' 'changes: 1')" ] || fail "a 53/tcp rule from another source counted as in place"

# (5b) A single-quoted, padded or CRLF value is read as the plain value, so a rerun adds nothing.
reset
printf '%s\n' '53/tcp ALLOW 10.10.0.0/16' '53/udp ALLOW 10.10.0.0/16' '123/udp ALLOW 10.10.0.0/16' '22/tcp ALLOW 10.10.1.5' > "$T/rules"
printf '%s\n' 'CORE_LAN="10.10.0.0/16"  ' "CORE_ADMIN='10.10.1.5'  "$'\r' > "$T/quoted.env"
[ "$(CORE_ENV="$T/quoted.env" step plan)" = "changes: 0" ] || fail "quoted or padded values did not read as plain values on plan"
[ "$(CORE_ENV="$T/quoted.env" step apply)" = "changes: 0" ] || fail "quoted or padded values added a rule on rerun"
[ "$(allow_calls)" -eq 0 ] || fail "quoted or padded values still ran ufw allow"

# (6) Only ufw status and ufw allow run: never enable, default, delete, disable or reset.
! grep -Eq '^(root )?ufw (enable|default|delete|disable|reset)' "$T/calls" || fail "step changed ufw's state beyond allow"

# (7) A missing env file or key stops the step before any ufw call.
reset
if CORE_ENV="$T/none.env" step apply > /dev/null 2> "$T/err"; then fail "apply passed with no env file"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "missing env file did not print exactly one line"
[ ! -s "$T/calls" ] || fail "missing env file still ran ufw"
printf '%s\n' 'CORE_LAN=10.10.0.0/16' > "$T/nokey.env"
if CORE_ENV="$T/nokey.env" step apply > /dev/null 2> "$T/err"; then fail "apply passed with CORE_ADMIN missing"; fi
grep -Fq 'CORE_ADMIN' "$T/err" || fail "missing CORE_ADMIN did not name the key"
[ ! -s "$T/calls" ] || fail "missing CORE_ADMIN still ran ufw"

# (8) A ufw status failure stops the step before any rule is added.
reset
touch "$T/status_fail"
if step apply > "$T/out" 2> /dev/null; then fail "apply passed when ufw status failed"; fi
[ "$(allow_calls)" -eq 0 ] || fail "ufw status failure still added a rule"
! grep -q '^done:' "$T/out" || fail "ufw status failure printed done"

echo "ok: core-firewall.test"
