#!/usr/bin/env bash
# Root. Pulls andrusone/zone and serves every db.<zone> file in it that passes named-checkzone.
# A file that fails keeps its last good copy; the reason is left in /var/lib/core/zone-error.
set -uo pipefail
url=git@github.com:andrusone/zone.git
home=/var/lib/core repo=/var/lib/core/zone live=/var/lib/bind/core err=/var/lib/core/zone-error
exec 9>/run/core-zone-sync.lock; flock 9
as_zone() { runuser -u corezone -- env HOME="$home" GIT_TERMINAL_PROMPT=0 \
  GIT_SSH_COMMAND="ssh -i $home/deploy-key -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$home/known_hosts" "$@"; }

pulled=1
if [ -d "$repo/.git" ]; then
  { as_zone timeout 60 git -C "$repo" fetch -q origin HEAD && as_zone git -C "$repo" reset -q --hard FETCH_HEAD; } || pulled=0
else
  as_zone timeout 60 git clone -q "$url" "$repo" || pulled=0
fi
[ "$pulled" = 1 ] || echo "warning: cannot pull $url; serving the last good zones" >&2
[ -d "$repo/.git" ] || exit 2

install -d -m 755 "$live"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
: > "$tmp/err"; changed=()
shopt -s nullglob
files=("$repo"/db.*)
[ ${#files[@]} -gt 0 ] || echo "no db.<zone> file in the repository" >> "$tmp/err"
for f in "${files[@]}"; do
  name="${f##*/}"; z="${name#db.}"
  [[ "$z" =~ ^[A-Za-z0-9._-]+$ ]] && [ -f "$f" ] && [ ! -L "$f" ] || { echo "$name: not a usable zone file name" >> "$tmp/err"; continue; }
  cp "$f" "$tmp/$name"
  if ! out="$(cd "$tmp" && named-checkzone "$z" "$name" 2>&1)"; then
    echo "$name: $(tr '\n' ' ' <<<"$out")" >> "$tmp/err"; continue
  fi
  cmp -s "$tmp/$name" "$live/$name" || { install -m 644 "$tmp/$name" "$live/$name"; changed+=("$z"); }
done
# a zone deleted from the repository stops being served
if [ ${#files[@]} -gt 0 ]; then
  for f in "$live"/db.*; do [ -e "$repo/${f##*/}" ] || { rm -f "$f"; changed+=("${f##*/db.}"); }; done
fi

: > "$tmp/named"; echo "server:" > "$tmp/unbound"; : > "$tmp/stubs"
for f in "$live"/db.*; do
  z="${f##*/db.}"
  printf 'zone "%s" { type primary; file "%s"; };\n' "$z" "$f" >> "$tmp/named"
  printf '\tdomain-insecure: "%s"\n\tprivate-domain: "%s"\n' "$z" "$z" >> "$tmp/unbound"
  [[ "$z" != *.in-addr.arpa ]] || printf '\tlocal-zone: "%s." nodefault\n' "$z" >> "$tmp/unbound"
  printf 'stub-zone:\n\tname: "%s"\n\tstub-addr: 127.0.0.1@5353\n' "$z" >> "$tmp/stubs"
done
cat "$tmp/stubs" >> "$tmp/unbound"

named_re=0 unbound_re=0
cmp -s "$tmp/named" /etc/bind/named.conf.local || { install -m 644 "$tmp/named" /etc/bind/named.conf.local; named_re=1; }
cmp -s "$tmp/unbound" /etc/unbound/unbound.conf.d/core-zones.conf || { install -m 644 "$tmp/unbound" /etc/unbound/unbound.conf.d/core-zones.conf; unbound_re=1; }
if [ ${#changed[@]} -gt 0 ] || [ "$named_re" = 1 ]; then systemctl restart named; fi
if [ "$unbound_re" = 1 ]; then systemctl restart unbound
else for z in "${changed[@]}"; do unbound-control flush_zone "$z" >/dev/null || systemctl restart unbound; done; fi
[ ${#changed[@]} -eq 0 ] || echo "changed: ${changed[*]}"

install -m 644 "$tmp/err" "$err"
if [ -s "$err" ]; then sed 's/^/error: /' "$err" >&2; exit 1; fi
exit 0
