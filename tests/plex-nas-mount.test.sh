#!/usr/bin/env bash
# shellcheck disable=SC2016 # the stub scripts are written literally: their $ belong to the stubs, not to this file
# PLEX-FR-01 (ST432): the plex stack's install step 05-nas-mount, with a temp root, a stub mountpoint, a logging sudo, and stubs for later steps.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/plex/install.d/05-nas-mount"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
run() { RC=0; OUT="$("$@" 2>&1)" || RC=$?; }
export PLEX_ROOT="$T/root" PLEX_SUDO="$T/bin/sudo -n" STUB_CALLS="$T/calls" STUB_STATE="$T/state" STUB_RAN="$T/ran"
export PATH="$T/bin:$PATH"
MP="$PLEX_ROOT/nas/plex"
BLOCKED="blocked: $MP is not mounted: mount the media share there (see the Try it), then rerun"
mkdir -p "$T/bin" "$T/state" "$MP"

# Nothing here touches the real system. sudo logs and runs its command; mountpoint reads a state file;
# later steps' commands (apt-get, systemctl, curl) log to $STUB_RAN and fail.
printf '#!/usr/bin/env bash\necho "sudo $*" >> "$STUB_CALLS"\n[ "$1" = -n ] && shift\nexec "$@"\n' > "$T/bin/sudo"
printf '#!/usr/bin/env bash\n[ "$1" = -q ] && shift\ngrep -Fxq -- "$1" "$STUB_STATE/mounted" 2> /dev/null\n' > "$T/bin/mountpoint"
printf '#!/usr/bin/env bash\necho "$(basename "$0") $*" >> "$STUB_RAN"\nexit 1\n' > "$T/ran.sh"
for c in apt-get systemctl curl; do ln -s "$T/ran.sh" "$T/bin/$c"; done
chmod +x "$T/bin/sudo" "$T/bin/mountpoint" "$T/ran.sh"

# (1) /nas/plex is a folder but not a mount (a stopped automount): plan and apply are blocked, one line, exit 1.
for mode in plan apply; do run bash "$STEP" "$mode"; [ "$RC" = 1 ] && [ "$OUT" = "$BLOCKED" ] || fail "$mode unmounted: exit $RC: $OUT"; done

# (2) Mounted and listable: changes 0 in both modes.
echo "$MP" > "$T/state/mounted"; touch "$MP/fixture.mkv"
for mode in plan apply; do run bash "$STEP" "$mode"; [ "$RC" = 0 ] && [ "$OUT" = "changes: 0" ] || fail "$mode mounted: exit $RC: $OUT"; done
rm -f "$T/state/mounted"

# (3) Blocked, the installer stops at this step: no later step runs a command.
run bash "$ROOT/stacks/plex/install" apply
[ "$RC" = 1 ] && [[ "$OUT" == *"$BLOCKED"* ]] || fail "install apply: exit $RC: $OUT"
[ ! -e "$T/ran" ] || fail "a later step ran: $(cat "$T/ran")"

# (4) Every nas_paths entry is checked; the first unmounted one is named.
mkdir -p "$T/multi/install.d" "$PLEX_ROOT/nas/a" "$PLEX_ROOT/nas/b"
cp "$STEP" "$T/multi/install.d/"; printf 'nas_paths = ["/nas/a", "/nas/b"]\n' > "$T/multi/stack.toml"
echo "$PLEX_ROOT/nas/a" > "$T/state/mounted"
run bash "$T/multi/install.d/05-nas-mount" plan
[ "$OUT" = "${BLOCKED/\/nas\/plex/\/nas\/b}" ] || fail "two paths: $OUT"

# (5) stack.toml unreadable: only /nas/plex under the root is checked.
mkdir -p "$T/bare/install.d"; cp "$STEP" "$T/bare/install.d/"
run bash "$T/bare/install.d/05-nas-mount" plan
[ "$OUT" = "$BLOCKED" ] || fail "no stack.toml: $OUT"

# (6) Sudo cannot run: one sudo line, not a false "not mounted".
run env PLEX_SUDO=false bash "$STEP" plan
[ "$RC" = 1 ] && [[ "$OUT" == "blocked: sudo would not run"* ]] || fail "no sudo: exit $RC: $OUT"
echo "ok: plex-nas-mount"
