#!/usr/bin/env bash
# CORE-FR-10 (ST546): install step 01-values refuses an example, empty or malformed value, one blocked: line per key, and no later step runs.
# The real 01-values and example.env run in a temp folder, with install and one later step that leaves a marker; nothing else is touched.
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
# A stub ip with no routes and no SSH client: an empty key is not found on this node, so it stays blocked (ST547).
mkdir -p "$T/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/ip"
chmod +x "$T/bin/ip"
export PATH="$T/bin:$PATH" CORE_ENV="$T/core.env" RAN="$T/ran"
unset SSH_CONNECTION || true

GOOD_URL=https://github.com/andrusone/zone.git
GOOD_LAN=10.10.0.0/16
GOOD_ADMIN=10.10.10.0/24
ZONE_ADVICE="put the zone repository's address: https:// with no key or token, or an absolute path on this VM"
LAN_ADVICE="put the LAN range shown by ip -4 route"
ADMIN_ADVICE="put the address or range allowed to SSH in, e.g. 10.10.10.0/24"

# write_env <zone url> <lan> <admin>: a core.env with the three keys.
write_env() { printf 'CORE_ZONE_URL=%s\nCORE_LAN=%s\nCORE_ADMIN=%s\n' "$1" "$2" "$3" > "$CORE_ENV"; }

# run <plan|apply>: the install's output in OUT, its exit status in RC, the marker removed first.
run() {
  rm -f "$RAN"
  RC=0
  OUT="$(bash "$T/core/install" "$1" 2>&1)" || RC=$?
}

# expect_block <exact blocked line>: plan and apply both stop with that one line, exit 1, and run no later step.
expect_block() {
  local mode
  for mode in plan apply; do
    run "$mode"
    [ "$RC" -eq 1 ] || fail "$mode exited $RC, want 1: $OUT"
    [ "$(grep -c '^blocked: ' <<< "$OUT")" -eq 1 ] || fail "$mode: want one blocked line: $OUT"
    grep -qxF -- "$1" <<< "$OUT" || fail "$mode: want '$1': $OUT"
    [ ! -e "$RAN" ] || fail "$mode: a later step ran after the blocked value"
  done
}

# (1) CORE_ZONE_URL: the example value, empty, and not an https:// URL or an absolute path.
write_env "https://192.0.2.10/andrusone/zone.git" "$GOOD_LAN" "$GOOD_ADMIN"
expect_block "blocked: CORE_ZONE_URL=https://192.0.2.10/andrusone/zone.git is the example value; $ZONE_ADVICE"
write_env "" "$GOOD_LAN" "$GOOD_ADMIN"
expect_block "blocked: CORE_ZONE_URL= is empty; $ZONE_ADVICE"
write_env "git@github.com:andrusone/zone.git" "$GOOD_LAN" "$GOOD_ADMIN"
expect_block "blocked: CORE_ZONE_URL=git@github.com:andrusone/zone.git is not an https:// URL or an absolute path; $ZONE_ADVICE"

# (2) CORE_LAN: the example value, empty, and not an IPv4 address or a.b.c.d/n range.
write_env "$GOOD_URL" "192.0.2.0/24" "$GOOD_ADMIN"
expect_block "blocked: CORE_LAN=192.0.2.0/24 is the example value; $LAN_ADVICE"
write_env "$GOOD_URL" "" "$GOOD_ADMIN"
expect_block "blocked: CORE_LAN= is empty; $LAN_ADVICE"
write_env "$GOOD_URL" "10.10.0/16" "$GOOD_ADMIN"
expect_block "blocked: CORE_LAN=10.10.0/16 is not an IPv4 address or a.b.c.d/n range; $LAN_ADVICE"

# (3) CORE_ADMIN: the example value, empty, and not an IPv4 address or a.b.c.d/n range.
write_env "$GOOD_URL" "$GOOD_LAN" "192.0.2.1"
expect_block "blocked: CORE_ADMIN=192.0.2.1 is the example value; $ADMIN_ADVICE"
# With CORE_LAN written, an empty CORE_ADMIN is found as the LAN subnet (ST547), so it is blocked only when CORE_LAN is absent too.
printf 'CORE_ZONE_URL=%s\nCORE_ADMIN=\n' "$GOOD_URL" > "$CORE_ENV"
expect_block "blocked: CORE_ADMIN= is empty; $ADMIN_ADVICE"
write_env "$GOOD_URL" "$GOOD_LAN" "10.10.10.300"
expect_block "blocked: CORE_ADMIN=10.10.10.300 is not an IPv4 address or a.b.c.d/n range; $ADMIN_ADVICE"

# (4) One blocked line per bad key, all three at once.
write_env "https://192.0.2.10/andrusone/zone.git" "192.0.2.0/24" "192.0.2.1"
run apply
[ "$RC" -eq 1 ] || fail "three bad keys: exit $RC, want 1"
[ "$(grep -c '^blocked: ' <<< "$OUT")" -eq 3 ] || fail "three bad keys: want three blocked lines: $OUT"
[ ! -e "$RAN" ] || fail "three bad keys: a later step ran"

# (5) An absent key is not this step's concern: a good env passes silently, the later step runs.
printf 'CORE_ZONE_URL=%s\n' "$GOOD_URL" > "$CORE_ENV"
run apply
[ "$RC" -eq 0 ] || fail "absent keys: exit $RC, want 0: $OUT"
[ -e "$RAN" ] || fail "absent keys: the later step did not run"

# (6) A good env passes silently: the step itself prints nothing and exits 0, in both modes.
write_env "$GOOD_URL" "$GOOD_LAN" "$GOOD_ADMIN"
for mode in plan apply; do
  out="$(CORE_ENV="$CORE_ENV" bash "$CORE/install.d/01-values" "$mode" 2>&1)" || fail "$mode with a good env exited non-zero: $out"
  [ -z "$out" ] || fail "$mode with a good env printed: $out"
done

# (7) ST561: the installer's manifest names these keys as found by 01-values (env_found), and reads the zone from CORE_ZONE_URL,
# so an absent CORE_LAN or CORE_ADMIN gets no blocked: line from the installer's own check.
grep -qx 'env_found = \["CORE_ZONE_URL", "CORE_LAN", "CORE_ADMIN"\]' "$CORE/stack.toml" \
  || fail "stack.toml does not declare env_found for CORE_ZONE_URL, CORE_LAN and CORE_ADMIN"
grep -qx 'repos = \["env:CORE_ZONE_URL"\]' "$CORE/stack.toml" || fail "stack.toml repos is not env:CORE_ZONE_URL"

echo "ok core-values: 3 keys x example, empty, malformed; all three at once; absent key; good env in plan and apply; env_found and repos in stack.toml"
