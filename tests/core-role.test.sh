#!/usr/bin/env bash
# CORE-FR-14 (ST587): install.d/01-values reads CORE_ROLE (default primary) and CORE_PEER. A role that is not primary or secondary,
# secondary with a blank, malformed or own-address CORE_PEER is one blocked: line and nothing changes; a good primary and a good secondary pass.
# The real install, 01-values and example.env run in a temp folder with a stub ip (this node is 10.10.10.5); nothing else is touched.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
CORE="$ROOT/stacks/core"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

[ -f "$CORE/install.d/01-values" ] || fail "no install.d/01-values in stacks/core"

# The install under test: the real install and example.env, the real 01-values, and a later step that touches $RAN when it runs.
mkdir -p "$T/core/install.d"
cp "$CORE/install" "$T/core/install"
cp "$CORE/example.env" "$T/core/example.env"
cp "$CORE/install.d/01-values" "$T/core/install.d/01-values"
cat > "$T/core/install.d/50-later" <<'STEP'
#!/usr/bin/env bash
touch "$RAN"
echo "changes: 0"
STEP
chmod +x "$T/core/install" "$T/core/install.d/01-values" "$T/core/install.d/50-later"
# A stub ip: "addr" gives this node's address (10.10.10.5); the route asks give the default route on eth0.
mkdir -p "$T/bin"
cat > "$T/bin/ip" <<'IP'
#!/usr/bin/env bash
case " $* " in
  *" addr "*) echo "2: eth0    inet 10.10.10.5/24 brd 10.10.10.255 scope global eth0" ;;
  *) printf 'default via 10.10.10.1 dev eth0 proto dhcp\n10.10.10.0/24 dev eth0 proto kernel scope link src 10.10.10.5\n' ;;
esac
IP
chmod +x "$T/bin/ip"
export PATH="$T/bin:$PATH" CORE_ENV="$T/core.env" RAN="$T/ran"

GOOD_URL=https://github.com/andrusone/zone.git
GOOD_LAN=10.10.0.0/16
GOOD_ADMIN=10.10.10.0/24
GOOD_PEER=10.10.10.11
ROLE_ADVICE="put primary on the first core node and secondary on the second"
PEER_EMPTY="with CORE_ROLE=secondary put the other core node's address, e.g. 10.10.10.11"
PEER_SHAPE="put the other core node's address, e.g. 10.10.10.11"
PEER_SELF="put the other core node's address, not this node's"

# write_env <role line or ""> <peer line or "">: a core.env with the zone URL and the role and peer lines given.
ENV_BEFORE=""
write_env() {
  {
    printf 'CORE_ZONE_URL=%s\nCORE_LAN=%s\nCORE_ADMIN=%s\n' "$GOOD_URL" "$GOOD_LAN" "$GOOD_ADMIN"
    [ -z "$1" ] || printf '%s\n' "$1"
    [ -z "$2" ] || printf '%s\n' "$2"
  } > "$CORE_ENV"
  ENV_BEFORE="$(cat "$CORE_ENV")"
}

# expect_block <exact blocked line>: plan and apply both stop with that one line, exit 1, run no later step and leave core.env as it was.
expect_block() {
  local mode
  for mode in plan apply; do
    rm -f "$RAN"
    local rc=0 out
    out="$(bash "$T/core/install" "$mode" 2>&1)" || rc=$?
    [ "$rc" -eq 1 ] || fail "$mode exited $rc, want 1: $out"
    [ "$(grep -c '^blocked: ' <<< "$out")" -eq 1 ] || fail "$mode: want one blocked line: $out"
    grep -qxF -- "$1" <<< "$out" || fail "$mode: want '$1': $out"
    [ ! -e "$RAN" ] || fail "$mode: a later step ran after the blocked value"
    [ "$(cat "$CORE_ENV")" = "$ENV_BEFORE" ] || fail "$mode changed core.env"
  done
}

# expect_pass: plan and apply exit 0 with no blocked line, and the later step runs.
expect_pass() {
  local mode
  for mode in plan apply; do
    rm -f "$RAN"
    local rc=0 out
    out="$(bash "$T/core/install" "$mode" 2>&1)" || rc=$?
    [ "$rc" -eq 0 ] || fail "$mode exited $rc, want 0: $out"
    grep -q '^blocked: ' <<< "$out" && fail "$mode: a blocked line on a good role: $out"
    [ -e "$RAN" ] || fail "$mode: the later step did not run"
  done
}

# (1) A role typo: one line, with a good peer so the peer rules add nothing.
write_env "CORE_ROLE=primry" "CORE_PEER=$GOOD_PEER"
expect_block "blocked: CORE_ROLE=primry is not primary or secondary; $ROLE_ADVICE"
write_env "CORE_ROLE=Secondary" "CORE_PEER=$GOOD_PEER"
expect_block "blocked: CORE_ROLE=Secondary is not primary or secondary; $ROLE_ADVICE"

# (2) Secondary with a blank peer, and with no peer line at all.
write_env "CORE_ROLE=secondary" "CORE_PEER="
expect_block "blocked: CORE_PEER= is empty; $PEER_EMPTY"
write_env "CORE_ROLE=secondary" ""
expect_block "blocked: CORE_PEER= is empty; $PEER_EMPTY"

# (3) Secondary with this node's own address as the peer.
write_env "CORE_ROLE=secondary" "CORE_PEER=10.10.10.5"
expect_block "blocked: CORE_PEER=10.10.10.5 is this node's own address; $PEER_SELF"

# (4) A peer that is not a single IPv4 address: a range, or a word.
write_env "CORE_ROLE=secondary" "CORE_PEER=10.10.10.11/24"
expect_block "blocked: CORE_PEER=10.10.10.11/24 is not an IPv4 address; $PEER_SHAPE"
write_env "CORE_ROLE=secondary" "CORE_PEER=core-b"
expect_block "blocked: CORE_PEER=core-b is not an IPv4 address; $PEER_SHAPE"

# (5) A primary with no peer passes silently (the default role, no CORE_ROLE line at all, and an explicit one).
write_env "" ""
expect_pass
write_env "CORE_ROLE=primary" ""
expect_pass

# (6) A good secondary with a good peer passes.
write_env "CORE_ROLE=secondary" "CORE_PEER=$GOOD_PEER"
expect_pass

echo "ok core-role: role typo, secondary with blank, own or malformed peer each one blocked line and no change; primary and good secondary pass"
