#!/usr/bin/env bash
# CORE-FR-06 (ST396): the core stack's install step 05-zone with a local bare repository as origin, a stub named-checkzone and stub chown, in a temp folder.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/05-zone"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: CORE_ROOT points into the temp folder and root commands run as the stubs.
export STUB_DIR="$T" CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="$T/bin/rootcmd"
mkdir -p "$T/bin"
ZONE_FILE=db.core.andrusonline.com
REPO="$T/root/svr/core/data/zone-repo"
ZONE_DST="$T/root/svr/core/data/zone/$ZONE_FILE"

# named-checkzone: passes unless the zone holds the word "broken"; its one error line goes to stderr.
cat > "$T/bin/named-checkzone" <<'STUB'
#!/usr/bin/env bash
echo "named-checkzone $*" >> "$STUB_DIR/calls"
if grep -q broken "$2"; then echo "zone $1: broken record in $2" >&2; exit 1; fi
echo "zone $1/IN: loaded serial 1 OK"
STUB
cat > "$T/bin/rootcmd" <<'STUB'
#!/usr/bin/env bash
echo "root $*" >> "$STUB_DIR/calls"
[ "${1:-}" = -n ] && shift
exec "$@"
STUB
cat > "$T/bin/chown" <<'STUB'
#!/usr/bin/env bash
echo "chown $*" >> "$STUB_DIR/calls"
STUB
# ST440: bind is known unless $STUB_DIR/no-bind exists (a host where bind9 is not installed yet).
cat > "$T/bin/getent" <<'STUB'
#!/usr/bin/env bash
[ -e "$STUB_DIR/no-bind" ] && exit 2
exit 0
STUB
chmod +x "$T/bin/named-checkzone" "$T/bin/rootcmd" "$T/bin/chown" "$T/bin/getent"
export PATH="$T/bin:$PATH"

GOOD=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2')
NEWER=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 2 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.3')
BROKEN=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' 'broken IN A not-an-address')

# make_origin <bare dir> <zone body> [file name]: a bare repository whose main holds one zone file.
make_origin() {
  local bare="$1" body="$2" name="${3:-$ZONE_FILE}" w
  w="$(mktemp -d "$T/work.XXXXXX")"
  git init -q "$w"
  printf '%s\n' "$body" > "$w/$name"
  git -C "$w" add -A
  git -C "$w" -c user.name=test -c user.email=test@example.invalid commit -q -m zone
  git init -q --bare "$bare"
  git -C "$w" push -q "$bare" HEAD:refs/heads/main
  git --git-dir="$bare" symbolic-ref HEAD refs/heads/main
  rm -rf "$w"
}
make_origin "$T/origin.git" "$GOOD"
make_origin "$T/newer.git" "$NEWER"
make_origin "$T/broken.git" "$BROKEN"
make_origin "$T/other.git" "$GOOD" db.other.test

step() { bash "$STEP" "$@"; }
env_for() { printf 'CORE_ZONE_URL=%s\n' "$1" > "$CORE_ENV"; }
reset() { rm -rf "$T/root"; : > "$T/calls"; }
count() { grep -c "^$1" "$T/calls" || true; }

# (1) The step is small, shellcheck-clean and rejects a bad or missing argument.
[ -x "$STEP" ] || fail "05-zone is not executable"
[ "$(wc -l < "$STEP")" -le 120 ] || fail "05-zone is over 120 lines"
shellcheck "$STEP" || fail "shellcheck on 05-zone"
if step bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if step > /dev/null 2>&1; then fail "accepted no argument"; fi

# (2) First run: plan names the clone and the copy and changes nothing; apply clones, copies, owns the copy by bind and checks it.
reset
env_for "$T/origin.git"
[ "$(step plan)" = "$(printf '%s\n' "would: clone $T/origin.git to $REPO" "would: copy $ZONE_FILE to $T/root/svr/core/data/zone" 'changes: 2')" ] \
  || fail "plan on a fresh machine did not name the clone and the copy"
[ ! -e "$REPO" ] && [ ! -e "$ZONE_DST" ] || fail "plan changed the state"
[ "$(count named-checkzone)" -eq 0 ] || fail "plan ran the checker"
[ "$(step apply)" = "$(printf '%s\n' "done: clone $T/origin.git to $REPO" "done: copy $ZONE_FILE to $T/root/svr/core/data/zone" 'changes: 2')" ] \
  || fail "apply on a fresh machine did not print a clone and a copy with changes: 2"
[ -d "$REPO/.git" ] || fail "apply did not clone"
cmp -s "$REPO/$ZONE_FILE" "$ZONE_DST" || fail "apply did not copy the zone file"
grep -Fxq "named-checkzone core.andrusonline.com $ZONE_DST.new" "$T/calls" || fail "the copy was not checked against its \$ORIGIN name"
grep -Fxq "root chown bind $ZONE_DST" "$T/calls" || fail "the copy was not handed to bind"
# ST539: the clone is not made through the root runner; root only moves it into place and gives it to core.
! grep -q '^root git' "$T/calls" || fail "git clone ran through the root runner"
grep -Eq "^root mv .* $REPO\$" "$T/calls" || fail "the clone was not moved into place by root"
grep -Fxq "root chown -R core $REPO" "$T/calls" || fail "the clone was not handed to core"

# (3) A rerun ends changes: 0, and so does the plan after it; it copies and chowns nothing again.
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ "$(count named-checkzone)" -eq 1 ] || fail "rerun checked the zone again"
[ "$(count 'root chown bind')" -eq 1 ] || fail "rerun chowned the copy again"

# (4) A present clone whose origin is not CORE_ZONE_URL is repointed (CORE-FR-12, ST548): plan names it, apply sets the new origin and copies its zone, and the rerun is changes: 0.
env_for "$T/newer.git"
[ "$(step plan)" = "$(printf '%s\n' "would: change the zone origin from $T/origin.git to $T/newer.git" 'changes: 1')" ] \
  || fail "plan with a changed CORE_ZONE_URL did not name the origin change"
grep -q 'ns1 IN A 10.10.0.2' "$ZONE_DST" || fail "plan changed the copy"
[ "$(step apply)" = "$(printf '%s\n' "done: change the zone origin from $T/origin.git to $T/newer.git" "done: copy $ZONE_FILE to $T/root/svr/core/data/zone" 'changes: 2')" ] \
  || fail "apply with a changed CORE_ZONE_URL did not print the origin change and the copy with changes: 2"
[ "$(git -C "$REPO" remote get-url origin)" = "$T/newer.git" ] || fail "apply did not set the clone's origin"
grep -q 'ns1 IN A 10.10.0.3' "$ZONE_DST" || fail "the served zone is not the new origin's"
[ "$(step apply)" = "changes: 0" ] || fail "rerun after the origin change did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after the origin change did not end changes: 0"

# (5) A custom CORE_ZONE_FILE names the file in the origin and the copy.
reset
printf '%s\n' "CORE_ZONE_URL=$T/other.git" 'CORE_ZONE_FILE=db.other.test' > "$CORE_ENV"
step apply > /dev/null || fail "apply with CORE_ZONE_FILE failed"
[ -f "$T/root/svr/core/data/zone/db.other.test" ] || fail "CORE_ZONE_FILE did not name the copy"

# (6) No origin and no copy: exit 1 with one line, and no clone folder.
reset
env_for "$T/none.git"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed with no origin and no copy"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "unreachable origin did not print exactly one line"
[ ! -e "$REPO" ] || fail "unreachable origin left a clone folder"
! grep -q '^done:' "$T/out" || fail "unreachable origin printed done"

# (6b) ST539: a failed clone prints git's own error text, not a line of ours that hides it, and no git clone runs through the root runner.
reset
env_for "$T/none.git"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed a clone that git could not make"; fi
grep -Fq "fatal: repository '$T/none.git' does not exist" "$T/err" || fail "git's own error line did not come through"
! grep -q '^root git' "$T/calls" || fail "a failed clone ran git through the root runner"
[ ! -e "$REPO" ] || fail "a failed clone left a clone folder"

# (7) A zone that fails named-checkzone is removed and the checker's line is the error.
reset
env_for "$T/broken.git"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed a zone that named-checkzone rejected"; fi
grep -Fq 'broken record' "$T/err" || fail "the checker's line did not come through"
[ ! -e "$ZONE_DST" ] || fail "a zone that failed the check was left in place"
! grep -q '^done: copy' "$T/out" || fail "a failed check printed done: copy"

# (8) A missing CORE_ZONE_URL is refused before anything runs.
reset
printf '%s\n' 'CORE_ROLE=primary' > "$CORE_ENV"
if step apply > /dev/null 2> "$T/err"; then fail "apply passed with CORE_ZONE_URL missing"; fi
grep -Fq 'CORE_ZONE_URL' "$T/err" || fail "missing CORE_ZONE_URL did not name the key"
[ ! -s "$T/calls" ] || fail "missing CORE_ZONE_URL still ran a command"

# (9) A present clone without the named file: plan and apply exit 1 with one line and copy nothing.
reset
printf '%s\n' "CORE_ZONE_URL=$T/other.git" 'CORE_ZONE_FILE=db.other.test' > "$CORE_ENV"
step apply > /dev/null || fail "apply did not clone db.other.test"
printf '%s\n' "CORE_ZONE_URL=$T/other.git" > "$CORE_ENV"
for mode in plan apply; do
  if step "$mode" > "$T/out" 2> "$T/err"; then fail "$mode passed a clone without the named zone file"; fi
  [ "$(wc -l < "$T/err")" -eq 1 ] || fail "$mode without the named zone file did not print exactly one line"
  grep -Fq 'db.core.andrusonline.com' "$T/err" || fail "$mode did not name the missing file"
  [ ! -s "$T/out" ] || fail "$mode printed output before failing"
done
[ ! -e "$ZONE_DST" ] || fail "a missing zone file was copied"

# (10) CORE_SUDO with arguments (sudo -n) runs as its own words, through the root wrapper.
reset
env_for "$T/origin.git"
(export CORE_SUDO="$T/bin/rootcmd -n"; step apply > /dev/null) || fail "apply with CORE_SUDO of two words failed"
grep -Eq "^root -n mv .* $REPO\$" "$T/calls" || fail "CORE_SUDO's arguments were not split off the command"
[ -f "$ZONE_DST" ] || fail "apply with CORE_SUDO of two words did not copy the zone"

# (11) A failed clone with a zone copy in place keeps the copy when the core folder is closed to this user (mode 000; the root stub opens it while its command runs).
reset
DATA="$T/root/svr/core/data"
mkdir -p "$(dirname "$ZONE_DST")" && printf '%s\n' "$GOOD" > "$ZONE_DST"
chmod 000 "$DATA"
printf '%s\n' '#!/usr/bin/env bash' 'chmod u+rwx "$STUB_DIR/root/svr/core/data" 2> /dev/null; "$@"; rc=$?; chmod 000 "$STUB_DIR/root/svr/core/data" 2> /dev/null; exit $rc' > "$T/bin/closedcmd"
chmod +x "$T/bin/closedcmd"
env_for "$T/none.git"
status=0
CORE_SUDO="$T/bin/closedcmd" bash "$STEP" apply > "$T/out" 2> "$T/err" || status=$?
chmod u+rwx "$DATA"
[ "$status" -eq 0 ] || fail "apply with a failed clone and a closed core folder exited $status: $(cat "$T/err")"
[ "$(cat "$T/out")" = "changes: 0" ] || fail "apply with a failed clone and a closed core folder did not end changes: 0"
[ "$(cat "$ZONE_DST")" = "$GOOD" ] || fail "the zone copy was lost or changed"

# (11) ST440: with no bind user yet (bind9 not installed), the copy is made and nothing is chowned; 20-bind gives it to bind later.
reset
touch "$T/no-bind"
env_for "$T/origin.git"
step apply > "$T/out" || fail "apply without a bind user failed"
grep -Fxq "done: copy $ZONE_FILE to $T/root/svr/core/data/zone" "$T/out" || fail "no copy without a bind user"
! grep -q 'chown bind' "$T/calls" || fail "chowned the copy before the bind user exists"
rm -f "$T/no-bind"

echo "ok: core-zone.test"
