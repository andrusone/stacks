#!/usr/bin/env bash
# CORE-FR-01, CORE-FR-08, CORE-NFR-01 (ST395): the core stack's folder, its install and check steps, and the installer's --help.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
K="$ROOT/stacks/core"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
has() { grep -Fxq -- "$2" "$1" || fail "$1 lacks line: $2"; }

# (1) The folder: stack.toml fields, example.env with each key under a comment (CORE_ROLE and CORE_PEER commented out for MVP 1), executable steps of at most 40 lines.
for line in 'name = "core"' 'user = "core"' 'version = "0.1.0"' 'units = ["named.service", "unbound.service", "chrony.service"]' 'ports = [53, 123]' 'nas_paths = []' 'env = ["CORE_ZONE_URL", "CORE_LAN", "CORE_ADMIN"]'; do
  has "$K/stack.toml" "$line"
done
grep -Eq '^meaning = ".+"' "$K/stack.toml" || fail "stack.toml lacks a meaning"
for key in CORE_ZONE_URL CORE_ZONE_FILE CORE_LAN CORE_ADMIN; do
  grep -Eq "^$key=.+" "$K/example.env" || fail "example.env lacks a value for $key"
done
for key in CORE_ROLE CORE_PEER; do
  grep -Eq "^# $key=" "$K/example.env" || fail "example.env does not comment out $key"
done
[ "$(grep -Fc 'not needed for MVP 1' "$K/example.env")" -eq 2 ] || fail "CORE_ROLE and CORE_PEER lack the words 'not needed for MVP 1'"
[ "$(grep -Ec '^[A-Z_]+=' "$K/example.env")" -eq 4 ] || fail "example.env does not hold exactly four active keys"
has "$K/example.env" 'CORE_ZONE_FILE=db.core.andrusonline.com'
awk '/^[A-Z_]+=/ && prev !~ /^#/ { print "no comment above: " $0; bad = 1 } { prev = $0 } END { exit bad + 0 }' "$K/example.env" || fail "a key in example.env has no comment above it"
[ -x "$K/install" ] && [ -x "$K/check" ] || fail "install or check is not executable"
[ "$(wc -l < "$K/install")" -le 40 ] || fail "install is over 40 lines"
[ "$(wc -l < "$K/check")" -le 40 ] || fail "check is over 40 lines"

# (2) The installer lists core with its meaning, and loads its stack.toml without a problem (a stack that fails to load is left out and reported with its path).
(cd "$ROOT" && STACKS_DIR="$ROOT/stacks" ./setup-stacks.sh --help > "$T/help" 2> "$T/help.err") || fail "--help exited non-zero"
grep -Eq '^  core  .+' "$T/help" || fail "--help does not list core"
! grep -Fq 'core/stack.toml' "$T/help" "$T/help.err" || fail "the installer reports a problem with stacks/core/stack.toml"

# The steps run from a temp copy whose install.d/ and check.d/ are empty, so the tests never see steps a later rung adds.
C="$T/core"
mkdir -p "$C/install.d" "$C/check.d"
cp "$K/install" "$K/check" "$C/"

# (3) install: plan with an empty install.d/ ends changes: 0; a bogus or missing argument exits 1.
[ "$(bash "$C/install" plan | tail -n 1)" = "changes: 0" ] || fail "install plan with empty install.d did not end changes: 0"
if bash "$C/install" bogus > /dev/null 2>&1; then fail "install accepted a bogus argument"; fi
if bash "$C/install" > /dev/null 2>&1; then fail "install accepted no argument"; fi

# (4) install: a failing step stops it with a non-zero exit, and its line is printed with no total.
printf '%s\n' '#!/usr/bin/env bash' 'echo "broken step"' 'exit 3' > "$C/install.d/10-bad"
chmod +x "$C/install.d/10-bad"
if bash "$C/install" apply > "$T/bad" 2> /dev/null; then fail "install exited 0 with a failing step"; fi
grep -Fxq 'broken step' "$T/bad" || fail "install did not print the failing step's line"
! grep -Fq 'changes:' "$T/bad" || fail "install printed a total after a failing step"

# (5) check: with an empty check.d/ it prints ok.
[ "$(bash "$C/check")" = "ok" ] || fail "check with empty check.d did not print ok"

# (6) ST461: an env file of only the three keys blocks nothing. 20-bind plans and applies in a temp root (root commands stubbed), writes allow-transfer none, and check names neither CORE_ROLE nor CORE_PEER.
D="$T/three"; mkdir -p "$D/bin" "$D/install.d" "$D/root/svr/core/data/zone" "$D/root/etc/bind"
cp "$K/install" "$K/check" "$D/"; cp -r "$K/check.d" "$D/"; cp "$K/install.d/20-bind" "$D/install.d/"
for stub in named-checkzone named-checkconf systemctl chown usermod; do printf '#!/usr/bin/env bash\nexit 0\n' > "$D/bin/$stub"; chmod +x "$D/bin/$stub"; done
printf '%s\n' 'CORE_ZONE_URL=/unused' 'CORE_LAN=10.10.0.0/16' 'CORE_ADMIN=10.10.0.9' > "$D/core.env"
printf '%s\n' "\$ORIGIN core.andrusonline.com." '@ IN SOA ns1.core.andrusonline.com. h.core.andrusonline.com. 1 3600 900 604800 300' 'ns1 IN A 10.10.0.2' > "$D/root/svr/core/data/zone/db.core.andrusonline.com"
export CORE_ENV="$D/core.env" CORE_ROOT="$D/root" CORE_SUDO="" PATH="$D/bin:$PATH"
bash "$D/install" plan > /dev/null || fail "plan with only the three keys was blocked"
bash "$D/install" apply > /dev/null || fail "apply with only the three keys was blocked"
grep -Fq 'allow-transfer { none; };' "$D/root/etc/bind/named.conf.options" || fail "apply with no CORE_PEER did not allow transfers to none"
bash "$D/check" > "$T/check.out" 2>&1 || true
! grep -Eq 'CORE_ROLE|CORE_PEER|core.env is missing' "$T/check.out" || fail "check names a key that is not in the three-key file"

echo "ok: core-stack.test"
