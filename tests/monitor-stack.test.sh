#!/usr/bin/env bash
# MON-FR-01, MON-FR-07, MON-NFR-01 (ST312): the monitor stack's folder, its install and check steps, and the installer's --help.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
M="$ROOT/stacks/monitor"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
# The install steps write only under a temp root: a built Gatus is faked there, so apply has nothing to change and never touches /opt, /etc or /svr.
export MON_ROOT="$T/opt" MON_SUDO="" MON_CONFIG_DIR="$T/config"
mkdir -p "$MON_ROOT/v5.38.0" && printf '#!/bin/sh\n' > "$MON_ROOT/v5.38.0/gatus" && chmod +x "$MON_ROOT/v5.38.0/gatus" && ln -s "$MON_ROOT/v5.38.0" "$MON_ROOT/current"
# The unit step writes into a temp folder and its systemctl is a stub that succeeds, so no test writes under /etc or enables a real unit.
export STK_UNIT_DIR="$T/units" PATH="$T/bin:$PATH"
mkdir -p "$STK_UNIT_DIR" "$T/bin" && printf '#!/bin/sh\nexit 0\n' > "$T/bin/systemctl" && chmod +x "$T/bin/systemctl"
# 30-config runs chown monitor:monitor as root; here MON_SUDO is empty, so a chown stub stands in (this user cannot chown to monitor).
printf '#!/bin/sh\nexit 0\n' > "$T/bin/chown" && chmod +x "$T/bin/chown"
# The check steps see the same stubs: systemctl above, and an ss that reports 8080 listening.
printf '%s\n' '#!/bin/sh' 'echo "LISTEN 0 4096 0.0.0.0:8080 0.0.0.0:*"' > "$T/bin/ss" && chmod +x "$T/bin/ss"
# 50-backup makes the NAS folder only on a mount point: this stub says none, and the folder is a temp one (MON-FR-12).
printf '%s\n' '#!/bin/sh' 'exit 1' > "$T/bin/mountpoint" && chmod +x "$T/bin/mountpoint"
export MON_BACKUP_DIR="$T/nas/services/monitor"
# 50-backup asks dpkg whether sqlite3 is installed; it is, as far as this test is concerned, so no apt runs on a host without it.
printf '%s\n' '#!/bin/sh' 'echo "install ok installed"' > "$T/bin/dpkg-query" && chmod +x "$T/bin/dpkg-query"
# The listen step sees gatus active, its LAN rule in ufw and a /health that says UP, so apply has nothing to change and calls no real ufw or curl.
# shellcheck disable=SC2016 # the stub scripts read $1 at run time
printf '%s\n' '#!/bin/sh' 'case "$1" in status) echo "8080/tcp ALLOW 10.10.0.0/16";; esac' > "$T/bin/ufw" && printf '%s\n' '#!/bin/sh' 'echo UP' > "$T/bin/curl" && chmod +x "$T/bin/ufw" "$T/bin/curl"

fail() { echo "FAIL: $*" >&2; exit 1; }
has() { grep -Fxq -- "$2" "$1" || fail "$1 lacks line: $2"; }

# (1) The folder: stack.toml fields, a comment-only example.env, executable steps, and the two folders with only .gitkeep.
for line in 'name = "monitor"' 'user = "monitor"' 'units = ["gatus.service", "monitor-backup.timer"]' 'ports = [8080]' 'nas_paths = ["/nas/cloud-backup/services/monitor"]' 'env = []'; do
  has "$M/stack.toml" "$line"
done
grep -Eq '^meaning = ".+"' "$M/stack.toml" || fail "stack.toml lacks a meaning"
grep -Eq '^version = ".+"' "$M/stack.toml" || fail "stack.toml lacks a version"
! grep -Eq '^[^#[:space:]]' "$M/example.env" || fail "example.env has a value line"
[ -x "$M/install" ] && [ -x "$M/check" ] || fail "install or check is not executable"
[ -f "$M/install.d/.gitkeep" ] && [ -f "$M/check.d/.gitkeep" ] || fail "install.d or check.d lacks .gitkeep"
while IFS= read -r step; do [ -x "$step" ] || fail "check.d step is not executable: $step"; done < <(find "$M/check.d" -mindepth 1 ! -name .gitkeep)
[ "$(wc -l < "$M/install")" -le 40 ] || fail "install is over 40 lines"
[ "$(wc -l < "$M/check")" -le 40 ] || fail "check is over 40 lines"

# (2) The installer lists monitor with its meaning, with STACKS_DIR pointing at stacks/.
(cd "$ROOT" && STACKS_DIR="$ROOT/stacks" ./setup-stacks.sh --help > "$T/help") || fail "--help exited non-zero"
grep -Eq '^  monitor  .+' "$T/help" || fail "--help does not list monitor"

# (3) install: plan and apply with no steps change nothing and end changes: 0; anything else exits 1.
# The first apply writes the unit into the temp folder and the two config files into MON_CONFIG_DIR, so the plan and the next apply find nothing to change.
bash "$M/install" apply > /dev/null
cmp -s "$ROOT/stacks/monitor/config.yaml" "$T/config/config.yaml" || fail "install did not copy config.yaml"
has "$T/config/storage.yaml" 'storage: {type: sqlite, path: /svr/monitor/data/data.db}'
[ "$(bash "$M/install" plan | tail -n 1)" = "changes: 0" ] || fail "install plan did not end changes: 0"
[ "$(bash "$M/install" apply | tail -n 1)" = "changes: 0" ] || fail "install apply did not end changes: 0"
if bash "$M/install" bogus > /dev/null 2>&1; then fail "install accepted a bogus argument"; fi
if bash "$M/install" > /dev/null 2>&1; then fail "install accepted no argument"; fi

# (4) install over a copy: steps run in name order with the argument, lines print, changes sum, a failing step stops it.
C="$T/copy"
cp -r "$M" "$C"
rm "$C/install.d/10-gatus" "$C/install.d/20-unit" "$C/install.d/30-config" "$C/install.d/40-listen" "$C/install.d/50-backup" # the copy runs only the test's own steps
# shellcheck disable=SC2016 # the step scripts print $1 literally
printf '%s\n' '#!/usr/bin/env bash' 'echo "b: $1"' 'echo "changes: 2"' > "$C/install.d/20-b"
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' 'echo "a: $1"' 'echo "changes: 1"' > "$C/install.d/10-a"
printf '%s\n' '#!/usr/bin/env bash' 'echo "not a step"' > "$C/install.d/15-plain"
chmod +x "$C/install.d/20-b" "$C/install.d/10-a"
bash "$C/install" plan > "$T/order"
[ "$(cat "$T/order")" = "$(printf 'a: plan\nb: plan\nchanges: 3')" ] || fail "install plan order or sum wrong: $(cat "$T/order")"
printf '%s\n' '#!/usr/bin/env bash' 'echo "broken step"' 'exit 3' > "$C/install.d/30-bad"
chmod +x "$C/install.d/30-bad"
if bash "$C/install" apply > "$T/bad" 2>/dev/null; then fail "install exited 0 with a failing step"; fi
grep -Fxq 'broken step' "$T/bad" || fail "install did not print the failing step's line"
! grep -Fq 'changes:' "$T/bad" || fail "install printed a total after a failing step"

# (5) check: the temp root passes the real steps and prints ok; a failing step prints its line and exits 1.
[ "$(bash "$M/check")" = "ok" ] || fail "check on the temp root did not print ok"
printf '%s\n' '#!/usr/bin/env bash' 'echo "not ok: gatus unit missing"' 'exit 1' > "$C/check.d/10-unit"
chmod +x "$C/check.d/10-unit"
if bash "$C/check" > "$T/check.out"; then fail "check exited 0 with a failing step"; fi
has "$T/check.out" "not ok: gatus unit missing"
! grep -Fxq ok "$T/check.out" || fail "check printed ok with a failing step"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$C/check.d/20-fine"
chmod +x "$C/check.d/20-fine"
if bash "$C/check" > "$T/check.out"; then fail "check exited 0 with one failing step and one passing"; fi

echo "ok: monitor-stack.test"
