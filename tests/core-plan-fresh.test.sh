#!/usr/bin/env bash
# CORE-FR-08 (ST434): the core stack's whole install plan on a fresh machine (no zone copy yet), with a local bare zone repo as CORE_ZONE_URL.
# Root commands and tools are stubs, and CORE_ROOT is a temp folder, so nothing on the real system is touched.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

export CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="$T/bin/rootcmd" STUB_DIR="$T"
mkdir -p "$T/bin" "$T/root"
# ST450: a host with AppArmor, so 20-bind has the named profile to write the zone line into.
mkdir -p "$T/root/etc/apparmor.d" && : > "$T/root/etc/apparmor.d/usr.sbin.named"
: > "$T/calls"
printf '#!/usr/bin/env bash\necho "root $*" >> "$STUB_DIR/calls"\nexec "$@"\n' > "$T/bin/rootcmd"
printf '#!/usr/bin/env bash\necho "dpkg-query $*" >> "$STUB_DIR/calls"\nexit 1\n' > "$T/bin/dpkg-query"
# ST460: a fresh node's ufw is inactive with default allow, so the plan adds the default and the enable.
printf '#!/usr/bin/env bash\necho "ufw $*" >> "$STUB_DIR/calls"\necho "Status: inactive"\necho "Default: allow (incoming), allow (outgoing)"\n' > "$T/bin/ufw"
for tool in named-checkconf named-checkzone unbound-checkconf systemctl apparmor_parser; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$STUB_DIR/calls"\n' "$tool" > "$T/bin/$tool"
done
# ST550: 02-limits reads this node's addresses and the default route from ip, pings the gateway, and reads the DNS servers from resolvectl.
# Stubs of a good node: the gateway answers, and DNS is not this node, so the real gateway check never runs here.
printf '#!/usr/bin/env bash\ncase "$*" in *route*) echo "default via 10.10.0.1 dev eth0" ;; *addr*) echo "2: eth0    inet 10.10.0.2/16 brd 10.10.255.255 scope global eth0" ;; esac\n' > "$T/bin/ip"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/ping"
printf '#!/usr/bin/env bash\necho "Link 2 (eth0): 1.1.1.1 9.9.9.9"\n' > "$T/bin/resolvectl"
chmod +x "$T"/bin/*
export PATH="$T/bin:$PATH"

# The zone lives in a local bare repository, the origin CORE_ZONE_URL names.
ZONE_FILE=db.core.andrusonline.com
git init -q --bare "$T/zone.git"
git init -q "$T/src"
printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2' > "$T/src/$ZONE_FILE"
git -C "$T/src" add "$ZONE_FILE"
git -C "$T/src" -c user.name=test -c user.email=test@example.invalid commit -q -m zone
git -C "$T/src" push -q "$T/zone.git" HEAD:refs/heads/main
printf 'CORE_ROLE=primary\nCORE_PEER=10.10.0.3\nCORE_ZONE_URL=%s\nCORE_LAN=10.10.0.0/16\nCORE_ADMIN=10.10.0.9\nCORE_ADDR=10.10.0.2\n' "$T/zone.git" > "$CORE_ENV"
# ST542: the zone-sync timer needs its deploy key to exist (45-zone-timer); a placeholder file stands in for the registered key.
: > "$T/deploy-key" && printf 'CORE_DEPLOY_KEY=%s\n' "$T/deploy-key" >> "$CORE_ENV"

# (1) The whole plan exits 0, names every step's change (ST440: the zone owner and group bind), and ends with changes: 24 on its last line (ST442: the unbound stop counts; ST450: the AppArmor line counts; ST591: the transfer port from CORE_PEER counts).
out="$(bash "$STEP" plan)" || fail "the core plan did not exit 0"
for line in 'would: clone ' 'would: copy db.core.andrusonline.com to' 'would: install bind9' 'would: install bind9-utils' \
  'would: install unbound' 'would: install chrony' 'would: give ' 'would: add bind to group core' 'would: write /etc/bind/named.conf.options' 'would: apparmor: allow named to read the zone folder' 'would: restart named' \
  'would: stop unbound' 'would: write /etc/unbound/unbound.conf.d/core.conf' 'would: restart unbound' 'chrony/conf.d/core.conf, then restart chrony' \
  'would: allow 53/tcp from 10.10.0.0/16' 'would: allow 5354/tcp from 10.10.0.3' 'would: allow 22/tcp from 10.10.0.9' 'would: set ufw default deny incoming' 'would: enable ufw' \
  'would: write the zone-sync units, then enable core-zone-sync.timer'; do
  grep -Fq "$line" <<< "$out" || fail "plan has no line: $line"
done
[ "$(tail -n 1 <<< "$out")" = "changes: 24" ] || fail "plan does not end changes: 24 (got: $(tail -n 1 <<< "$out"))"

# (2) The plan changes nothing: no file under the root, and no named, unbound or checkconf call.
[ -z "$(find "$T/root" -mindepth 1 -not -path "$T/root/etc" -not -path "$T/root/etc/apparmor.d" -not -path "$T/root/etc/apparmor.d/usr.sbin.named")" ] || fail "plan created a file under the root"
grep -q 'systemctl' "$T/calls" && fail "plan ran systemctl"
grep -Eq '^(named|unbound)-checkconf' "$T/calls" && fail "plan ran a config check"

# (3) With no zone origin in the env, no zone can ever arrive: plan and apply of 20-bind and 30-unbound stop with the zone error.
grep -v '^CORE_ZONE_URL=' "$CORE_ENV" > "$T/nourl.env"
for step in 20-bind 30-unbound; do
  if CORE_ENV="$T/nourl.env" bash "$ROOT/stacks/core/install.d/$step" plan > /dev/null 2> "$T/err"; then fail "$step plan passed with no zone origin"; fi
  grep -Fq 'no zone file' "$T/err" || fail "$step plan did not say no zone file"
  if bash "$ROOT/stacks/core/install.d/$step" apply > /dev/null 2> "$T/err"; then fail "$step apply passed with no zone copy"; fi
  grep -Fq 'no zone file' "$T/err" || fail "$step apply did not say no zone file"
done

# (4) ST456: an empty machine (CORE_ROOT with no files) and no named or unbound checker yet: the whole plan still exits 0 and ends with its change count.
for tool in named-checkzone named-checkconf unbound-checkconf; do mv "$T/bin/$tool" "$T/bin/$tool.off"; done
empty="$T/empty"; mkdir -p "$empty"
out="$(CORE_ROOT="$empty" bash "$STEP" plan)" || fail "the empty-machine plan did not exit 0 with the checkers absent"
[ "$(tail -n 1 <<< "$out")" = "changes: 23" ] || fail "the empty-machine plan does not end changes: 23 (got: $(tail -n 1 <<< "$out"))"
for tool in named-checkzone named-checkconf unbound-checkconf; do mv "$T/bin/$tool.off" "$T/bin/$tool"; done

# (5) ST456: a half-finished apply (the zone copied and its folders there, no package, so no named, unbound or ufw checker): the whole plan still exits 0, names each unchecked file, writes nothing and ends with its change count.
half="$T/half"; mkdir -p "$half/svr/core/data/zone" "$half/etc/bind" "$half/etc/unbound/unbound.conf.d"
cp "$T/src/$ZONE_FILE" "$half/svr/core/data/zone/$ZONE_FILE"
for tool in named-checkzone named-checkconf unbound-checkconf ufw; do mv "$T/bin/$tool" "$T/bin/$tool.off"; done
# The checkers and ufw may be installed on this host (ufw in /usr/sbin, the checkers in /usr/bin), so PATH is a farm of every other tool: they are absent, as on a fresh node.
farm() { local d f n; mkdir -p "$T/farm"; for d in ${PATH//:/ }; do for f in "$d"/*; do n=${f##*/}; case " $* " in *" $n "*) continue ;; esac; if [ -x "$f" ] && [ ! -e "$T/farm/$n" ]; then ln -s "$f" "$T/farm/$n"; fi; done; done; }
farm named-checkzone named-checkconf unbound-checkconf ufw
# The installer creates the core user before the steps run (the Go installer's plan, not these steps), so the user exists here: getent answers for it.
printf '#!/usr/bin/env bash\ncase "$*" in "passwd core") exit 0 ;; "group core") echo "core:x:990:" ;; *) exit 2 ;; esac\n' > "$T/bin/getent"
chmod +x "$T/bin/getent"
out="$(PATH="$T/bin:$T/farm" CORE_ROOT="$half" bash "$STEP" plan)" || fail "the half-finished plan did not exit 0 with the checkers absent"
for note in 'note: named-checkzone is not installed yet' 'note: unbound-checkconf is not installed yet' 'note: ufw is not installed yet'; do
  grep -Fq "$note" <<< "$out" || fail "the half-finished plan did not print: $note"
done
[ ! -e "$half/etc/bind/named.conf.options" ] && [ ! -e "$half/etc/unbound/unbound.conf.d/core.conf" ] || fail "the half-finished plan wrote a config file"
[ "$(tail -n 1 <<< "$out")" = "changes: 23" ] || fail "the half-finished plan does not end changes: 23 (got: $(tail -n 1 <<< "$out"))"
for tool in named-checkzone named-checkconf unbound-checkconf ufw; do mv "$T/bin/$tool.off" "$T/bin/$tool"; done

echo "ok: core-plan-fresh.test"
