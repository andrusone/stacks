#!/usr/bin/env bash
# MON-FR-04 (ST315): the monitor's config step. config.yaml is the owner's file (hash pinned), storage.yaml
# holds the sqlite line; apply, rerun and a changed copy, in a temp folder. chown is skipped when not root.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
M="$ROOT/stacks/monitor"
STEP="$M/install.d/30-config"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export MON_CONFIG_DIR="$T/config"
# Root commands run without sudo here, so chown to monitor is a stub that logs its arguments.
S="$T/stub"; mkdir "$S"; export STUB_LOG="$T/log" MON_SUDO='' PATH="$S:$PATH"
# shellcheck disable=SC2016 # the stub scripts read $* at run time
printf '%s\n' '#!/usr/bin/env bash' 'echo "chown $*" >> "$STUB_LOG"' > "$S/chown"; chmod +x "$S/chown"

fail() { echo "FAIL: $*" >&2; exit 1; }

# (1) The copy is the owner's file as of 2026-11-29.
want_hash='43494e45d7ea3d9faef582e8e6ccee88bf88a25887e29aa2741e8f4dac14aebd'
[ "$(sha256sum "$M/config.yaml" | cut -d' ' -f1)" = "$want_hash" ] || fail "config.yaml hash differs from the owner's file"

# (2) plan on an empty folder: two files would be written, nothing is.
out="$(bash "$STEP" plan)"
[ "$out" = "$(printf 'would: config.yaml\nwould: storage.yaml\nchanges: 2')" ] || fail "plan output wrong: $out"
[ ! -e "$MON_CONFIG_DIR" ] || fail "plan wrote the folder"

# (3) apply: config.yaml identical, storage.yaml has the line, mode 640.
out="$(bash "$STEP" apply)"
[ "$out" = "$(printf 'wrote: config.yaml\nwrote: storage.yaml\nchanges: 2')" ] || fail "apply output wrong: $out"
cmp "$M/config.yaml" "$MON_CONFIG_DIR/config.yaml" || fail "config.yaml differs from the stack copy"
[ "$(cat "$MON_CONFIG_DIR/storage.yaml")" = 'storage: {type: sqlite, path: /svr/monitor/data/data.db}' ] || fail "storage.yaml line wrong"
for f in config.yaml storage.yaml; do
  [ "$(stat -c %a "$MON_CONFIG_DIR/$f")" = 640 ] || fail "$f is not mode 640"
done

# (4) a rerun and the plan after it end changes: 0.
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "rerun did not end changes: 0"
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"

# (5) a changed copy is rewritten and counted; plan shows it first.
printf 'edited: true\n' >> "$MON_CONFIG_DIR/config.yaml"
[ "$(bash "$STEP" plan)" = "$(printf 'would: config.yaml\nchanges: 1')" ] || fail "plan missed a changed config.yaml"
[ "$(bash "$STEP" apply)" = "$(printf 'wrote: config.yaml\nchanges: 1')" ] || fail "apply did not rewrite a changed config.yaml"
cmp "$M/config.yaml" "$MON_CONFIG_DIR/config.yaml" || fail "rewritten config.yaml differs from the stack copy"

# (6) no plan or apply argument exits 1.
if bash "$STEP" > /dev/null 2>&1; then fail "accepted no argument"; fi
if bash "$STEP" bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi

# (7) root commands go through MON_SUDO: a sudo stub logs each one, then runs it.
# shellcheck disable=SC2016 # the stub scripts read $* and $@ at run time
printf '%s\n' '#!/usr/bin/env bash' 'echo "sudo $*" >> "$STUB_LOG"' 'exec "$@"' > "$S/sudo"; chmod +x "$S/sudo"
rm -rf "$MON_CONFIG_DIR"; : > "$STUB_LOG"
[ "$(MON_SUDO=sudo bash "$STEP" apply | tail -n 1)" = "changes: 2" ] || fail "apply through sudo did not end changes: 2"
for c in 'sudo mkdir -p' 'sudo install -m 640' 'sudo chown monitor:monitor'; do
  grep -Fq "$c" "$STUB_LOG" || fail "no '$c' through MON_SUDO"
done
: > "$STUB_LOG"
[ "$(MON_SUDO=sudo bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "sudo rerun did not end changes: 0"
! grep -q '^sudo install' "$STUB_LOG" || fail "a rerun installed through sudo"

echo "ok"
