#!/usr/bin/env bash
# CORE-FR-15 (ST590): a secondary holds no zone origin. With CORE_ROLE=secondary, 05-zone and 45-zone-timer make no clone, no timer
# and no deploy-key line, print one note: line, and a blank CORE_ZONE_URL is not an error. The primary's plan is unchanged.
# Temp folders, stubs for git and systemctl; no network, no real key, nothing outside the temp folder.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
CORE="$ROOT/stacks/core"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: root commands run as-is under CORE_ROOT, git and systemctl are stubs that log.
mkdir -p "$T/bin"
for stub in git systemctl; do
  cat > "$T/bin/$stub" <<STUB
#!/usr/bin/env bash
echo "$stub \$*" >> "\$STUB_DIR/calls"
exit 1
STUB
  chmod +x "$T/bin/$stub"
done
export STUB_DIR="$T" CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="" GIT_ACCESS_SH="$T/git-access.sh"
export PATH="$T/bin:$PATH"
ABSENT="$T/absent-key"
KEY="$T/zone-deploy-key"
GH_URL=https://github.com/andrusone/zone.git
NOTE="note: this node is a secondary and holds no zone origin"

# write_env <role> <zone url> <deploy key path>: a core.env with the keys these steps read.
write_env() { printf 'CORE_ROLE=%s\nCORE_ZONE_URL=%s\nCORE_DEPLOY_KEY=%s\n' "$1" "$2" "$3" > "$CORE_ENV"; }

# step <name> <mode>: the step's output in OUT and its exit status in RC. The stub log is reset first.
step() { : > "$T/calls"; RC=0; OUT="$(bash "$CORE/install.d/$1" "$2" 2>&1)" || RC=$?; }

# (a) A secondary, with a blank, a github or a local zone URL and no key: both steps exit 0 with one note: line and changes: 0,
# and nothing is cloned, timed, keyed or run.
for url in "" "$GH_URL" "$T/zone.git"; do
  write_env secondary "$url" "$ABSENT"
  for name in 05-zone 45-zone-timer; do
    for mode in plan apply; do
      step "$name" "$mode"
      [ "$RC" -eq 0 ] || fail "$name $mode as secondary with zone URL '$url' exits $RC: $OUT"
      [ "$(grep -c '^note: ' <<< "$OUT")" -eq 1 ] || fail "$name $mode as secondary: want one note: line: $OUT"
      grep -qxF "$NOTE" <<< "$OUT" || fail "$name $mode as secondary: want '$NOTE': $OUT"
      [ "$(tail -n 1 <<< "$OUT")" = "changes: 0" ] || fail "$name $mode as secondary does not end changes: 0: $OUT"
      if grep -Eq '^(blocked|error|would|done):|deploy key|clone|timer' <<< "$OUT"; then
        fail "$name $mode as secondary prints a change, a block or a key line: $OUT"
      fi
      [ ! -s "$T/calls" ] || fail "$name $mode as secondary ran a command: $(cat "$T/calls")"
      [ ! -e "$T/root" ] || fail "$name $mode as secondary wrote under CORE_ROOT"
      [ ! -e "$ABSENT" ] || fail "$name $mode as secondary made a key at $ABSENT"
    done
  done
done

# (b) A secondary with a deploy key present still makes no unit, no clone and no key line.
printf '%s\n' 'not a key: a placeholder file for the path test' > "$KEY"
write_env secondary "$GH_URL" "$KEY"
for name in 05-zone 45-zone-timer; do
  step "$name" apply
  [ "$RC" -eq 0 ] && [ "$(tail -n 1 <<< "$OUT")" = "changes: 0" ] || fail "$name apply as secondary with a key: $OUT"
  [ ! -s "$T/calls" ] && [ ! -e "$T/root" ] || fail "$name apply as secondary with a key clones, times or writes a unit"
done

# (c) The primary's plan is unchanged: the exact lines the steps print today, byte for byte.
write_env primary "$T/zone.git" "$ABSENT"
step 05-zone plan
want="would: clone $T/zone.git to $T/root/svr/core/data/zone-repo
would: copy db.core.andrusonline.com to $T/root/svr/core/data/zone
changes: 2"
[ "$RC" -eq 0 ] && [ "$OUT" = "$want" ] || fail "primary 05-zone plan changed: $OUT"
write_env primary "$GH_URL" "$KEY"
step 45-zone-timer plan
want="would: write the zone-sync units, then enable core-zone-sync.timer
changes: 1"
[ "$RC" -eq 0 ] && [ "$OUT" = "$want" ] || fail "primary 45-zone-timer plan changed: $OUT"
write_env primary "$GH_URL" "$ABSENT"
step 45-zone-timer plan
want="blocked: no deploy key at $ABSENT; run: bash $GIT_ACCESS_SH --role prod --deploy-repo andrusone/zone --key $ABSENT"
[ "$RC" -ne 0 ] && [ "$OUT" = "$want" ] || fail "primary 45-zone-timer with no key changed: $OUT"

# (d) A primary with a blank zone URL still stops at 05-zone, and nothing is cloned.
write_env primary "" "$ABSENT"
step 05-zone plan
if [ "$RC" -eq 0 ] || ! grep -q 'CORE_ZONE_URL is not set' <<< "$OUT"; then fail "primary blank zone URL is not an error at 05-zone: $OUT"; fi
[ ! -s "$T/calls" ] || fail "primary blank zone URL ran a command: $(cat "$T/calls")"

# (e) Install level: 01-values does not block a secondary's blank zone URL, and still blocks a primary's. A secondary with a
# non-blank unusable URL is still blocked: only the blank value is excused.
printf 'CORE_ROLE=secondary\nCORE_PEER=192.0.2.2\nCORE_ZONE_URL=\n' > "$CORE_ENV"
step 01-values plan
[ "$RC" -eq 0 ] || fail "01-values plan as secondary with a blank zone URL exits $RC: $OUT"
if grep -q '^blocked: CORE_ZONE_URL' <<< "$OUT"; then fail "01-values as secondary blocks a blank zone URL: $OUT"; fi
printf 'CORE_ROLE=secondary\nCORE_PEER=192.0.2.2\nCORE_ZONE_URL=not-a-url\n' > "$CORE_ENV"
step 01-values plan
if [ "$RC" -eq 0 ] || ! grep -q '^blocked: CORE_ZONE_URL=not-a-url is not' <<< "$OUT"; then fail "01-values as secondary with a bad zone URL is not blocked: $OUT"; fi
printf 'CORE_ROLE=primary\nCORE_ZONE_URL=\n' > "$CORE_ENV"
step 01-values plan
if [ "$RC" -eq 0 ] || ! grep -q '^blocked: CORE_ZONE_URL= is empty' <<< "$OUT"; then fail "01-values as primary with a blank zone URL is not blocked: $OUT"; fi

echo "ok core-secondary"
