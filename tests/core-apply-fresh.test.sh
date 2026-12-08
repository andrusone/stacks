#!/usr/bin/env bash
# CORE-FR-06 (ST437): the core's whole apply on a fresh machine, through the real install runner. 05-zone copies the zone before 20-bind needs it,
# though named-checkzone (bind9-utils) only comes from 10-packages. Root commands and tools are stubs in a temp folder; nothing real is touched.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
RUNNER="$ROOT/stacks/core/install"
T="$(mktemp -d)"
trap 'chmod u+rwx "$T/root/svr/core/data" 2> /dev/null; rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

export CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="$T/bin/rootcmd" STUB_DIR="$T"
mkdir -p "$T/bin" "$T/sys" "$T/tools" "$T/root"
# $T/sys links every system tool except the bind ones, so named-checkzone and unbound-checkconf are absent until apt-get installs them.
for d in /usr/bin /bin; do
  for f in "$d"/*; do
    case "$(basename "$f")" in named-* | unbound-*) ;; *) ln -sf "$f" "$T/sys/" ;; esac
  done
done
export PATH="$T/bin:$T/sys"

# stub <file> <body>: an executable that runs body (plain shell, reads its arguments as "$@").
stub() { printf '%s\n' '#!/usr/bin/env bash' "$2" > "$1"; chmod +x "$1"; }
# On a host the core folder is owned by core, mode 750, so the invoking user cannot see inside it. Here it is mode 000 for this user;
# rootcmd (standing in for sudo) opens it only while its command runs. A step that tests or reads it without root sees nothing, as on the host.
DATA="$CORE_ROOT/svr/core/data"
mkdir -p "$DATA" && chmod 000 "$DATA"
export STUB_DATA="$DATA"
stub "$T/bin/rootcmd" 'chmod u+rwx "$STUB_DATA" 2> /dev/null; "$@"; rc=$?; chmod 000 "$STUB_DATA" 2> /dev/null; exit $rc'
# The bind user exists once bind9 is installed; chown refuses an unknown user as the host does. zone-owner and core-members hold what chown and usermod set (ST440).
stub "$T/bin/getent" 'case "$*" in "passwd bind") grep -qx bind9 "$STUB_DIR/installed" 2> /dev/null ;; "group core") echo "core:x:990:$(cat "$STUB_DIR/core-members" 2> /dev/null)" ;; *) exit 2 ;; esac'
stub "$T/bin/chown" '[ "$1" = bind ] || exit 0; getent passwd bind > /dev/null || { echo "chown: invalid user: bind" >&2; exit 1; }; echo bind > "$STUB_DIR/zone-owner"'
stub "$T/bin/stat" 'case "$*" in "-c %U "*) cat "$STUB_DIR/zone-owner" 2> /dev/null || echo root ;; *) exec /usr/bin/stat "$@" ;; esac'
stub "$T/bin/usermod" '[ "$1 $2" = "-aG core" ] && printf %s "$3" > "$STUB_DIR/core-members"'
stub "$T/bin/dpkg-query" 'grep -qx "${!#}" "$STUB_DIR/installed" 2> /dev/null && echo "install ok installed" || exit 1'
stub "$T/bin/apt-get" '[ "$1" = install ] || exit 0; for a in "${@:2}"; do case "$a" in -*) ;; *) echo "$a" >> "$STUB_DIR/installed" ;; esac; done; cp "$STUB_DIR"/tools/* "$STUB_DIR/bin/"'
# ST460: ufw keeps its state: inactive with default allow on a fresh machine, until enable and default deny run.
stub "$T/bin/ufw" 'case "$1 $2" in "status verbose") echo "Status: $(cat "$STUB_DIR/ufw.state" 2> /dev/null || echo inactive)"; echo "Default: $(cat "$STUB_DIR/ufw.policy" 2> /dev/null || echo allow) (incoming), allow (outgoing)"; cat "$STUB_DIR/ufw.rules" 2> /dev/null || true ;; "--force enable") echo active > "$STUB_DIR/ufw.state" ;; "default deny") echo deny > "$STUB_DIR/ufw.policy" ;; *) echo "$7/$9 ALLOW $3" >> "$STUB_DIR/ufw.rules" ;; esac'
stub "$T/bin/systemctl" '[ "$*" = "enable --now core-zone-sync.timer" ] && { mkdir -p "$CORE_ROOT/etc/systemd/system/timers.target.wants"; ln -sfn ../core-zone-sync.timer "$CORE_ROOT/etc/systemd/system/timers.target.wants/core-zone-sync.timer"; }; exit 0'
# ST459: chronyc is on this host's PATH; a stub source keeps 40-chrony from restarting chrony on the host's real chrony state.
stub "$T/bin/chronyc" "echo '^* ntp.example.net 2 6 377 12 +1ms'"
# ST550: 02-limits reads this node's addresses and the default route from ip, pings the gateway, and reads the DNS servers from resolvectl.
# Stubs of a good node: the gateway answers, and DNS is not this node, so the real gateway check never runs here.
stub "$T/bin/ip" 'case "$*" in *route*) echo "default via 10.10.0.1 dev eth0" ;; *addr*) echo "2: eth0    inet 10.10.0.2/16 brd 10.10.255.255 scope global eth0" ;; esac'
stub "$T/bin/ping" 'exit 0'
stub "$T/bin/resolvectl" 'echo "Link 2 (eth0): 1.1.1.1 9.9.9.9"'
for t in named-checkconf named-checkzone unbound-checkconf; do stub "$T/tools/$t" 'exit 0'; done
# ST450: AppArmor is on this host: the named profile exists; apparmor_parser is a stub, so no real profile loads.
stub "$T/bin/apparmor_parser" 'echo "apparmor_parser $*" >> "$STUB_DIR/calls"'
mkdir -p "$CORE_ROOT/etc/apparmor.d" && : > "$CORE_ROOT/etc/apparmor.d/usr.sbin.named"

# The zone lives in a local bare repository, the origin CORE_ZONE_URL names.
ZONE=db.core.andrusonline.com
git init -q --bare "$T/zone.git"
git --git-dir="$T/zone.git" symbolic-ref HEAD refs/heads/main
git init -q "$T/src"
printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2' > "$T/src/$ZONE"
git -C "$T/src" add "$ZONE"
git -C "$T/src" -c user.name=test -c user.email=test@example.invalid commit -q -m zone
git -C "$T/src" push -q "$T/zone.git" HEAD:refs/heads/main
printf 'CORE_ROLE=primary\nCORE_PEER=10.10.0.3\nCORE_ZONE_URL=%s\nCORE_LAN=10.10.0.0/16\nCORE_ADMIN=10.10.0.9\nCORE_ADDR=10.10.0.2\n' "$T/zone.git" > "$CORE_ENV"
# ST542: the zone-sync timer needs its deploy key to exist (45-zone-timer); a placeholder file stands in for the registered key.
: > "$T/deploy-key" && printf 'CORE_DEPLOY_KEY=%s\n' "$T/deploy-key" >> "$CORE_ENV"

# line_of <text> <output>: the first line number of a line that is exactly text, or nothing.
line_of() { grep -nFx "$1" <<< "$2" | head -n 1 | cut -d: -f1; }

# (1) A fresh apply exits 0, says named-checkzone is missing in one line, copies the zone before 20-bind writes its config, and every step shows done.
[ ! -e "$T/installed" ] || fail "fixture: bind packages already installed"
out="$(bash "$RUNNER" apply)" || { printf '%s\n' "$out" >&2; fail "fresh apply exited non-zero"; }
grep -q '^note: named-checkzone is not installed' <<< "$out" || fail "05-zone did not say named-checkzone is missing"
copy="$(line_of "done: copy $ZONE to $CORE_ROOT/svr/core/data/zone" "$out")"
bind="$(line_of 'done: write /etc/bind/named.conf.options' "$out")"
[ -n "$copy" ] || fail "fresh apply did not copy the zone"
[ -n "$bind" ] || fail "fresh apply did not write the BIND config"
[ "$copy" -lt "$bind" ] || fail "the zone was copied after 20-bind ran"
for line in 'done: clone ' 'done: install bind9-utils' 'done: restart named' 'done: restart unbound' 'done: apparmor: allow named to read the zone folder' \
  'done: allow 53/tcp from 10.10.0.0/16' 'done: write the zone-sync units, then enable core-zone-sync.timer' 'done: add bind to group core'; do
  grep -Fq "$line" <<< "$out" || fail "apply has no line: $line"
done
grep -q '^error' <<< "$out" && fail "fresh apply printed an error line"
# ST440: 05-zone leaves the copy to 20-bind, which gives it to bind (after 10-packages made the user) before it writes the config, and bind joins core.
own="$(line_of "done: give $CORE_ROOT/svr/core/data/zone/$ZONE to bind" "$out")"
[ -n "$own" ] && [ "$own" -lt "$bind" ] || fail "20-bind did not give the zone copy to bind before writing the config"
[ "$(cat "$T/zone-owner")" = bind ] || fail "the zone copy is not owned by bind"
[ "$(cat "$T/core-members")" = bind ] || fail "bind is not in group core"
grep -Fxq '/svr/core/data/zone/** r,' "$CORE_ROOT/etc/apparmor.d/local/usr.sbin.named" || fail "AppArmor local file does not hold the zone line"
"$T/bin/rootcmd" test -r "$CORE_ROOT/svr/core/data/zone/$ZONE" || fail "the zone copy is not on disk after apply"

# (2) A second apply and a plan both end changes: 0.
second="$(bash "$RUNNER" apply)" || fail "second apply exited non-zero"
[ "$(tail -n 1 <<< "$second")" = "changes: 0" ] || fail "second apply does not end changes: 0 (got: $(tail -n 1 <<< "$second"))"
plan="$(bash "$RUNNER" plan)" || fail "plan exited non-zero"
[ "$(tail -n 1 <<< "$plan")" = "changes: 0" ] || fail "plan does not end changes: 0 (got: $(tail -n 1 <<< "$plan"))"

echo "ok: core-apply-fresh.test"
