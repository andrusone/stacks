#!/usr/bin/env bash
# MON-FR-07 (ST476): which targets in config.yaml this VM can reach. Prints one line per URL:
# "reach  <host>:<port>  ok", "... unreachable from here (timeout)" or "... refused", then a summary.
# Always exits 0 when it could read the config: a VM may legitimately not see everything, so this is a note.
# REACH_CONFIG overrides the config path (the test uses a fixture). Needs nc, ping, ip and timeout.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CONFIG="${REACH_CONFIG:-$HERE/../config.yaml}"
[ -r "$CONFIG" ] || { echo "error: reach: cannot read $CONFIG" >&2; exit 1; }

# Each url: value, with its quotes and trailing blanks removed.
urls() { grep -oE "url: *'?[^',}]+" "$CONFIG" | sed -E "s/^url: *'?//; s/ +$//"; }

# probe HOST PORT: ok, refused or timeout, from this VM.
probe() {
  local err; err="$(mktemp)"
  if timeout 5 nc -z -w 3 "$1" "$2" < /dev/null 2> "$err"; then rm -f "$err"; echo ok; return; fi
  if grep -qi refused "$err"; then echo refused; else echo timeout; fi
  rm -f "$err"
}

total=0; reachable=0
while read -r u; do
  [ -n "$u" ] || continue
  total=$((total + 1))
  case "$u" in
    icmp://*) host="${u#icmp://}"; host="${host%%/*}"; port=icmp
      if timeout 5 ping -c1 -W2 "$host" < /dev/null > /dev/null 2>&1; then res=ok; else res=timeout; fi ;;
    *://*) rest="${u#*://}"; hostport="${rest%%/*}"; host="${hostport%%:*}"
      case "$hostport" in *:*) port="${hostport#*:}" ;; *) port=$([ "${u%%://*}" = https ] && echo 443 || echo 80) ;; esac
      res="$(probe "$host" "$port")" ;;
    *) host="${u%%/*}"; port=53; res="$(probe "$host" "$port")" ;;  # a bare address is a DNS server
  esac
  case "$res" in
    ok) echo "reach  $host:$port  ok"; reachable=$((reachable + 1)) ;;
    refused) echo "reach  $host:$port  refused" ;;
    *) echo "reach  $host:$port  unreachable from here (timeout)" ;;
  esac
done < <(urls)

# The VM's own address and subnet: the first global IPv4 address, with its network address.
cidr="$(ip -4 -o addr show scope global 2> /dev/null | awk '{print $4; exit}')"
where="unknown"
if [ -n "$cidr" ]; then
  IFS=./ read -r a b c d p <<< "$cidr"
  net=$(( (a << 24 | b << 16 | c << 8 | d) & (0xffffffff << (32 - p)) & 0xffffffff ))
  where="$cidr, subnet $((net >> 24 & 255)).$((net >> 16 & 255)).$((net >> 8 & 255)).$((net & 255))/$p"
fi
echo "$reachable of $total targets reachable from this VM ($where)"
exit 0
