#!/usr/bin/env bash
# CORE-FR-07 (ST401, ST460): the core stack's install step 50-firewall with a stub ufw that keeps its state, in a temp folder.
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
export CORE_ROOT="$T/root" # ST549: the applied record sits here, never in /etc/stacks
mkdir -p "$T/bin"
printf '%s\n' 'CORE_ROLE=primary' 'CORE_LAN=10.10.0.0/16' 'CORE_ADMIN=10.10.1.5' > "$CORE_ENV"

# The stub keeps state, policy (incoming) and rules ("port ALLOW source") in $STUB_DIR, and logs each call to calls.
cat > "$T/bin/ufw" <<'STUB'
#!/usr/bin/env bash
echo "ufw $*" >> "$STUB_DIR/calls"
touch "$STUB_DIR/rules"
case "$1" in
  status)
    [ ! -f "$STUB_DIR/status_fail" ] || { echo "ERROR: stub status failure" >&2; exit 1; }
    if [ "$(cat "$STUB_DIR/state")" = inactive ]; then echo "Status: inactive"; exit 0; fi
    echo "Status: active"
    echo "Default: $(cat "$STUB_DIR/policy") (incoming), allow (outgoing), disabled (routed)"
    cat "$STUB_DIR/rules" ;;
  allow)
    # ufw allow from <src> to any port <p> proto <proto>
    [ "$2" = from ] && [ "$4" = to ] && [ "$6" = port ] && [ "$8" = proto ] || { echo "stub: bad ufw allow $*" >&2; exit 1; }
    echo "$7/$9 ALLOW $3" >> "$STUB_DIR/rules" ;;
  default)
    [ "$2" = deny ] && [ "$3" = incoming ] || { echo "stub: bad ufw default $*" >&2; exit 1; }
    echo deny > "$STUB_DIR/policy" ;;
  delete)
    # ufw delete allow from <src> to any port <p> proto <proto>: removes that one rule
    [ "$2" = allow ] && [ "$3" = from ] && [ "$5" = to ] && [ "$7" = port ] && [ "$9" = proto ] || { echo "stub: bad ufw delete $*" >&2; exit 1; }
    grep -vxF "${8}/${10} ALLOW $4" "$STUB_DIR/rules" > "$STUB_DIR/rules.new" || true
    mv "$STUB_DIR/rules.new" "$STUB_DIR/rules" ;;
  --force)
    [ "$2" = enable ] || { echo "stub: bad ufw $*" >&2; exit 1; }
    echo active > "$STUB_DIR/state" ;;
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
# reset: active, default deny, the four rules in place. fresh: inactive, default allow, no rules.
reset() { rm -f "$T/rules" "$T/status_fail"; : > "$T/calls"; echo active > "$T/state"; echo deny > "$T/policy"; }
fresh() { reset; echo inactive > "$T/state"; echo allow > "$T/policy"; }
allow_calls() { grep -c '^ufw allow ' "$T/calls" || true; }
four_rules() { printf '%s\n' '53/tcp ALLOW 10.10.0.0/16' '53/udp ALLOW 10.10.0.0/16' '123/udp ALLOW 10.10.0.0/16' '22/tcp ALLOW 10.10.1.5' > "$T/rules"; }

# (1) The step is small, shellcheck-clean and rejects a bad or missing argument.
[ -x "$STEP" ] || fail "50-firewall is not executable"
[ "$(wc -l < "$STEP")" -le 120 ] || fail "50-firewall is over 120 lines"
shellcheck "$STEP" || fail "shellcheck on 50-firewall"
if step bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if step > /dev/null 2>&1; then fail "accepted no argument"; fi

# (2) Fresh: plan lists six changes in order and changes nothing; apply makes the same six, SSH first and enable last.
fresh
[ "$(step plan)" = "$(printf '%s\n' \
  'would: allow 22/tcp from 10.10.1.5' \
  'would: allow 53/tcp from 10.10.0.0/16' \
  'would: allow 53/udp from 10.10.0.0/16' \
  'would: allow 123/udp from 10.10.0.0/16' \
  'would: set ufw default deny incoming' \
  'would: enable ufw' \
  'changes: 6')" ] || fail "plan on a fresh firewall did not list six changes"
[ "$(grep -c '^ufw ' "$T/calls")" -eq 1 ] || fail "plan changed ufw beyond status"
[ "$(step apply)" = "$(printf '%s\n' \
  'done: allow 22/tcp from 10.10.1.5' \
  'done: allow 53/tcp from 10.10.0.0/16' \
  'done: allow 53/udp from 10.10.0.0/16' \
  'done: allow 123/udp from 10.10.0.0/16' \
  'done: set ufw default deny incoming' \
  'done: enable ufw' \
  'changes: 6')" ] || fail "apply on a fresh firewall did not print six done lines and changes: 6"
[ "$(grep '^ufw \(allow\|default\|--force\)' "$T/calls")" = "$(printf '%s\n' \
  'ufw allow from 10.10.1.5 to any port 22 proto tcp' \
  'ufw allow from 10.10.0.0/16 to any port 53 proto tcp' \
  'ufw allow from 10.10.0.0/16 to any port 53 proto udp' \
  'ufw allow from 10.10.0.0/16 to any port 123 proto udp' \
  'ufw default deny incoming' \
  'ufw --force enable')" ] || fail "apply did not add SSH first, the three LAN rules, the default and enable last"
[ "$(grep -c '^root ufw ' "$T/calls")" -ge 6 ] || fail "ufw changes did not go through CORE_SUDO"

# (3) A rerun and the plan after it change nothing.
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ "$(allow_calls)" -eq 4 ] || fail "rerun added a rule"

# (4) Active with the rules but default allow: only the default changes; no rule and no enable.
reset; echo allow > "$T/policy"; four_rules
[ "$(step apply)" = "$(printf '%s\n' 'done: set ufw default deny incoming' 'changes: 1')" ] || fail "default allow with rules did not get only the default change"
[ "$(allow_calls)" -eq 0 ] || fail "the default change added a rule"
! grep -q '^ufw --force' "$T/calls" || fail "the default change enabled ufw"

# (5) One rule missing: only that rule is named and added.
reset
printf '%s\n' '53/tcp ALLOW 10.10.0.0/16' '53/udp ALLOW 10.10.0.0/16' '22/tcp ALLOW 10.10.1.5' > "$T/rules"
[ "$(step plan)" = "$(printf '%s\n' 'would: allow 123/udp from 10.10.0.0/16' 'changes: 1')" ] || fail "plan with 123/udp missing did not list it"
[ "$(step apply)" = "$(printf '%s\n' 'done: allow 123/udp from 10.10.0.0/16' 'changes: 1')" ] || fail "apply with 123/udp missing did not add it alone"
[ "$(allow_calls)" -eq 1 ] || fail "apply with one missing added more than one rule"
grep -Fxq 'ufw allow from 10.10.0.0/16 to any port 123 proto udp' "$T/calls" || fail "wrong rule added for 123/udp"

# (6) A rule for the right port from the wrong source does not count as in place.
reset
printf '%s\n' '53/tcp ALLOW 10.20.0.0/16' '53/udp ALLOW 10.10.0.0/16' '123/udp ALLOW 10.10.0.0/16' '22/tcp ALLOW 10.10.1.5' > "$T/rules"
[ "$(step plan)" = "$(printf '%s\n' 'would: allow 53/tcp from 10.10.0.0/16' 'changes: 1')" ] || fail "a 53/tcp rule from another source counted as in place"

# (7) A single-quoted, padded or CRLF value is read as the plain value, so a rerun adds nothing.
reset; four_rules
printf '%s\n' 'CORE_LAN="10.10.0.0/16"  ' "CORE_ADMIN='10.10.1.5'  "$'\r' > "$T/quoted.env"
[ "$(CORE_ENV="$T/quoted.env" step plan)" = "changes: 0" ] || fail "quoted or padded values did not read as plain values on plan"
[ "$(CORE_ENV="$T/quoted.env" step apply)" = "changes: 0" ] || fail "quoted or padded values added a rule on rerun"
[ "$(allow_calls)" -eq 0 ] || fail "quoted or padded values still ran ufw allow"

# (8) Only status, allow, delete (a recorded value, see 11), default deny incoming and --force enable run: never reset or disable.
! grep -Eq '^(root )?ufw (reset|disable|default [^d])' "$T/calls" || fail "step changed ufw beyond what it may"

# (9) A missing env file or key stops the step before any ufw call.
reset
if CORE_ENV="$T/none.env" step apply > /dev/null 2> "$T/err"; then fail "apply passed with no env file"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "missing env file did not print exactly one line"
[ ! -s "$T/calls" ] || fail "missing env file still ran ufw"
printf '%s\n' 'CORE_LAN=10.10.0.0/16' > "$T/nokey.env"
if CORE_ENV="$T/nokey.env" step apply > /dev/null 2> "$T/err"; then fail "apply passed with CORE_ADMIN missing"; fi
grep -Fq 'CORE_ADMIN' "$T/err" || fail "missing CORE_ADMIN did not name the key"
[ ! -s "$T/calls" ] || fail "missing CORE_ADMIN still ran ufw"

# (10) A ufw status failure stops the step before any change is made.
reset
touch "$T/status_fail"
if step apply > "$T/out" 2> /dev/null; then fail "apply passed when ufw status failed"; fi
[ "$(grep -c '^ufw \(allow\|default\|--force\)' "$T/calls")" -eq 0 ] || fail "ufw status failure still changed ufw"
! grep -q '^done:' "$T/out" || fail "ufw status failure printed done"

# (11) ST549: a changed CORE_LAN or CORE_ADMIN adds the new rules and deletes only the old rule this step recorded; a stale rule it did not write stays.
reset; four_rules; echo '53/tcp ALLOW 10.99.0.0/16' >> "$T/rules"
printf '%s\n' 'CORE_LAN=10.30.0.0/16' 'CORE_ADMIN=10.10.1.5' > "$T/moved.env"
[ "$(CORE_ENV="$T/moved.env" step apply)" = "$(printf '%s\n' \
  'done: allow 53/tcp from 10.30.0.0/16' \
  'done: delete 53/tcp from 10.10.0.0/16 (the old value)' \
  'done: allow 53/udp from 10.30.0.0/16' \
  'done: delete 53/udp from 10.10.0.0/16 (the old value)' \
  'done: allow 123/udp from 10.30.0.0/16' \
  'done: delete 123/udp from 10.10.0.0/16 (the old value)' \
  'changes: 6')" ] || fail "a changed CORE_LAN did not add the new rules and delete the recorded old ones"
[ "$(grep '^ufw delete' "$T/calls")" = "$(printf '%s\n' \
  'ufw delete allow from 10.10.0.0/16 to any port 53 proto tcp' \
  'ufw delete allow from 10.10.0.0/16 to any port 53 proto udp' \
  'ufw delete allow from 10.10.0.0/16 to any port 123 proto udp')" ] || fail "ufw delete ran for something other than the recorded old LAN rules"
! grep -q '10\.10\.0\.0/16' "$T/rules" || fail "an old LAN rule is still in ufw"
grep -Fxq '53/tcp ALLOW 10.99.0.0/16' "$T/rules" || fail "a stale rule this step did not write was deleted"
grep -Fxq 'lan=10.30.0.0/16' "$T/root/etc/stacks/core-firewall.applied" || fail "the record did not take the new CORE_LAN"
[ "$(CORE_ENV="$T/moved.env" step apply)" = "changes: 0" ] || fail "rerun after the LAN change did not end changes: 0"

printf '%s\n' 'CORE_LAN=10.30.0.0/16' 'CORE_ADMIN=10.10.2.9' > "$T/moved2.env"
[ "$(CORE_ENV="$T/moved2.env" step apply)" = "$(printf '%s\n' \
  'done: allow 22/tcp from 10.10.2.9' \
  'done: delete 22/tcp from 10.10.1.5 (the old value)' \
  'changes: 2')" ] || fail "a changed CORE_ADMIN did not add the new ssh rule and delete the recorded old one"
grep -Fxq 'ufw delete allow from 10.10.1.5 to any port 22 proto tcp' "$T/calls" || fail "the old ssh rule was not the one deleted"

# (12) ST549: a node built before ST549 has no record. Its first apply notes the rules it may hold, deletes nothing, and records the values.
rm -rf "$T/root"; reset; four_rules
[ "$(step apply)" = "$(printf '%s\n' \
  'note: ufw may hold rules from an earlier CORE_LAN or CORE_ADMIN; check ufw status numbered' \
  'changes: 0')" ] || fail "a node with no record and 53/123/22 rules did not print the note"
[ -f "$T/root/etc/stacks/core-firewall.applied" ] || fail "the first apply did not record the values"
[ "$(step apply)" = "changes: 0" ] || fail "the note printed again once the record existed"

rm -rf "$T/root"; reset; four_rules
[ "$(CORE_ENV="$T/moved.env" step apply)" = "$(printf '%s\n' \
  'note: ufw may hold rules from an earlier CORE_LAN or CORE_ADMIN; check ufw status numbered' \
  'done: allow 53/tcp from 10.30.0.0/16' \
  'done: allow 53/udp from 10.30.0.0/16' \
  'done: allow 123/udp from 10.30.0.0/16' \
  'changes: 3')" ] || fail "a node with no record and a changed CORE_LAN did not note the old rules and add the new ones"
! grep -q '^ufw delete' "$T/calls" || fail "a node with no record deleted a rule"
grep -Fxq '53/tcp ALLOW 10.10.0.0/16' "$T/rules" || fail "a node with no record lost its old rule"

rm -rf "$T/root"; fresh
[ "$(step apply)" = "$(printf '%s\n' 'done: allow 22/tcp from 10.10.1.5' 'done: allow 53/tcp from 10.10.0.0/16' 'done: allow 53/udp from 10.10.0.0/16' 'done: allow 123/udp from 10.10.0.0/16' 'done: set ufw default deny incoming' 'done: enable ufw' 'changes: 6')" ] || fail "a fresh node with no record printed a note or other output"

# (13) ST591: a transfer peer opens 5354/tcp from that peer only; a changed peer replaces the rule this step wrote, and a removed peer takes it out.
rm -rf "$T/root"; fresh
printf '%s\n' 'CORE_LAN=10.10.0.0/16' 'CORE_ADMIN=10.10.1.5' 'CORE_PEER=10.10.0.3' > "$T/peer.env"
CORE_ENV="$T/peer.env" step apply > "$T/out"
grep -Fxq 'done: allow 5354/tcp from 10.10.0.3' "$T/out" || fail "a transfer peer did not get its 5354/tcp rule"
printf '%s\n' 'CORE_LAN=10.10.0.0/16' 'CORE_ADMIN=10.10.1.5' 'CORE_PEER=10.10.0.9' > "$T/peer2.env"
CORE_ENV="$T/peer2.env" step apply > "$T/out"
grep -Fxq 'done: allow 5354/tcp from 10.10.0.9' "$T/out" || fail "a changed peer did not add the new transfer rule"
grep -Fxq 'done: delete 5354/tcp from 10.10.0.3 (the old value)' "$T/out" || fail "a changed peer did not delete the old transfer rule"
grep -Fxq '5354/tcp ALLOW 10.10.0.9' "$T/rules" || fail "the new transfer peer has no rule in ufw"
[ "$(grep -c '5354/tcp' "$T/rules")" -eq 1 ] || fail "a changed peer left more than one transfer rule"
printf '%s\n' 'CORE_LAN=10.10.0.0/16' 'CORE_ADMIN=10.10.1.5' > "$T/peer3.env"
CORE_ENV="$T/peer3.env" step apply > "$T/out"
grep -Fxq 'done: delete 5354/tcp from 10.10.0.9 (the old value)' "$T/out" || fail "a removed peer kept its transfer rule"
[ "$(grep -c '5354/tcp' "$T/rules")" -eq 0 ] || fail "a transfer rule is left after the peer was removed"

echo "ok: core-firewall.test"
