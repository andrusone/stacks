#!/usr/bin/env bash
# CORE-FR-17 (ST591): the zone-transfer listener in the generated BIND config and ufw plan, for both roles, with stubs in a temp folder.
# Also: unbound still refuses 0.0.0.0/0 (30-unbound on a primary), and 20-bind and 50-firewall hold the same transfer port.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
BIND_STEP="$ROOT/stacks/core/install.d/20-bind"
FW_STEP="$ROOT/stacks/core/install.d/50-firewall"
UNB_STEP="$ROOT/stacks/core/install.d/30-unbound"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: CORE_ROOT is in the temp folder and root commands run as stubs.
export STUB_DIR="$T" CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="$T/bin/rootcmd"
mkdir -p "$T/bin"
ZONE_FILE=db.core.andrusonline.com
ZONE_COPY="$T/root/svr/core/data/zone/$ZONE_FILE"
OPTIONS="$T/root/etc/bind/named.conf.options"
LOCAL="$T/root/etc/bind/named.conf.local"
UNBOUND_CONF="$T/root/etc/unbound/unbound.conf.d/core.conf"

# Stubs: each logs its call to calls; named-checkzone and named-checkconf pass; ufw reports active with default deny and no rules.
for s in named-checkzone named-checkconf systemctl apparmor_parser unbound-checkconf; do
  printf '%s\n' '#!/usr/bin/env bash' "echo \"$s \$*\" >> \"\$STUB_DIR/calls\"" > "$T/bin/$s"
done
printf '%s\n' '#!/usr/bin/env bash' 'echo "root $*" >> "$STUB_DIR/calls"' 'exec "$@"' > "$T/bin/rootcmd"
printf '%s\n' '#!/usr/bin/env bash' 'echo "ufw $*" >> "$STUB_DIR/calls"' \
  'case "$1" in status) echo "Status: active"; echo "Default: deny (incoming), allow (outgoing), disabled (routed)" ;; esac' > "$T/bin/ufw"
printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in "group core") ;; "passwd bind") exit 0 ;; *) exit 2 ;; esac' > "$T/bin/getent"
printf '%s\n' '#!/usr/bin/env bash' 'echo "chown $*" >> "$STUB_DIR/calls"' > "$T/bin/chown"
printf '%s\n' '#!/usr/bin/env bash' 'echo "usermod $*" >> "$STUB_DIR/calls"' > "$T/bin/usermod"
printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in "-c %U "*) echo root ;; *) exec /usr/bin/stat "$@" ;; esac' > "$T/bin/stat"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$T/bin/ss"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$T/bin/journalctl"
chmod +x "$T"/bin/*
export PATH="$T/bin:$PATH"

ZONE=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2')

# env <role> <peer>: the env file for a node at 10.10.0.2 on 10.10.0.0/16, admin 10.10.1.5.
setenv() { printf '%s\n' "CORE_ROLE=$1" "CORE_PEER=$2" 'CORE_ADDR=10.10.0.2' 'CORE_LAN=10.10.0.0/16' 'CORE_ADMIN=10.10.1.5' 'CORE_ZONE_URL=/unused' > "$CORE_ENV"; }
fresh() { rm -rf "$T/root"; : > "$T/calls"; mkdir -p "$(dirname "$ZONE_COPY")"; printf '%s\n' "$ZONE" > "$ZONE_COPY"; }
noroot() { rm -rf "$T/root"; : > "$T/calls"; }

# (1) Primary with a peer: the listener is on the node address and the transfer port, transfers go to the peer only.
fresh; setenv primary 10.10.0.3
bash "$BIND_STEP" apply > /dev/null || fail "20-bind apply failed for a primary with a peer"
grep -Fxq '	listen-on port 5354 { 10.10.0.2; };' "$OPTIONS" || fail "primary has no transfer listener on the node address and port 5354"
grep -Fxq '	listen-on port 5353 { 127.0.0.1; };' "$OPTIONS" || fail "primary lost its loopback listener on 5353"
[ "$(grep -c 'listen-on port' "$OPTIONS")" -eq 2 ] || fail "primary listens on more than the loopback and the transfer port"
grep -Fq 'allow-transfer { 10.10.0.3; };' "$OPTIONS" || fail "primary allow-transfer is not the peer alone"
grep -Fq 'recursion no;' "$OPTIONS" || fail "primary turned recursion on"
grep -Fq 'listen-on-v6 { none; };' "$OPTIONS" || fail "primary listens on IPv6"
grep -Fxq 'zone "core.andrusonline.com" {' "$LOCAL" || fail "primary zone block has the wrong zone name"
grep -Fxq $'\ttype primary;' "$LOCAL" || fail "primary zone block is not type primary"
grep -Fq 'file "/svr/core/data/zone/db.core.andrusonline.com";' "$LOCAL" || fail "primary zone block does not name the served copy"

# (2) Secondary with a peer: no zone copy, a type secondary zone whose primary is the peer on the transfer port, a file BIND may write.
noroot; setenv secondary 10.10.0.3
bash "$BIND_STEP" plan > "$T/plan" || fail "20-bind plan failed for a secondary with no zone copy"
[ "$(tail -n 1 "$T/plan")" = "changes: 3" ] || fail "secondary plan did not end changes: 3"
bash "$BIND_STEP" apply > "$T/apply" || fail "20-bind apply failed for a secondary with no zone copy"
[ "$(tail -n 1 "$T/apply")" = "changes: 3" ] || fail "secondary apply did not end changes: 3"
grep -Fxq '	type secondary;' "$LOCAL" || fail "secondary zone block is not type secondary"
grep -Fxq '	primaries { 10.10.0.3 port 5354; };' "$LOCAL" || fail "secondary does not name the peer as primary on the transfer port"
grep -Fxq '	file "/var/cache/bind/db.core.andrusonline.com";' "$LOCAL" || fail "secondary zone file is not a path BIND may write"
grep -Fxq 'zone "core.andrusonline.com" {' "$LOCAL" || fail "secondary zone block has the wrong zone name"
! grep -Fq 'type primary' "$LOCAL" || fail "secondary zone block says type primary"
grep -Fxq '	listen-on port 5354 { 10.10.0.2; };' "$OPTIONS" || fail "secondary has no transfer listener on the node address"
grep -Fq 'allow-transfer { 10.10.0.3; };' "$OPTIONS" || fail "secondary allow-transfer is not the peer alone"
[ ! -e "$ZONE_COPY" ] || fail "secondary wrote a zone copy"
! grep -Eq '(chown|usermod) |zone-repo|/svr/core' "$T/calls" || fail "secondary touched the zone copy, the group or the owner"

# (3) Both roles: the ufw plan opens the transfer port from the peer and from nowhere else.
for role in primary secondary; do
  fresh; setenv "$role" 10.10.0.3
  out="$(bash "$FW_STEP" plan)" || fail "50-firewall plan failed for $role"
  [ "$(grep -c '5354' <<< "$out")" -eq 1 ] || fail "$role: the transfer port is not in the firewall plan exactly once"
  grep -Fxq 'would: allow 5354/tcp from 10.10.0.3' <<< "$out" || fail "$role: the transfer rule does not name the peer alone"
  ! grep -Eq 'from (any|0\.0\.0\.0/0)|5354.*10\.10\.0\.0/16' <<< "$out" || fail "$role: a transfer rule allows from anywhere or the LAN"
done
fresh; setenv primary 10.10.0.3
bash "$FW_STEP" apply > /dev/null
grep -Fxq 'ufw allow from 10.10.0.3 to any port 5354 proto tcp' "$T/calls" || fail "apply did not add the transfer rule for the peer"
[ "$(grep -c '^ufw allow .*port 5354' "$T/calls")" -eq 1 ] || fail "apply added the transfer rule more than once"

# (4) Without a peer: no listener, no transfer, no transfer rule (as before ST591).
fresh; setenv primary ""
bash "$BIND_STEP" apply > /dev/null || fail "20-bind apply failed with no peer"
! grep -Fq '5354' "$OPTIONS" || fail "no peer still listens on the transfer port"
grep -Fq 'allow-transfer { none; };' "$OPTIONS" || fail "no peer does not allow transfers to none"
! grep -Fq '5354' <(bash "$FW_STEP" plan) || fail "no peer still plans a transfer rule"

# (5) The two steps hold the same transfer port (one number, in each file, read by this test).
bp="$(sed -n 's/^transfer_port=\([0-9]*\).*/\1/p' "$BIND_STEP")"
fp="$(sed -n 's/^transfer_port=\([0-9]*\).*/\1/p' "$FW_STEP")"
[ -n "$bp" ] && [ "$bp" = "$fp" ] || fail "20-bind and 50-firewall do not name the same transfer port"
[ "$bp" != 53 ] || fail "the transfer port is 53"

# (6) Unbound still refuses 0.0.0.0/0 and stays on the LAN and the node address (30-unbound, a primary with its copy).
fresh; setenv primary 10.10.0.3
bash "$UNB_STEP" apply > /dev/null || fail "30-unbound apply failed"
grep -Fxq '	access-control: 0.0.0.0/0 refuse' "$UNBOUND_CONF" || fail "unbound does not refuse 0.0.0.0/0"
grep -Fxq '	access-control: 10.10.0.0/16 allow' "$UNBOUND_CONF" || fail "unbound does not allow the LAN"
! grep -Fq 'port 5354' "$UNBOUND_CONF" || fail "unbound listens on the transfer port"

# (7) ST591: a secondary has no zone copy, so 30-unbound plans and applies with none, prints no error, and names its zone from CORE_ZONE_FILE.
noroot; setenv secondary 10.10.0.3
bash "$UNB_STEP" plan > "$T/plan" 2> "$T/err" || fail "30-unbound plan failed for a secondary with no zone copy"
[ ! -s "$T/err" ] || fail "30-unbound plan printed an error for a secondary"
[ "$(tail -n 1 "$T/plan")" = "changes: 3" ] || fail "30-unbound secondary plan did not end changes: 3"
bash "$UNB_STEP" apply > "$T/apply" 2> "$T/err" || fail "30-unbound apply failed for a secondary with no zone copy"
[ ! -s "$T/err" ] || fail "30-unbound apply printed an error for a secondary"
[ "$(tail -n 1 "$T/apply")" = "changes: 3" ] || fail "30-unbound secondary apply did not end changes: 3"
[ ! -e "$ZONE_COPY" ] || fail "30-unbound wrote a zone copy for a secondary"
grep -Fxq '	private-domain: "core.andrusonline.com"' "$UNBOUND_CONF" || fail "a secondary's unbound does not name its zone from CORE_ZONE_FILE"
grep -Fxq '	stub-addr: 127.0.0.1@5353' "$UNBOUND_CONF" || fail "a secondary's stub-zone does not point at BIND"

echo "ok: core-transfer.test"
