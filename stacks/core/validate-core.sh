#!/usr/bin/env bash
# Usage: validate-core.sh mvp2 — one line per item: pass or fail.
set -uo pipefail
[ "${1:-}" = mvp2 ] || { echo "usage: validate-core.sh mvp2" >&2; exit 2; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
rc=0
res() { echo "$1: $2${3:+ - $3}"; [ "$2" = fail ] && rc=1; return 0; }
check() { local id="core-mvp2-$1" msg="$2"; shift 2; if "$@" >/dev/null 2>&1; then res "$id" pass "$msg"; else res "$id" fail "$msg"; fi; }
sudo -v
ip="$(ip -4 route get 1.1.1.1 | awk '{for(i=1;i<NF;i++) if($i=="src"){print $(i+1);exit}}')"

for u in named unbound chrony core-zone-sync.timer; do
  check "unit-$u" "enabled and active" sh -c "systemctl is-enabled --quiet $u && systemctl is-active --quiet $u"
done
l="$(sudo ss -H -lntu)"
for p in 'tcp 53' 'udp 53' 'tcp 853' 'udp 123'; do
  check "listen-${p% *}-${p#* }" "listening" grep -Eq "^${p% *} .* 0\.0\.0\.0:${p#* } " <<<"$l"
done
bad="$(awk '$5 ~ /:(5353|8953)$/ && $5 !~ /^127\./ && $5 !~ /^224\./' <<<"$(grep -v '^udp .*224\.0\.0' <<<"$l")")"
check local-only "5353 and 8953 not on the LAN" test -z "$bad"
st="$(sudo ufw status verbose)"
check ufw-deny "active, deny incoming" sh -c 'echo "$0" | grep -qx "Status: active" && echo "$0" | grep -q "deny (incoming)"' "$st"
got="$(sudo ufw show added | sed -n 's/^ufw //p' | sort)"
exp="$(for n in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16; do for pp in 22/tcp 53/udp 53/tcp 853/tcp 123/udp; do echo "allow from $n to any port ${pp%/*} proto ${pp#*/}"; done; done | sort)"
check ufw-rules "only 22, 53, 853, 123 from private ranges" test "$got" = "$exp"

q() { dig +time=5 +tries=2 "@$ip" "$@" 2>&1; }
# the LAN name under test: the first A record of the first served zone
zone="" name="" addr=""
for f in /var/lib/bind/core/db.*; do
  [ -e "$f" ] || continue
  z="${f##*/db.}"
  read -r name addr < <(named-compilezone -q -o - "$z" "$f" 2>/dev/null | awk '$4=="A" && $1 !~ /\*/ {print $1, $5; exit}')
  [ -z "$name" ] || { zone="$z"; break; }
done
for t in udp tcp tls; do
  o=(); [ "$t" = udp ] || o=("+$t")
  if [ -n "$zone" ]; then
    check "lan-good-$t" "$name is $addr" grep -Fxq "$addr" <<<"$(q "${o[@]}" +short "$name" A)"
    check "lan-bad-$t" "no-such-name-wwcheck.$zone is NXDOMAIN" grep -q 'status: NXDOMAIN' <<<"$(q "${o[@]}" "no-such-name-wwcheck.$zone")"
  else res "core-mvp2-lan-$t" fail "no zone with an A record is served"; fi
  a="$(q "${o[@]}" cloudflare.com A)"
  check "inet-good-$t" "cloudflare.com with the ad flag" sh -c 'echo "$0" | grep -Eq "flags:[^;]* ad[ ;]" && echo "$0" | grep -q "status: NOERROR"' "$a"
  check "inet-dnssec-$t" "dnssec-failed.org is SERVFAIL" grep -q 'status: SERVFAIL' <<<"$(q "${o[@]}" dnssec-failed.org)"
  check "inet-nx-$t" "nosuchname.invalid is NXDOMAIN" grep -q 'status: NXDOMAIN' <<<"$(q "${o[@]}" nosuchname.invalid)"
done
[ -z "$zone" ] || check axfr "AXFR of $zone is refused" grep -Eq 'Transfer failed|REFUSED' <<<"$(q "$zone" AXFR)"
up="$(sudo unbound-control list_forwards 2>&1)"
check forward-tls "forwards to 1.1.1.1 and 1.0.0.1 over TLS" sh -c 'grep -q "forward-tls-upstream: yes" /etc/unbound/unbound.conf.d/core.conf && echo "$0" | grep -q 1.1.1.1 && echo "$0" | grep -q 1.0.0.1' "$up"
check time-leap "Leap status Normal" grep -Eq 'Leap status +: Normal' <<<"$(chronyc tracking 2>&1)"
check time-nts "NTS for time.cloudflare.com" grep -Eq '^time\.cloudflare\.com +NTS +[1-9]' <<<"$(sudo chronyc -N authdata 2>&1)"
check time-only "one time source" test "$(chronyc -N sources 2>/dev/null | grep -c '^[\^=#][-*+?x~]')" = 1
s="$(sudo /usr/local/lib/core/zone-sync 2>&1)"; src=$?
if [ "$src" = 0 ] && ! grep -q 'cannot pull' <<<"$s"; then res core-mvp2-zone pass "pulled and every zone file is good"
else res core-mvp2-zone fail "$(tr '\n' ' ' <<<"$s")"; fi
out="$("$HERE/setup-core.sh" 2>&1)"
if [ "$(tail -n1 <<<"$out")" = "changes: 0" ]; then res core-mvp2-rerun pass "second setup ended changes: 0"; else res core-mvp2-rerun fail "$(tail -n3 <<<"$out" | tr '\n' '|')"; fi
exit $rc
