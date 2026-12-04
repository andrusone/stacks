#!/usr/bin/env bash
# Service check for a core node: BIND behind Unbound, and chrony. Reads only; changes nothing.
# Added by the owner's request, 2026-12-04, from the checks written during the first OC22 apply on u2604-base.
# Needs dig (apt: bind9-dnsutils) and sudo for ufw. Run on the node: stacks/core/tools/check-core.sh
# Prints "ok    <what>" or "FAIL  <what>" per check, ends "core: ok" or "core: NOT OK", exit 1 on any FAIL.
# Not covered (needs a client outside the node): a query from outside CORE_LAN is refused, and a LAN client can sync time.
set -u
fail=0
ok() { printf 'ok    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; fail=1; }
t() { if eval "$2" > /dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }
Z=core.andrusonline.com
CORE_CONF=${CORE_CONF:-/etc/chrony/conf.d/core.conf}

command -v dig > /dev/null || { echo "FAIL  dig is missing: sudo apt-get install -y bind9-dnsutils"; echo "core: NOT OK"; exit 1; }

for u in named unbound chrony; do t "$u is active" "systemctl is-active --quiet $u"; done
t "core-zone-sync.timer is enabled" "systemctl is-enabled --quiet core-zone-sync.timer"
t "BIND answers the zone SOA directly on 127.0.0.1:5353, authoritative (aa)" \
  "dig +norecurse -p 5353 @127.0.0.1 $Z SOA | grep -q 'flags:.* aa'"
t "BIND does not listen on port 53" "! ss -lntup | grep -E ':53 ' | grep -q named"
t "Unbound answers the zone SOA on 127.0.0.1:53 (via the stub to BIND)" \
  "dig +short @127.0.0.1 $Z SOA | grep -q ns1.$Z"
t "Unbound resolves a public name (recursion works)" "dig +short +time=5 @127.0.0.1 example.com A | grep -Eq '^([0-9]{1,3}[.]){3}[0-9]{1,3}$'"
t "Unbound validates DNSSEC: a signed name sets ad" "dig +dnssec +time=5 @127.0.0.1 cloudflare.com A | grep -q 'flags:.* ad'"
t "Unbound rejects a broken DNSSEC name (SERVFAIL)" "dig +time=5 @127.0.0.1 dnssec-failed.org A | grep -q SERVFAIL"
t "chrony is synchronised (Leap status Normal)" "chronyc tracking | grep -q 'Leap status *: Normal'"
t "chrony has a selected upstream source" "chronyc sources | grep -qE '^\^[*+]'"
t "chrony allows the LAN" "grep -q '^allow ' $CORE_CONF"
t "chrony listens on 123/udp" "ss -lun | grep -q ':123 '"
t "ufw allows 53 and 123 from the LAN" "sudo ufw status | grep -q '53.*ALLOW' && sudo ufw status | grep -q '123/udp.*ALLOW'"
if [ "$fail" -eq 0 ]; then echo "core: ok"; else echo "core: NOT OK"; exit 1; fi
