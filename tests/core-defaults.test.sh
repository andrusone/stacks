#!/usr/bin/env bash
# CORE-FR-11 (ST547): install step 01-values fills in an absent or empty CORE_LAN, CORE_ADMIN and CORE_ZONE_URL from this node,
# names each in a note: line, and never replaces a written value. A stub ip and a throwaway clone; nothing else is touched.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
CORE="$ROOT/stacks/core"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

[ -f "$CORE/install.d/01-values" ] || fail "no install.d/01-values in stacks/core"

# A clone whose origin is a github.com stacks repo; the step finds the zone owner there. core/ sits at stacks/core inside it.
mkdir -p "$T/clone/stacks"
cp -R "$CORE" "$T/clone/stacks/core"
git -C "$T/clone" init -q
git -C "$T/clone" remote add origin git@github.com:andrusone/stacks.git
STEP="$T/clone/stacks/core/install.d/01-values"

# A stub ip: "ip -4 route" prints the routes in $STUB_ROUTES; any other call is an error.
mkdir -p "$T/bin"
cat > "$T/bin/ip" <<'STUB'
#!/usr/bin/env bash
[ "$*" = "-4 route" ] || { echo "stub: unexpected ip $*" >&2; exit 1; }
cat "$STUB_ROUTES"
STUB
chmod +x "$T/bin/ip"
export PATH="$T/bin:$PATH" STUB_ROUTES="$T/routes" CORE_ENV="$T/core.env"

# A node on 10.10.0.0/16 by DHCP, with docker0 as a distractor that is not the default route's interface.
ROUTES_UP='default via 10.10.0.1 dev eth0 proto dhcp src 10.10.0.5 metric 100
10.10.0.0/16 dev eth0 proto kernel scope link src 10.10.0.5 metric 100
172.17.0.0/16 dev docker0 proto kernel scope link src 172.17.0.1 linkdown'
ROUTES_NO_DEFAULT='10.10.0.0/16 dev eth0 proto kernel scope link src 10.10.0.5'
printf '%s\n' "$ROUTES_UP" > "$T/routes"
unset SSH_CONNECTION || true

# run <mode> <env file contents>: the step's output in OUT, its exit status in RC.
run() {
  printf '%b' "$2" > "$CORE_ENV"
  RC=0
  OUT="$(bash "$STEP" "$1" 2>&1)" || RC=$?
}

ZONE_NOTE="note: CORE_ZONE_URL is not set; using https://github.com/andrusone/zone.git (found: the owner of the stacks clone's origin, andrusone)"
LAN_NOTE="note: CORE_LAN is not set; using 10.10.0.0/16 (found: the subnet of eth0, the default route's interface)"

# (1) All three absent, no SSH client: LAN from the default route, admin = the LAN subnet, zone from the origin. Each named once; both modes.
for mode in plan apply; do
  run "$mode" ''
  [ "$RC" -eq 0 ] || fail "$mode, all absent: exit $RC, want 0: $OUT"
  [ "$(grep -c '^note: ' <<< "$OUT")" -eq 3 ] || fail "$mode, all absent: want three notes: $OUT"
  grep -qxF -- "$LAN_NOTE" <<< "$OUT" || fail "$mode: want '$LAN_NOTE': $OUT"
  grep -qxF -- "note: CORE_ADMIN is not set; using 10.10.0.0/16 (found: the LAN subnet, no IPv4 SSH client)" <<< "$OUT" \
    || fail "$mode: admin default is not the LAN subnet: $OUT"
  grep -qxF -- "$ZONE_NOTE" <<< "$OUT" || fail "$mode: want '$ZONE_NOTE': $OUT"
  if grep -q '^blocked: ' <<< "$OUT"; then fail "$mode: found values were blocked: $OUT"; fi
done

# (2) The admin default is the SSH client's address when there is one.
SSH_CONNECTION="10.10.10.7 51234 10.10.0.5 22" run plan ''
[ "$RC" -eq 0 ] || fail "SSH client: exit $RC: $OUT"
grep -qxF -- "note: CORE_ADMIN is not set; using 10.10.10.7 (found: the SSH client, SSH_CONNECTION)" <<< "$OUT" \
  || fail "SSH client: admin is not the client address: $OUT"

# (3) An IPv6 SSH client is not an admin address: the LAN subnet is used instead.
SSH_CONNECTION="2001:db8::7 51234 10.10.0.5 22" run plan ''
grep -qxF -- "note: CORE_ADMIN is not set; using 10.10.0.0/16 (found: the LAN subnet, no IPv4 SSH client)" <<< "$OUT" \
  || fail "IPv6 client: admin is not the LAN subnet: $OUT"

# (4) Empty keys are found too, the same as absent ones.
run apply 'CORE_ZONE_URL=\nCORE_LAN=\nCORE_ADMIN=\n'
[ "$RC" -eq 0 ] || fail "empty keys: exit $RC, want 0: $OUT"
[ "$(grep -c '^note: ' <<< "$OUT")" -eq 3 ] || fail "empty keys: want three notes: $OUT"

# (5) A written value always wins: no note, no blocked line, exit 0, for a good file in both modes.
GOOD='CORE_ZONE_URL=https://github.com/andrusone/zone.git\nCORE_LAN=10.20.0.0/16\nCORE_ADMIN=10.20.1.1\n'
for mode in plan apply; do
  run "$mode" "$GOOD"
  [ "$RC" -eq 0 ] || fail "$mode, written values: exit $RC: $OUT"
  [ -z "$OUT" ] || fail "$mode, written values: want silence: $OUT"
done
# A written LAN is the admin default when the admin key is absent, because the admin default is the LAN subnet.
run plan 'CORE_LAN=10.20.0.0/16\n'
grep -qxF -- "note: CORE_ADMIN is not set; using 10.20.0.0/16 (found: the LAN subnet, no IPv4 SSH client)" <<< "$OUT" \
  || fail "written LAN: admin default is not the written LAN subnet: $OUT"
if grep -q 'CORE_LAN is not set' <<< "$OUT"; then fail "written LAN was replaced: $OUT"; fi

# (6) A found value is still checked: a found LAN that is the example range is blocked, not silently accepted.
printf '%s\n' 'default via 192.0.2.1 dev eth0 proto dhcp' '192.0.2.0/24 dev eth0 proto kernel scope link src 192.0.2.5' > "$T/routes"
run plan ''
[ "$RC" -eq 1 ] || fail "example-range LAN found: exit $RC, want 1: $OUT"
grep -qxF -- "blocked: CORE_LAN=192.0.2.0/24 is the example value; put the LAN range shown by ip -4 route" <<< "$OUT" \
  || fail "example-range LAN found: want the example-value block: $OUT"
printf '%s\n' "$ROUTES_UP" > "$T/routes"

# (7) Not found stays as ST546 has it: no default route leaves CORE_LAN empty, which is blocked; an absent key is not.
printf '%s\n' "$ROUTES_NO_DEFAULT" > "$T/routes"
run plan 'CORE_ZONE_URL=https://github.com/andrusone/zone.git\nCORE_LAN=\n'
[ "$RC" -eq 1 ] || fail "no default route: exit $RC, want 1: $OUT"
grep -qxF -- "blocked: CORE_LAN= is empty; put the LAN range shown by ip -4 route" <<< "$OUT" \
  || fail "no default route: want the empty-LAN block: $OUT"
if grep -q 'CORE_LAN is not set' <<< "$OUT"; then fail "no default route: a note for a key not found: $OUT"; fi
printf '%s\n' "$ROUTES_UP" > "$T/routes"

# (8) A non-github origin gives no zone owner: an empty CORE_ZONE_URL is blocked, and an absent one is not checked.
git -C "$T/clone" remote set-url origin /srv/git/stacks.git
run plan 'CORE_ZONE_URL=\nCORE_LAN=10.10.0.0/16\nCORE_ADMIN=10.10.10.0/24\n'
[ "$RC" -eq 1 ] || fail "non-github origin, empty zone: exit $RC, want 1: $OUT"
grep -qxF -- "blocked: CORE_ZONE_URL= is empty; put the zone repository's address: https:// with no key or token, or an absolute path on this VM" <<< "$OUT" \
  || fail "non-github origin: want the empty-zone block: $OUT"
run plan 'CORE_LAN=10.10.0.0/16\nCORE_ADMIN=10.10.10.0/24\n'
[ "$RC" -eq 0 ] || fail "non-github origin, absent zone: exit $RC, want 0: $OUT"
[ -z "$OUT" ] || fail "non-github origin, absent zone: want silence: $OUT"

# (9) The step never writes core.env: its bytes are the same after a plan and an apply that found values.
git -C "$T/clone" remote set-url origin git@github.com:andrusone/stacks.git
printf 'CORE_LAN=\n' > "$CORE_ENV"
cp "$CORE_ENV" "$T/before"
bash "$STEP" plan > /dev/null 2>&1 || true
bash "$STEP" apply > /dev/null 2>&1 || true
cmp -s "$T/before" "$CORE_ENV" || fail "the step wrote core.env"

# (10) The later steps see the found values: the real runner runs 01-values, then the real 50-firewall plan (a stub ufw with no rules)
# names the found admin and LAN. The per-run copy of core.env goes away (TMPDIR is its own folder); core.env is not written.
HO="$T/handoff/stacks/core"
mkdir -p "$HO/install.d" "$T/tmp"
cp "$CORE/install" "$HO/install"
cp "$CORE/example.env" "$HO/example.env"
cp "$CORE/install.d/01-values" "$CORE/install.d/50-firewall" "$HO/install.d/"
chmod +x "$HO/install" "$HO/install.d/01-values" "$HO/install.d/50-firewall"
cat > "$T/bin/ufw" <<'STUB'
#!/usr/bin/env bash
# "ufw status verbose" lists no rules yet; any other ufw call succeeds.
[ "$1" = status ] && { printf 'Status: active\nDefault: deny (incoming), allow (outgoing)\n'; exit 0; }
exit 0
STUB
chmod +x "$T/bin/ufw"
printf 'CORE_ZONE_URL=https://github.com/andrusone/zone.git\n' > "$CORE_ENV"
cp "$CORE_ENV" "$T/before10"
OUT="$(TMPDIR="$T/tmp" SSH_CONNECTION="10.10.10.7 51234 10.10.0.5 22" CORE_SUDO='' bash "$HO/install" plan 2>&1)" || fail "handoff: install plan exited $?: $OUT"
grep -qxF -- "would: allow 22/tcp from 10.10.10.7" <<< "$OUT" || fail "handoff: the firewall plan does not name the found admin: $OUT"
grep -qxF -- "would: allow 53/tcp from 10.10.0.0/16" <<< "$OUT" || fail "handoff: the firewall plan does not name the found LAN: $OUT"
if grep -q '^found: ' <<< "$OUT"; then fail "handoff: a found: line was printed: $OUT"; fi
[ -z "$(ls -A "$T/tmp")" ] || fail "handoff: the per-run copy of core.env was left behind"
cmp -s "$T/before10" "$CORE_ENV" || fail "handoff: core.env was written"

echo "ok core-defaults: LAN from the default route, admin from the SSH client or the LAN, zone owner from the origin; written values win; not-found keeps its block; the firewall plan names the found values"
