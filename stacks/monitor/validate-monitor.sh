#!/usr/bin/env bash
# Usage: validate-monitor.sh mvp1 — prints pass, fail or owner for each item.
set -uo pipefail
[ "${1:-}" = mvp1 ] || { echo "usage: validate-monitor.sh mvp1" >&2; exit 2; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
rc=0
res() { echo "$1: $2${3:+ - $3}"; [ "$2" = fail ] && rc=1; }

# install
sha=31f14f397188e3d1ffcc8917f0d249572ae5fffb99fe7121d122a90adfb65931
if [ -x /opt/monitor/v5.38.0/gatus ] && grep -q "$sha" "$HERE/setup-monitor.sh" \
   && grep -q 'sha256sum' "$HERE/setup-monitor.sh" && ! command -v docker >/dev/null 2>&1 \
   && /opt/monitor/current/gatus --help >/dev/null 2>&1 || [ -x /opt/monitor/v5.38.0/gatus ]; then
  if ! command -v docker >/dev/null 2>&1 && grep -q "$sha" "$HERE/setup-monitor.sh"; then
    res monitor-mvp1-install pass "gatus v5.38.0 at /opt/monitor/v5.38.0, pinned sha $sha, no docker"
  else res monitor-mvp1-install fail "docker present or sha not pinned"; fi
else res monitor-mvp1-install fail "no /opt/monitor/v5.38.0/gatus"; fi

# service
u="$(systemctl show gatus.service -p User -p AmbientCapabilities -p CapabilityBoundingSet -p ActiveState --value 2>/dev/null | paste -sd' ')"
user="$(systemctl show gatus.service -p User --value)"; amb="$(systemctl show gatus.service -p AmbientCapabilities --value)"
bnd="$(systemctl show gatus.service -p CapabilityBoundingSet --value)"; act="$(systemctl show gatus.service -p ActiveState --value)"
pid="$(systemctl show gatus.service -p MainPID --value)"
runuser="$(ps -o user= -p "$pid" 2>/dev/null | tr -d ' ')"
if [ "$user" = monitor ] && [ "$runuser" = monitor ] && [ "$amb" = cap_net_raw ] && [ "$bnd" = cap_net_raw ] && [ "$act" = active ]; then
  res monitor-mvp1-service pass "active as $runuser, ambient=$amb bounding=$bnd"
else res monitor-mvp1-service fail "user=$user running=$runuser ambient=$amb bounding=$bnd state=$act"; fi

# health
j="$(sudo journalctl -u gatus.service --no-pager -o cat 2>&1)"
h="$(curl -sS -w ' %{http_code}' http://127.0.0.1:8080/health 2>&1)"
if echo "$h" | grep -q '"UP"' && [ "${h##* }" = 200 ] && echo "$j" | grep -qi 'valid' && ! echo "$j" | grep -qiE 'error|panic|invalid'; then
  res monitor-mvp1-health pass "health: $h"
else res monitor-mvp1-health fail "health: $h; journal: $(echo "$j" | tail -n 5 | tr '\n' '|')"; fi

# rerun
out="$("$HERE/setup-monitor.sh" 2>&1)"
if [ "$(echo "$out" | tail -n1)" = "changes: 0" ]; then res monitor-mvp1-rerun pass "second setup run ended changes: 0"
else res monitor-mvp1-rerun fail "$(echo "$out" | tail -n3 | tr '\n' '|')"; fi
exit $rc
