#!/usr/bin/env bash
# QBT-FR-11 (ST413): the qbt stack's folder, its install and check steps, and the installer's --help.
# Runs against a temp copy that holds only stack.toml, example.env, install and check, so whatever else is in stacks/qbt/ does not matter.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
has() { grep -Fxq -- "$2" "$1" || fail "$1 lacks line: $2"; }

# The temp stacks folder: only the four files the story names.
S="$T/stacks"
K="$S/qbt"
mkdir -p "$K"
cp "$ROOT/stacks/qbt/stack.toml" "$ROOT/stacks/qbt/example.env" "$ROOT/stacks/qbt/install" "$ROOT/stacks/qbt/check" "$K/"

# (1) The folder: stack.toml has exactly the fields of the requirement; example.env holds MULLVAD_ACCOUNT under a comment, and the two optional keys commented out with their defaults; executable steps of at most 40 lines.
for line in 'name = "qbt"' 'user = "qbt"' 'version = "0.1.0"' 'units = ["mullvad-daemon.service", "qbittorrent-nox.service", "mullvad-health.timer"]' 'ports = [8080]' 'nas_paths = ["/nas/plex/qbt"]' 'env = ["MULLVAD_ACCOUNT"]'; do
  has "$K/stack.toml" "$line"
done
grep -Eq '^meaning = ".+"' "$K/stack.toml" || fail "stack.toml lacks a meaning"
[ "$(grep -Ec '^[a-z_]+ = ' "$K/stack.toml")" -eq 8 ] || fail "stack.toml does not hold exactly the eight fields"
grep -Eq '^MULLVAD_ACCOUNT=' "$K/example.env" || fail "example.env lacks MULLVAD_ACCOUNT"
[ "$(grep -Ec '^[A-Z_]+=' "$K/example.env")" -eq 1 ] || fail "example.env does not hold exactly one live key"
awk '/^[A-Z_]+=/ && prev !~ /^#/ { print "no comment above: " $0; bad = 1 } { prev = $0 } END { exit bad + 0 }' "$K/example.env" || fail "a key in example.env has no comment above it"
has "$K/example.env" '# QBT_ADMIN=10.10.0.0/16'
has "$K/example.env" '# QBT_WEBUI_WHITELIST=10.10.0.0/16'
[ -x "$K/install" ] && [ -x "$K/check" ] || fail "install or check is not executable"
[ "$(wc -l < "$K/install")" -le 40 ] || fail "install is over 40 lines"
[ "$(wc -l < "$K/check")" -le 40 ] || fail "check is over 40 lines"

# (2) The installer lists qbt with its meaning, and loads its stack.toml without a problem.
(cd "$ROOT" && STACKS_DIR="$S" ./setup-stacks.sh --help > "$T/help" 2> "$T/help.err") || fail "--help exited non-zero"
grep -Eq '^  qbt  .+' "$T/help" || fail "--help does not list qbt"
! grep -Fq 'qbt/stack.toml' "$T/help" "$T/help.err" || fail "the installer reports a problem with stacks/qbt/stack.toml"

# The steps run from the temp copy with install.d/ and check.d/ empty, so the tests never see steps a later rung adds.
P="$T/qbt"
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

echo "ok: qbt-stack.test"
