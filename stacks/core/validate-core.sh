#!/usr/bin/env bash
# Usage: validate-core.sh mvp1 — one line per item: pass or fail.
set -uo pipefail
[ "${1:-}" = mvp1 ] || { echo "usage: validate-core.sh mvp1" >&2; exit 2; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
rc=0
res() { echo "$1: $2${3:+ - $3}"; [ "$2" = fail ] && rc=1; }

for p in bind9 bind9-utils unbound chrony; do
  src="$(apt-cache policy "$p" 2>/dev/null | grep -c 'ubuntu.com')"
  if [ "$(dpkg-query -W -f '${Status}' "$p" 2>/dev/null)" = "install ok installed" ] && [ "$src" -gt 0 ]; then res "core-mvp1-pkg-$p" pass "installed, Ubuntu archive"
  else res "core-mvp1-pkg-$p" fail "not installed from Ubuntu"; fi
done
command -v docker >/dev/null 2>&1 && res core-mvp1-nodocker fail "docker is present" || res core-mvp1-nodocker pass "no docker"
for u in named unbound chrony; do
  e="$(systemctl is-enabled "$u" 2>&1)"; a="$(systemctl is-active "$u" 2>&1)"
  case "$e" in enabled | alias | enabled-runtime) en=1 ;; *) en=0 ;; esac
  if [ "$en" = 1 ] && [ "$a" = active ]; then res "core-mvp1-unit-$u" pass "$e, $a"; else res "core-mvp1-unit-$u" fail "$e, $a"; fi
done
ls="$(sudo ss -H -lntup 2>&1)"
u53="$(awk '$5 ~ /:53$/ && $5 !~ /^127\.0\.0\.(53|54):/' <<<"$ls" | grep -c unbound)"
bad="$(awk '$5 ~ /:(53|5353)$/ && $5 !~ /^127\.0\.0\.(53|54):/ {print $5}' <<<"$ls" | sort -u | tr '\n' ' ')"
if [ "$bad" = "127.0.0.1:53 127.0.0.1:5353 " ] && grep -q '127.0.0.1:53 .*unbound' <<<"$ls" && grep -q '127.0.0.1:5353 .*named' <<<"$ls"; then res core-mvp1-listen pass "unbound 127.0.0.1:53, named 127.0.0.1:5353 only"
else res core-mvp1-listen fail "listeners: $bad"; fi
systemctl is-active --quiet systemd-resolved && res core-mvp1-resolved pass "systemd-resolved active" || res core-mvp1-resolved fail "systemd-resolved not active"
d="$(dig +short +time=5 @127.0.0.1 example.com 2>&1 | head -n1)"
[[ "$d" =~ ^[0-9.]+$ ]] && res core-mvp1-dig pass "example.com $d" || res core-mvp1-dig fail "$d"
chronyc sources 2>/dev/null | grep -Eq '^\^\*' && res core-mvp1-chrony pass "selected source" || res core-mvp1-chrony fail "no selected source"
st="$(sudo ufw status verbose 2>&1)"
if grep -Fxq 'Status: active' <<<"$st" && grep -Fq 'deny (incoming)' <<<"$st" && grep -Eq '^22/tcp +ALLOW' <<<"$st"; then res core-mvp1-ufw pass "active, deny incoming, ssh allowed"; else res core-mvp1-ufw fail "$(tr '\n' '|' <<<"$st")"; fi
out="$("$HERE/setup-core.sh" 2>&1)"
[ "$(tail -n1 <<<"$out")" = "changes: 0" ] && res core-mvp1-rerun pass "second setup ended changes: 0" || res core-mvp1-rerun fail "$(tail -n3 <<<"$out" | tr '\n' '|')"
exit $rc
