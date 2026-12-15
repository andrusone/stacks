#!/usr/bin/env bash
# Usage: validate-monitor.sh mvp1|mvp2 — prints pass or fail for each item:
#   monitor-install, monitor-service, monitor-health, monitor-rerun (both modes);
#   monitor-config (mvp2 only: installed config.yaml is the repo's and Gatus runs all its suites).
# Each pass line states what it proves. mvp1 checks only 1 endpoint (the placeholder config).
set -uo pipefail
case "${1:-}" in mvp1 | mvp2) MVP="$1" ;; *) echo "usage: validate-monitor.sh mvp1|mvp2" >&2; exit 2 ;; esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
rc=0
res() { echo "$1: $2${3:+ - $3}"; [ "$2" = fail ] && rc=1; }

# install
sha=31f14f397188e3d1ffcc8917f0d249572ae5fffb99fe7121d122a90adfb65931
if [ ! -x /opt/monitor/v5.38.0/gatus ]; then res monitor-install fail "no /opt/monitor/v5.38.0/gatus"
elif command -v docker >/dev/null 2>&1; then res monitor-install fail "docker is present"
elif ! grep -q "$sha" "$HERE/setup-monitor.sh"; then res monitor-install fail "sha not pinned in setup"
else res monitor-install pass "proves gatus v5.38.0 is built from the pinned tarball (sha $sha) and docker is absent"; fi

# service
user="$(systemctl show gatus.service -p User --value)"; amb="$(systemctl show gatus.service -p AmbientCapabilities --value)"
bnd="$(systemctl show gatus.service -p CapabilityBoundingSet --value)"; act="$(systemctl show gatus.service -p ActiveState --value)"
pid="$(systemctl show gatus.service -p MainPID --value)"
runuser="$(ps -o user= -p "$pid" 2>/dev/null | tr -d ' ')"
if [ "$user" = monitor ] && [ "$runuser" = monitor ] && [ "$amb" = cap_net_raw ] && [ "$bnd" = cap_net_raw ] && [ "$act" = active ]; then
  res monitor-service pass "proves gatus.service is active as $runuser with only cap_net_raw (ambient=$amb bounding=$bnd)"
else res monitor-service fail "user=$user running=$runuser ambient=$amb bounding=$bnd state=$act"; fi

# health
want_n=1
hl="Validated $want_n endpoints"
if [ "$MVP" = mvp2 ]; then want_n="$(grep -c '^  - name:' "$HERE/config.yaml")"; hl="Validated $want_n suite(s)"; fi
j="$(sudo journalctl -u gatus.service --no-pager -o cat 2>&1)"
h="$(curl -sS -w ' %{http_code}' http://127.0.0.1:8080/health 2>&1)"
if echo "$h" | grep -q '"UP"' && [ "${h##* }" = 200 ] && echo "$j" | grep -q "$hl" && ! echo "$j" | grep -v 'errors=0' | grep -qiE 'error|panic|invalid'; then
  res monitor-health pass "proves /health is UP ($h) and the journal shows \"$hl\" with no errors, i.e. the config in use is the one expected"
else res monitor-health fail "health: $h; journal: $(echo "$j" | tail -n 5 | tr '\n' '|')"; fi

# mvp2: the installed config is the repo's config.yaml and Gatus runs every endpoint of it
if [ "$MVP" = mvp2 ]; then
  if sudo cmp -s "$HERE/config.yaml" /svr/monitor/config/config.yaml; then
    # a suite shows once it has run once; unreachable targets time out, so wait up to 90s
    for _ in $(seq 1 45); do
      st="$(curl -fsS http://127.0.0.1:8080/api/v1/suites/statuses 2>&1 || true)"
      miss=""; while IFS= read -r nm; do echo "$st" | grep -q "\"name\":\"$nm\"" || miss="$miss [$nm]"; done < <(sed -n 's/^  - name: //p' "$HERE/config.yaml")
      [ -z "$miss" ] && break; sleep 2
    done
    fl="$(sudo journalctl -u gatus.service --no-pager -o cat | grep -ciE 'panic|invalid|fatal')"
    if [ -z "$miss" ] && [ "$fl" = 0 ]; then res monitor-config pass "proves the installed config.yaml equals the repo's and Gatus runs all $want_n suites from it (targets may be unreachable from here)"
    else res monitor-config fail "suites missing:$miss; error lines=$fl"; fi
  else res monitor-config fail "/svr/monitor/config/config.yaml differs from the repo's config.yaml"; fi
fi

# rerun
out="$("$HERE/setup-monitor.sh" 2>&1)"
if [ "$(echo "$out" | tail -n1)" = "changes: 0" ]; then res monitor-rerun pass "proves a rerun of setup-monitor.sh changes nothing (ended changes: 0)"
else res monitor-rerun fail "$(echo "$out" | tail -n3 | tr '\n' '|')"; fi
exit $rc
