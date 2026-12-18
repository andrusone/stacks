#!/usr/bin/env bash
# Core node: DNS (Unbound on 53 and 853, BIND on 127.0.0.1:5353) and time (chrony) for the LAN.
# Asks for nothing but sudo. A rerun changes nothing and ends "changes: 0". Usage: setup-core.sh
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
LAN="10.0.0.0/8 172.16.0.0/12 192.168.0.0/16"
changes=0
note() { echo "$*"; changes=$((changes + 1)); }
[ "$(id -u)" -ne 0 ] || { echo "error: run as your own user; setup asks for sudo itself" >&2; exit 1; }
sudo -v
export DEBIAN_FRONTEND=noninteractive

# write_file DEST MODE: stdin becomes DEST when different; returns 0 when written
write_file() {
  local dst="$1" tmp; tmp="$(mktemp)"; cat > "$tmp"
  if sudo cmp -s "$tmp" "$dst" 2>/dev/null; then rm -f "$tmp"; return 1; fi
  sudo install -D -m "$2" "$tmp" "$dst"; rm -f "$tmp"; note "done: write $dst"
}
fail_unit() {
  { sudo systemctl status "$1" --no-pager -l 2>&1 | tail -n 15; sudo journalctl -u "$1" -n 20 --no-pager -o cat 2>&1; } >&2
  echo "error: $1 did not start" >&2; exit 1
}

missing=()
for p in bind9 bind9-utils bind9-dnsutils unbound chrony ufw git openssh-client openssl ca-certificates; do
  [ "$(dpkg-query -W -f '${Status}' "$p" 2>/dev/null || true)" = "install ok installed" ] || missing+=("$p")
done
if [ ${#missing[@]} -gt 0 ]; then
  sudo apt-get update -qq >/dev/null || { echo "error: apt-get update failed" >&2; exit 1; }
  sudo apt-get install -y -qq "${missing[@]}" >/dev/null || { echo "error: apt-get install ${missing[*]} failed" >&2; exit 1; }
  note "done: install ${missing[*]}"
fi

# resolved's stub holds 127.0.0.53:53, which blocks Unbound on 0.0.0.0:53
if write_file /etc/systemd/resolved.conf.d/core.conf 0644 <<'CONF'
[Resolve]
DNSStubListener=no
CONF
then sudo systemctl restart systemd-resolved || fail_unit systemd-resolved; fi
if [ "$(readlink /etc/resolv.conf)" != /run/systemd/resolve/resolv.conf ]; then
  if sudo ln -sfn /run/systemd/resolve/resolv.conf /etc/resolv.conf; then note "done: link /etc/resolv.conf"; fi
fi

named_re=0 unbound_re=0 chrony_re=0
if write_file /etc/bind/named.conf.options 0644 <<'CONF'
controls { };
options {
	directory "/var/cache/bind";
	listen-on port 5353 { 127.0.0.1; };
	listen-on-v6 { none; };
	recursion no;
	allow-transfer { none; };
};
CONF
then named_re=1; fi
if ! grep -q '^OPTIONS=.*-4' /etc/default/named; then
  sudo sed -i 's/^OPTIONS=.*/OPTIONS="-u bind -4"/' /etc/default/named; note "done: named runs IPv4 only"; named_re=1
fi

if ! sudo test -s /etc/unbound/tls/server.pem; then
  sudo install -d -m 755 /etc/unbound/tls
  sudo openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 36500 -subj "/CN=$(hostname)" \
    -keyout /etc/unbound/tls/server.key -out /etc/unbound/tls/server.pem 2>/dev/null
  sudo chgrp unbound /etc/unbound/tls/server.key; sudo chmod 640 /etc/unbound/tls/server.key
  note "done: make the DNS over TLS certificate"; unbound_re=1
fi
if write_file /etc/unbound/unbound.conf.d/core.conf 0644 < <(
  cat <<'CONF'
server:
	interface: 0.0.0.0
	interface: 0.0.0.0@853
	tls-port: 853
	tls-service-key: /etc/unbound/tls/server.key
	tls-service-pem: /etc/unbound/tls/server.pem
	tls-cert-bundle: /etc/ssl/certs/ca-certificates.crt
	do-ip6: no
	do-not-query-localhost: no
	access-control: 0.0.0.0/0 refuse
	access-control: 127.0.0.0/8 allow
CONF
  for n in $LAN; do printf '\taccess-control: %s allow\n' "$n"; done
  cat <<'CONF'
forward-zone:
	name: "."
	forward-tls-upstream: yes
	forward-addr: 1.1.1.1@853#cloudflare-dns.com
	forward-addr: 1.0.0.1@853#cloudflare-dns.com
CONF
); then unbound_re=1; fi

# time: Cloudflare with NTS is the only source
if grep -Eq '^(pool|server|peer|sourcedir) ' /etc/chrony/chrony.conf; then
  sudo sed -i -E 's/^(pool|server|peer|sourcedir) /#core# &/' /etc/chrony/chrony.conf; note "done: drop other time sources"; chrony_re=1
fi
if write_file /etc/chrony/conf.d/core.conf 0644 < <(
  echo "server time.cloudflare.com iburst nts"
  for n in $LAN; do echo "allow $n"; done
); then chrony_re=1; fi

for u in named unbound chrony; do
  sudo systemctl reset-failed "$u" 2>/dev/null || true
  if ! sudo systemctl is-enabled --quiet "$u"; then sudo systemctl enable "$u" >/dev/null 2>&1; note "done: enable $u"; fi
done
for u in named unbound chrony; do
  re="${u}_re"
  if [ "${!re}" = 1 ]; then sudo systemctl restart "$u" || fail_unit "$u"; note "done: restart $u"
  elif ! sudo systemctl is-active --quiet "$u"; then sudo systemctl start "$u" || fail_unit "$u"; note "done: start $u"; fi
done

# firewall: add the LAN rules first, then remove every other rule
want=()
for n in $LAN; do
  for pp in 22/tcp 53/udp 53/tcp 853/tcp 123/udp; do want+=("allow from $n to any port ${pp%/*} proto ${pp#*/}"); done
done
added="$(sudo ufw show added | sed -n 's/^ufw //p')"
for r in "${want[@]}"; do
  grep -Fxq "$r" <<<"$added" || { sudo ufw $r >/dev/null; note "done: ufw $r"; }
done
while IFS= read -r r; do
  [ -n "$r" ] || continue
  printf '%s\n' "${want[@]}" | grep -Fxq "$r" || { sudo ufw delete $r >/dev/null; note "done: ufw delete $r"; }
done <<<"$added"
st="$(sudo ufw status verbose)"
if ! grep -Fq 'deny (incoming)' <<<"$st"; then sudo ufw default deny incoming >/dev/null; note "done: ufw default deny incoming"; fi
if ! grep -Fxq 'Status: active' <<<"$st"; then sudo ufw --force enable >/dev/null; note "done: ufw enable"; fi

# zone: own user, own read-only deploy key
if ! getent passwd corezone >/dev/null; then
  sudo useradd --system --home-dir /var/lib/core --shell /usr/sbin/nologin corezone; note "done: add user corezone"
fi
if ! sudo test -d /var/lib/core; then sudo install -d -o corezone -g corezone -m 755 /var/lib/core; note "done: make /var/lib/core"; fi
if ! sudo test -f /var/lib/core/deploy-key; then
  sudo runuser -u corezone -- ssh-keygen -q -t ed25519 -N '' -C "core-$(hostname)" -f /var/lib/core/deploy-key; note "done: make the deploy key"
fi
write_file /usr/local/lib/core/zone-sync 0755 < "$HERE/zone-sync.sh" || true
units=0
if write_file /etc/systemd/system/core-zone-sync.service 0644 <<'CONF'
[Unit]
Description=Pull andrusone/zone and serve the zones that pass the check
Wants=network-online.target
After=network-online.target named.service unbound.service
[Service]
Type=oneshot
ExecStart=/usr/local/lib/core/zone-sync
CONF
then units=1; fi
if write_file /etc/systemd/system/core-zone-sync.timer 0644 <<'CONF'
[Unit]
Description=Pull the zone every 2 minutes
[Timer]
OnBootSec=30s
OnUnitInactiveSec=2min
[Install]
WantedBy=timers.target
CONF
then units=1; fi
[ "$units" = 0 ] || sudo systemctl daemon-reload
if ! sudo systemctl is-enabled --quiet core-zone-sync.timer || ! sudo systemctl is-active --quiet core-zone-sync.timer; then
  sudo systemctl enable --now core-zone-sync.timer >/dev/null 2>&1; note "done: enable core-zone-sync.timer"
fi

rc=0
out="$(sudo /usr/local/lib/core/zone-sync)" || rc=$?
if [ -n "$out" ]; then note "done: zones $out"; fi
if [ "$rc" = 2 ]; then
  echo
  echo "Add this read-only deploy key to github.com/andrusone/zone (Settings, Deploy keys), then run setup-core.sh again:"
  sudo cat /var/lib/core/deploy-key.pub
  echo
elif [ "$rc" != 0 ]; then echo "error: a zone file is broken (above)" >&2; exit 1
fi
echo "changes: $changes"
