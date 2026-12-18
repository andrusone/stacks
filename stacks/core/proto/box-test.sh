#!/usr/bin/env bash
# Box-only harness: fake zone repo, chrony without clock control, a "client" in a network namespace.
set -uo pipefail
cd "$(dirname "$0")/.."
say() { echo "--- $*"; }
# the container cannot set the clock: run chronyd -x
sudo mkdir -p /etc/systemd/system/chrony.service.d
printf '[Unit]\nConditionVirtualization=\n[Service]\nExecStart=\nExecStart=/usr/sbin/chronyd -n -U -x -u root\n' | sudo tee /etc/systemd/system/chrony.service.d/box.conf >/dev/null
say first run; ./setup-core.sh; echo "rc=$?"
say fake repo
sudo apt-get install -y -qq netcat-openbsd >/dev/null
work=$HOME/zwork; git init -q -b main "$work"
g() { git -C "$work" -c user.email=t@example.invalid -c user.name=t "$@"; }
zonefile() { printf '$TTL 300\n@ IN SOA ns.home.example. a.home.example. 1 3600 600 86400 300\n@ IN NS ns.home.example.\nns IN A 192.168.9.2\nprinter IN A 192.168.9.9\n'; }
zonefile > "$work/db.home.example"; g add -A; g commit -qm one
sudo git clone -q --bare "$work" /srv/zone.git; sudo chmod -R a+rwX /srv/zone.git
g remote add origin /srv/zone.git
sudo git config --system --add safe.directory '*'
git config --global --add safe.directory /srv/zone.git
printf '[url "/srv/zone.git"]\n\tinsteadOf = git@github.com:andrusone/zone.git\n' | sudo tee /var/lib/core/.gitconfig >/dev/null
say second run; ./setup-core.sh; echo "rc=$?"
say third run; ./setup-core.sh
sleep 8
say validate; ./validate-core.sh mvp2; echo "rc=$?"
say ufw; sudo ufw status verbose
say client
sudo ip netns add c && sudo ip link add vh type veth peer name vc && sudo ip link set vc netns c \
 && sudo ip addr add 192.168.77.1/24 dev vh && sudo ip link set vh up \
 && sudo ip netns exec c ip addr add 192.168.77.2/24 dev vc && sudo ip netns exec c ip link set vc up && sudo ip netns exec c ip link set lo up
c() { timeout 20 sudo ip netns exec c "$@" </dev/null; }
n=192.168.77.1
for p in 22 53 853 80 5353 8953; do c nc -zv -w3 $n $p 2>&1; done
for o in "" +tcp +tls; do echo "[$o]"; c dig @$n $o +short printer.home.example; c dig @$n $o cloudflare.com | grep -E 'status|flags:'; done
c dig @$n home.example AXFR | tail -3
c chronyd -Q -t 5 "server $n iburst" 2>&1
say capture
sudo apt-get install -y -qq tcpdump </dev/null >/dev/null 2>&1; command -v tcpdump
sudo timeout -s KILL 8 tcpdump -l -ni any 'dst port 53 or dst port 853' > /tmp/cap 2>/dev/null & sleep 2; c dig @$n +short wwtest1.cloudflare.com; wait; grep -v 'vh\|192.168.77' /tmp/cap | head; grep -c . /tmp/cap
say block 853
sudo ufw deny out 853/tcp; sudo systemctl restart unbound
c dig @$n +time=10 example.org | grep status; c dig @$n +short printer.home.example
sudo ufw delete deny out 853/tcp; sleep 2; sudo systemctl restart unbound; c dig @$n example.org | grep status
say new record
c dig @$n new.home.example | grep status
echo 'new IN A 192.168.9.10' >> "$work/db.home.example"; g commit -qam two; g push -q origin main
sudo systemctl start core-zone-sync.service; c dig @$n +short new.home.example
say broken zone
echo 'bad IN A not-an-address' >> "$work/db.home.example"; g commit -qam bad; g push -q origin main
sudo systemctl start core-zone-sync.service; echo "service rc=$?"; c dig @$n +short new.home.example
./validate-core.sh mvp2 | grep -E 'zone|rerun'
say fixed
sed -i '/^bad /d' "$work/db.home.example"; echo 'fixed IN A 192.168.9.11' >> "$work/db.home.example"; g commit -qam fix; g push -q origin main
sudo systemctl start core-zone-sync.service; c dig @$n +short fixed.home.example
say unreachable repo and service restart
sudo mv /srv/zone.git /srv/gone; sudo systemctl restart named unbound; sudo systemctl start core-zone-sync.service; echo "rc=$?"; c dig @$n +short printer.home.example; c dig @$n +short cloudflare.com; sudo mv /srv/gone /srv/zone.git
say timer; systemctl list-timers core-zone-sync.timer --no-pager
