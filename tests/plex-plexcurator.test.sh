#!/usr/bin/env bash
# PLEX-FR-05 (ST408): the plex stack's install step 40-plexcurator, run from a temp copy of the stack tree with fixtures, a temp root,
# a stub sudo that logs its calls (and skips chown, since the test runs as a normal user) and a stub systemctl that logs its calls.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
has() { grep -Eq -- "$2" "$1" || fail "$1 lacks a line matching: $2"; }
hasnt() { if grep -Eq -- "$2" "$1"; then fail "$1 has a line matching: $2"; fi; }

# The step runs from its place in a temp copy of the stack, so its default paths resolve to fixtures.
TREE="$T/tree/stacks/plex"
STEP="$TREE/install.d/40-plexcurator"
mkdir -p "$TREE/install.d" "$TREE/deploy" "$TREE/plexcurator/sub" "$T/bin"
cp "$ROOT/stacks/plex/install.d/40-plexcurator" "$STEP"
chmod +x "$STEP"
echo 'x = 1' > "$TREE/plexcurator/__init__.py"
echo 'y = 2' > "$TREE/plexcurator/sub/cli.py"
for u in plexcurator.service plexcurator-backup.service; do
  printf 'User=@USER@\nWorkingDirectory=@INSTALL@\nEnvironment=PLEXCURATOR_CONFIG=@CONFIG@\nRequiresMountsFor=@MOUNTS@\nEnvironment=APPDATA=@APPDATA@\n' > "$TREE/deploy/$u"
done
for u in plexcurator.timer plexcurator-backup.timer; do echo 'OnCalendar=*-*-* 04:15:00' > "$TREE/deploy/$u"; done
echo 'mode = "observe"' > "$TREE/config.example.toml"

# Nothing here may touch the real system: every root command goes through the stub sudo, and paths sit under the temp root.
export PLEX_ROOT="$T/root" PLEX_SUDO="$T/bin/sudo -n" STUB_CALLS="$T/calls" PATH="$T/bin:$PATH"
cat > "$T/bin/sudo" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = -n ] && shift
echo "$*" >> "$STUB_CALLS"
[ "${1:-}" = chown ] && exit 0
exec "$@"
STUB
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_CALLS"
STUB
chmod +x "$T/bin/sudo" "$T/bin/systemctl"
D="$PLEX_ROOT/opt/plex/plexcurator/plexcurator"
C="$PLEX_ROOT/svr/plex/config/plexcurator.toml"
U="$PLEX_ROOT/etc/systemd/system"

# (1) A missing plexcurator folder is one line and exit 1, and nothing is written; a bogus argument is refused.
mv "$TREE/plexcurator" "$T/away"
if bash "$STEP" apply > "$T/out" 2>&1; then fail "accepted a missing folder"; fi
[ "$(wc -l < "$T/out")" -eq 1 ] || fail "a missing folder did not give one line"
[ ! -e "$PLEX_ROOT" ] || fail "a missing folder wrote something"
mv "$T/away" "$TREE/plexcurator"
if bash "$STEP" bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi

# (2) plan writes nothing and counts six changes: the folder, four units and the config.
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 6" ] || fail "plan did not end changes: 6"
[ ! -e "$PLEX_ROOT" ] || fail "plan wrote something"

# (3) apply copies the folder, writes the four units with this layout's paths, copies the config, reloads once and never enables a timer.
out="$(bash "$STEP" apply)"
[ "$(tail -n 1 <<< "$out")" = "changes: 6" ] || fail "apply did not end changes: 6"
grep -q '^warning: placeholders left as they are in the units: @APPDATA@$' <<< "$out" || fail "no warning names @APPDATA@"
diff -r "$TREE/plexcurator" "$D" > /dev/null || fail "the copied tree is not identical to the source"
for u in plexcurator.service plexcurator.timer plexcurator-backup.service plexcurator-backup.timer; do [ -f "$U/$u" ] || fail "$u was not written"; done
has "$U/plexcurator.service" '^User=plex$'
has "$U/plexcurator.service" '^WorkingDirectory=/opt/plex/plexcurator$'
has "$U/plexcurator.service" '^Environment=PLEXCURATOR_CONFIG=/svr/plex/config/plexcurator.toml$'
has "$U/plexcurator.service" '^RequiresMountsFor=/nas/plex$'
has "$U/plexcurator-backup.service" '^Environment=APPDATA=@APPDATA@$'
hasnt "$U/plexcurator.service" '@(INSTALL|CONFIG|USER|MOUNTS)@'
cmp -s "$TREE/deploy/plexcurator.timer" "$U/plexcurator.timer" || fail "a timer was not copied as it is"
cmp -s "$TREE/config.example.toml" "$C" || fail "the config was not copied from the example"
has "$STUB_CALLS" '^chown -R root:root '
has "$STUB_CALLS" '^systemctl daemon-reload$'
hasnt "$STUB_CALLS" 'systemctl (enable|disable|start|stop|restart)'

# (4) A rerun changes nothing and calls no root write; plan agrees; with no sudo the rerun still works; a kept config is not overwritten.
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "rerun did not end changes: 0"
hasnt "$STUB_CALLS" '^(systemctl|chown|install|cp|rm|mkdir) '
[ "$(PLEX_SUDO="" bash "$STEP" plan | tail -n 1)" = "changes: 0" ] || fail "rerun without sudo did not end changes: 0"
echo 'mode = "reclaim"' > "$C"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "a kept config counted as a change"
has "$C" '^mode = "reclaim"$'

# (5) A changed source file copies the folder again and changes no unit, so no daemon-reload.
echo 'y = 3' > "$TREE/plexcurator/sub/cli.py"
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 1" ] || fail "a changed source did not end changes: 1"
diff -r "$TREE/plexcurator" "$D" > /dev/null || fail "the copy did not follow the source"
hasnt "$STUB_CALLS" 'daemon-reload'

# (6) A changed unit is written again and reloads systemd.
echo 'junk' >> "$U/plexcurator.timer"
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 1" ] || fail "a changed unit did not end changes: 1"
cmp -s "$TREE/deploy/plexcurator.timer" "$U/plexcurator.timer" || fail "the unit was not restored"
has "$STUB_CALLS" '^systemctl daemon-reload$'

[ "$(wc -l < "$STEP")" -le 120 ] || fail "40-plexcurator is over 120 lines"
echo "ok: plex-plexcurator.test"
