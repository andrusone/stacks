#!/usr/bin/env bash
# PLEX-FR-01 (ST404): the plex stack's folder, its install and check steps, and the installer's --help.
# Runs against a temp copy that holds only stack.toml, example.env, install and check, so whatever else is in stacks/plex/ does not matter.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
has() { grep -Fxq -- "$2" "$1" || fail "$1 lacks line: $2"; }

# The temp stacks folder: only the four files the story names.
S="$T/stacks"
K="$S/plex"
mkdir -p "$K"
cp "$ROOT/stacks/plex/stack.toml" "$ROOT/stacks/plex/example.env" "$ROOT/stacks/plex/install" "$ROOT/stacks/plex/check" "$K/"

# (1) The folder: stack.toml fields, example.env with the five keys each under a comment, executable steps of at most 40 lines.
for line in 'name = "plex"' 'user = "plex"' 'version = "0.1.0"' 'units = ["plexmediaserver.service", "kometa.timer"]' 'ports = [32400]' 'nas_paths = ["/nas/plex"]' 'env = ["PLEX_CLAIM", "TMDB_API_KEY", "MDBLIST_API_KEY", "RADARR_URL", "RADARR_API_KEY"]'; do
  has "$K/stack.toml" "$line"
done
grep -Eq '^meaning = ".+"' "$K/stack.toml" || fail "stack.toml lacks a meaning"
for key in PLEX_CLAIM TMDB_API_KEY MDBLIST_API_KEY RADARR_URL RADARR_API_KEY; do
  grep -Eq "^$key=" "$K/example.env" || fail "example.env lacks $key"
done
[ "$(grep -Ec '^[A-Z_]+=' "$K/example.env")" -eq 5 ] || fail "example.env does not hold exactly five keys"
grep -Fq 'needed only for the first apply' "$K/example.env" || fail "example.env does not say PLEX_CLAIM is needed only for the first apply"
awk '/^[A-Z_]+=/ && prev !~ /^#/ { print "no comment above: " $0; bad = 1 } { prev = $0 } END { exit bad + 0 }' "$K/example.env" || fail "a key in example.env has no comment above it"
[ -x "$K/install" ] && [ -x "$K/check" ] || fail "install or check is not executable"
[ "$(wc -l < "$K/install")" -le 40 ] || fail "install is over 40 lines"
[ "$(wc -l < "$K/check")" -le 40 ] || fail "check is over 40 lines"

# (2) The installer lists plex with its meaning, and loads its stack.toml without a problem.
(cd "$ROOT" && STACKS_DIR="$S" ./setup-stacks.sh --help > "$T/help" 2> "$T/help.err") || fail "--help exited non-zero"
grep -Eq '^  plex  .+' "$T/help" || fail "--help does not list plex"
! grep -Fq 'plex/stack.toml' "$T/help" "$T/help.err" || fail "the installer reports a problem with stacks/plex/stack.toml"

# The steps run from the temp copy with install.d/ and check.d/ empty, so the tests never see steps a later rung adds.
P="$T/plex"
mkdir -p "$P/install.d" "$P/check.d"
cp "$K/install" "$K/check" "$P/"

# (3) install: plan with an empty install.d/ ends changes: 0; with no install.d/ at all it also ends changes: 0; a bogus or missing argument exits 1.
[ "$(bash "$P/install" plan | tail -n 1)" = "changes: 0" ] || fail "install plan with empty install.d did not end changes: 0"
N="$T/nodirs"
mkdir -p "$N" && cp "$K/install" "$K/check" "$N/"
[ "$(bash "$N/install" plan | tail -n 1)" = "changes: 0" ] || fail "install plan with no install.d did not end changes: 0"
if bash "$P/install" bogus > /dev/null 2>&1; then fail "install accepted a bogus argument"; fi
if bash "$P/install" > /dev/null 2>&1; then fail "install accepted no argument"; fi

# (4) install: a failing step stops it with a non-zero exit, and its line is printed with no total.
printf '%s\n' '#!/usr/bin/env bash' 'echo "broken step"' 'exit 3' > "$P/install.d/10-bad"
chmod +x "$P/install.d/10-bad"
if bash "$P/install" apply > "$T/bad" 2> /dev/null; then fail "install exited 0 with a failing step"; fi
grep -Fxq 'broken step' "$T/bad" || fail "install did not print the failing step's line"
! grep -Fq 'changes:' "$T/bad" || fail "install printed a total after a failing step"

# (5) check: with an empty check.d/ it prints ok; with no check.d/ at all it also prints ok.
[ "$(bash "$P/check")" = "ok" ] || fail "check with empty check.d did not print ok"
[ "$(bash "$N/check")" = "ok" ] || fail "check with no check.d did not print ok"

# (6) ST603: an unclaimed server with a blank PLEX_CLAIM gives a note, and install runs every step after 22-claim.
A="$T/after-claim"
mkdir -p "$A/install.d"
cp "$K/install" "$K/check" "$A/"
cp "$ROOT/stacks/plex/install.d/22-claim" "$A/install.d/"
printf '%s\n' '#!/usr/bin/env bash' 'echo "after: ran"' 'echo "changes: 0"' > "$A/install.d/25-after"
chmod +x "$A/install.d/25-after"
unset PLEX_CLAIM
printf 'PLEX_CLAIM=\n' > "$T/blank.env"
A_OUT="$(PLEX_ENV="$T/blank.env" PLEX_ROOT="$T/no-plex" PLEX_SUDO="" PLEX_API="http://127.0.0.1:9" bash "$A/install" apply)" || fail "install with a blank claim stopped: $A_OUT"
printf '%s\n' "$A_OUT" | grep -q '^note: ' || fail "install with a blank claim printed no note: $A_OUT"
printf '%s\n' "$A_OUT" | grep -Fxq 'after: ran' || fail "install with a blank claim did not run the step after 22-claim: $A_OUT"
[ "$(printf '%s\n' "$A_OUT" | tail -n 1)" = "changes: 0" ] || fail "install with a blank claim did not end changes: 0: $A_OUT"

echo "ok: plex-stack.test"
