#!/usr/bin/env bash
# MVP1 core setup: bind9, bind9-utils, unbound, chrony, ufw from Ubuntu packages.
# Unbound 127.0.0.1:53, BIND 127.0.0.1:5353, systemd-resolved untouched. Asks for nothing but sudo.
# Reruns change nothing and end "changes: 0". Usage: setup-core.sh
set -euo pipefail

changes=0
note() { echo "$*"; changes=$((changes + 1)); }
[ "$(id -u)" -ne 0 ] || { echo "error: run as your own user; setup asks for sudo itself" >&2; exit 1; }
sudo -v
export DEBIAN_FRONTEND=noninteractive

# write_file DEST MODE: stdin becomes DEST when different; returns 0 when written
write_file() {
  local dst="$1" tmp; tmp="$(mktemp)"; cat > "$tmp"
  if sudo cmp -s "$tmp" "$dst" 2>/dev/null; then rm -f "$tmp"; return 1; fi
  sudo install -D -m "$2" "$tmp" "$dst"; rm -f "$tmp"; return 0
}
fail_unit() { # show the service's own error
  { sudo systemctl status "$1" --no-pager -l 2>&1 | tail -n 15; sudo journalctl -u "$1" -n 20 --no-pager -o cat 2>&1; } >&2
  echo "error: $1 did not start" >&2; exit 1
}

# packages
missing=()
for p in bind9 bind9-utils bind9-dnsutils unbound chrony ufw; do
  [ "$(dpkg-query -W -f '${Status}' "$p" 2>/dev/null || true)" = "install ok installed" ] || missing+=("$p")
done
if [ ${#missing[@]} -gt 0 ]; then
  sudo apt-get update -qq >/dev/null || { echo "error: apt-get update failed" >&2; exit 1; }
  sudo apt-get install -y -qq "${missing[@]}" >/dev/null || { echo "error: apt-get install ${missing[*]} failed" >&2; exit 1; }
  note "done: install ${missing[*]}"
fi

# BIND: authoritative only, 127.0.0.1:5353, no IPv6, no recursion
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
then
  sudo named-checkconf || { echo "error: named-checkconf failed" >&2; exit 1; }
  note "done: write /etc/bind/named.conf.options"; bind_restart=1
fi
# named must not use IPv6 sockets either
if ! grep -q '^OPTIONS=.*-4' /etc/default/named 2>/dev/null; then
  sudo sed -i 's/^OPTIONS=.*/OPTIONS="-u bind -4"/' /etc/default/named
  note "done: named runs IPv4 only"; bind_restart=1
fi
# Unbound: validating resolver on 127.0.0.1:53; the package's file sets the root trust anchor
if write_file /etc/unbound/unbound.conf.d/core.conf 0644 <<'CONF'
server:
	interface: 127.0.0.1
	port: 53
	do-ip6: no
	do-not-query-localhost: no
	access-control: 127.0.0.0/8 allow
	access-control: 0.0.0.0/0 refuse
CONF
then
  sudo unbound-checkconf >/dev/null || { echo "error: unbound-checkconf failed" >&2; exit 1; }
  note "done: write /etc/unbound/unbound.conf.d/core.conf"; unbound_restart=1
fi

# units: enabled and active; reset failed ones; restart where config changed
for u in named unbound chrony; do
  sudo systemctl reset-failed "$u" 2>/dev/null || true
  if ! sudo systemctl is-enabled --quiet "$u"; then sudo systemctl enable "$u" >/dev/null 2>&1; note "done: enable $u"; fi
done
if [ "${bind_restart:-0}" = 1 ]; then sudo systemctl restart named || fail_unit named; note "done: restart named"; fi
if [ "${unbound_restart:-0}" = 1 ]; then
  # the package may have started unbound on its default addresses; restart takes the new config
  sudo systemctl restart unbound || fail_unit unbound; note "done: restart unbound"
fi
for u in named unbound chrony; do
  if ! sudo systemctl is-active --quiet "$u"; then sudo systemctl start "$u" || fail_unit "$u"; note "done: start $u"; fi
done
# chrony can sit unsynced after the first apply: restart once when no source is resolved,
# only in the run that installed chrony (a rerun never restarts it)
chrony_installed=0
case " ${missing[*]} " in *" chrony "*) chrony_installed=1 ;; esac
if [ "$chrony_installed" = 1 ] && ! chronyc sources 2>/dev/null | grep -Eq '^\^[*+-]'; then
  sleep 5
  if ! chronyc sources 2>/dev/null | grep -Eq '^\^[*+-]'; then
    sudo systemctl restart chrony || fail_unit chrony
    note "done: restart chrony (no selected source)"
  fi
fi

# firewall: ssh first, then deny incoming, then enable
st="$(sudo ufw status verbose 2>&1 || true)"
if ! grep -Eq '^22/tcp +ALLOW' <<<"$st"; then sudo ufw allow 22/tcp >/dev/null; note "done: ufw allow 22/tcp"; fi
if ! grep -Fq 'deny (incoming)' <<<"$st"; then sudo ufw default deny incoming >/dev/null; note "done: ufw default deny incoming"; fi
if ! grep -Fxq 'Status: active' <<<"$st"; then sudo ufw --force enable >/dev/null; note "done: ufw enable"; fi

echo "changes: $changes"
