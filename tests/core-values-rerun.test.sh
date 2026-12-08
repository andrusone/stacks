#!/usr/bin/env bash
# shellcheck disable=SC2016
# CORE-FR-12 (ST549), LAN and admin half: after CORE_LAN or CORE_ADMIN is edited, a rerun of the core steps makes the node match it.
# The steps 30-unbound, 40-chrony and 50-firewall are applied to a temp CORE_ROOT with stubs; CORE_LAN is edited and applied,
# then CORE_ADMIN is edited and applied, then a third apply ends changes: 0. BIND carries no LAN list (CORE-FR-03: transfers to
# CORE_PEER only), so the LAN allow list asserted here is unbound's access-control (CORE-FR-04).
# Every failed assertion is printed (not only the first), so a run against the old steps lists each stale value it finds.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

bad=0
fail() { echo "FAIL: $*" >&2; exit 1; }
# expect <label> <command...>: one assertion; a failure is printed and counted, and the run goes on.
expect() {
  local label="$1"; shift
  if ! "$@"; then echo "FAIL: $label" >&2; bad=$((bad + 1)); fi
}

# Nothing here may touch the real system: CORE_ROOT is the temp folder and every root command runs as a stub.
export STUB_DIR="$T" CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="$T/bin/rootcmd" CORE_WAIT=0
mkdir -p "$T/bin" "$T/root/svr/core/data/zone"
printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2' > "$T/root/svr/core/data/zone/db.core.andrusonline.com"
RULES="$T/rules"
CHRONY="$T/root/etc/chrony/conf.d/core.conf"
UNBOUND="$T/root/etc/unbound/unbound.conf.d/core.conf"

# write_env <lan> <admin>: core.env as 01-values leaves it; CORE_ADDR is set, so no step asks the route.
write_env() { printf '%s\n' "CORE_LAN=$1" "CORE_ADMIN=$2" 'CORE_ADDR=10.10.0.2' > "$CORE_ENV"; }

# The ufw stub keeps state, policy (incoming) and rules ("port ALLOW source") in $STUB_DIR, and logs each call to calls.
cat > "$T/bin/ufw" <<'STUB'
#!/usr/bin/env bash
echo "ufw $*" >> "$STUB_DIR/calls"
touch "$STUB_DIR/rules"
case "$1" in
  status)
    if [ "$(cat "$STUB_DIR/state")" = inactive ]; then echo "Status: inactive"; exit 0; fi
    echo "Status: active"
    echo "Default: $(cat "$STUB_DIR/policy") (incoming), allow (outgoing), disabled (routed)"
    cat "$STUB_DIR/rules" ;;
  allow)
    # ufw allow from <src> to any port <p> proto <proto>
    [ "$2" = from ] && [ "$4" = to ] && [ "$6" = port ] && [ "$8" = proto ] || { echo "stub: bad ufw allow $*" >&2; exit 1; }
    echo "$7/$9 ALLOW $3" >> "$STUB_DIR/rules" ;;
  delete)
    # ufw delete allow from <src> to any port <p> proto <proto>: a rule that is not listed cannot be deleted, as in ufw.
    [ "$2" = allow ] && [ "$3" = from ] && [ "$5" = to ] && [ "$7" = port ] && [ "$9" = proto ] || { echo "stub: bad ufw delete $*" >&2; exit 1; }
    line="${8}/${10} ALLOW $4"
    grep -Fxq "$line" "$STUB_DIR/rules" || { echo "ERROR: Could not delete non-existent rule" >&2; exit 1; }
    grep -Fvx "$line" "$STUB_DIR/rules" > "$STUB_DIR/rules.new" || true
    mv "$STUB_DIR/rules.new" "$STUB_DIR/rules" ;;
  default)
    [ "$2" = deny ] && [ "$3" = incoming ] || { echo "stub: bad ufw default $*" >&2; exit 1; }
    echo deny > "$STUB_DIR/policy" ;;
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
# systemctl, ss, unbound-checkconf succeed and print nothing; chronyc shows one selected source, so chrony counts as running.
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_DIR/calls"
STUB
cat > "$T/bin/ss" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
cat > "$T/bin/unbound-checkconf" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
cat > "$T/bin/chronyc" <<'STUB'
#!/usr/bin/env bash
echo "^* 192.0.2.1  2  6  377  12  +1ms[+1ms] +/- 10ms"
STUB
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"

# steps <plan|apply>: runs the three steps and prints "<step> <its changes: line>" for each.
steps() {
  local s out
  for s in 30-unbound 40-chrony 50-firewall; do
    out="$(bash "$ROOT/stacks/core/install.d/$s" "$1")" || fail "$s $1 exited non-zero"
    echo "$s $(tail -n 1 <<< "$out")"
  done
}
same() { [ "$1" = "$2" ]; }
rule_on() { grep -Fxq "$1" "$RULES"; }
rule_off() { ! grep -Fxq "$1" "$RULES"; }
text_on() { grep -Fq "$1" "$2"; }
text_off() { ! grep -Fq "$1" "$2"; }

# (1) Fresh apply on the first values: each step adds its part, and the rules are the ones CORE-FR-07 names.
write_env 10.10.0.0/16 10.10.1.5
: > "$RULES"; echo inactive > "$T/state"; echo allow > "$T/policy"; : > "$T/calls"
# A rule the installer did not write: a rerun must never delete it (CORE-FR-07).
echo '8080/tcp ALLOW 10.10.0.0/16' >> "$RULES"
steps apply > "$T/fresh.out"
expect "fresh: chrony allows the first CORE_LAN" text_on 'allow 10.10.0.0/16' "$CHRONY"
expect "fresh: unbound allows the first CORE_LAN" text_on 'access-control: 10.10.0.0/16 allow' "$UNBOUND"
expect "fresh: ufw 53/tcp from the first CORE_LAN" rule_on '53/tcp ALLOW 10.10.0.0/16'
expect "fresh: ufw 22/tcp from the first CORE_ADMIN" rule_on '22/tcp ALLOW 10.10.1.5'

# (2) CORE_LAN is edited to 10.20.0.0/16 and applied again: the node matches the new range, and the old range is gone.
write_env 10.20.0.0/16 10.10.1.5
steps apply > "$T/lan.out"
expect "CORE_LAN edit: chrony allows the new range" text_on 'allow 10.20.0.0/16' "$CHRONY"
expect "CORE_LAN edit: chrony no longer allows the old range" text_off '10.10.0.0/16' "$CHRONY"
expect "CORE_LAN edit: unbound access-control has the new range" text_on 'access-control: 10.20.0.0/16 allow' "$UNBOUND"
expect "CORE_LAN edit: unbound access-control has no old range" text_off '10.10.0.0/16' "$UNBOUND"
expect "CORE_LAN edit: ufw 53/tcp from the new range" rule_on '53/tcp ALLOW 10.20.0.0/16'
expect "CORE_LAN edit: ufw 53/udp from the new range" rule_on '53/udp ALLOW 10.20.0.0/16'
expect "CORE_LAN edit: ufw 123/udp from the new range" rule_on '123/udp ALLOW 10.20.0.0/16'
expect "CORE_LAN edit: ufw 53/tcp from the old range is gone" rule_off '53/tcp ALLOW 10.10.0.0/16'
expect "CORE_LAN edit: ufw 53/udp from the old range is gone" rule_off '53/udp ALLOW 10.10.0.0/16'
expect "CORE_LAN edit: ufw 123/udp from the old range is gone" rule_off '123/udp ALLOW 10.10.0.0/16'
expect "CORE_LAN edit: the rule the installer did not write stays" rule_on '8080/tcp ALLOW 10.10.0.0/16'
expect "CORE_LAN edit: the SSH rule is not touched" rule_on '22/tcp ALLOW 10.10.1.5'

# (3) CORE_ADMIN is edited to 10.10.1.9 and applied again: the SSH rule moves to the new address.
write_env 10.20.0.0/16 10.10.1.9
steps apply > "$T/admin.out"
expect "CORE_ADMIN edit: ufw 22/tcp from the new admin address" rule_on '22/tcp ALLOW 10.10.1.9'
expect "CORE_ADMIN edit: ufw 22/tcp from the old admin address is gone" rule_off '22/tcp ALLOW 10.10.1.5'
expect "CORE_ADMIN edit: the LAN rules are unchanged" rule_on '53/tcp ALLOW 10.20.0.0/16'

# (4) A third apply, and a plan after it, change nothing.
zero="$(printf '%s\n' '30-unbound changes: 0' '40-chrony changes: 0' '50-firewall changes: 0')"
expect "third apply: every step ends changes: 0" same "$(steps apply)" "$zero"
expect "plan after the third apply: every step ends changes: 0" same "$(steps plan)" "$zero"

if [ "$bad" -ne 0 ]; then echo "FAIL: core-values-rerun.test: $bad assertion(s) failed" >&2; exit 1; fi
echo "ok: core-values-rerun.test"
