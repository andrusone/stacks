#!/usr/bin/env bash
# SI-FR-05 MVP 1 (ST420): the installer takes every location from the folder the script is in.
# A copy of this clone under a temp folder (not under $HOME/src) lists its own stacks and reads its own
# clone, with STACKS_DIR unset and HOME pointed at an empty folder. No Go or shell file here names $HOME/src.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
REAL_HOME="$HOME"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Only HOME is emptied: Go keeps its caches and module cache, and never downloads.
export GOCACHE GOMODCACHE GOPROXY=off
GOCACHE="$(go env GOCACHE)"
GOMODCACHE="$(go env GOMODCACHE)"

C="$T/clone"
mkdir -p "$C" "$T/home"
cp -r "$ROOT/stacks" "$ROOT/cmd" "$ROOT/internal" "$ROOT/setup-stacks.sh" "$ROOT/go.mod" "$ROOT/go.sum" "$C/"
case "$C" in "$REAL_HOME/src"|"$REAL_HOME/src/"*) fail "the copy is under $REAL_HOME/src" ;; esac
git -C "$C" init -q || fail "git init failed"
# Only a modified tracked file blocks (SI-FR-06): commit one tracked file, then change it. The copy's other
# files stay untracked and give notes, not blocks.
echo base > "$C/DIRTY"
git -C "$C" add DIRTY || fail "git add failed"
git -C "$C" -c user.name=test -c user.email=test@example.invalid commit -qm base || fail "git commit failed"
echo changed >> "$C/DIRTY"

run() { env -u STACKS_DIR HOME="$T/home" "$C/setup-stacks.sh" "$@"; }

# (1) --help lists the stacks of the copy, from the copy's own stacks/ folder.
run --help > "$T/help" 2> "$T/help.err" || fail "--help exited non-zero: $(cat "$T/help.err")"
grep -Fq "  monitor  Gatus status page" "$T/help" || fail "--help does not list the copy's monitor stack"

# (2) A dry run reads the copy as the clone: its blocked line names the copy's clone folder. The copy is
# modified tracked file in a new git repo, so the clone check must say it has uncommitted changes at $C.
run --stack monitor > "$T/dry" 2> "$T/dry.err" || true
grep -Fq "cannot read the stacks clone" "$T/dry" "$T/dry.err" && fail "the dry run could not read the copy's clone"
grep -Fq "the stacks clone $C has uncommitted changes" "$T/dry" || fail "the dry run did not read the copy's clone at $C"
grep -Fq "STACKS_CLONE is not set" "$T/dry.err" && fail "the script did not export STACKS_CLONE"

echo "ok installer-own-folder"
