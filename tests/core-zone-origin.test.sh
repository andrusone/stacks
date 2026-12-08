#!/usr/bin/env bash
# CORE-FR-12 (ST548): a changed CORE_ZONE_URL takes effect on rerun: 05-zone repoints the present clone and refreshes the copy, with local bare repositories as origins, stub checker and stub chown, in a temp folder.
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
cat > "$T/bin/getent" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$T/bin/named-checkzone" "$T/bin/rootcmd" "$T/bin/chown" "$T/bin/getent"
export PATH="$T/bin:$PATH"

FIRST=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2')
SECOND=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 2 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.3')

# make_origin <bare dir> <zone body>: a bare repository whose main holds one zone file.
make_origin() {
  local bare="$1" body="$2" w
  w="$(mktemp -d "$T/work.XXXXXX")"
  git init -q "$w"
  printf '%s\n' "$body" > "$w/$ZONE_FILE"
  git -C "$w" add -A
  git -C "$w" -c user.name=test -c user.email=test@example.invalid commit -q -m zone
  git init -q --bare "$bare"
  git -C "$w" push -q "$bare" HEAD:refs/heads/main
  git --git-dir="$bare" symbolic-ref HEAD refs/heads/main
  rm -rf "$w"
}
make_origin "$T/first.git" "$FIRST"
make_origin "$T/second.git" "$SECOND"

step() { bash "$STEP" "$@"; }
env_for() { printf 'CORE_ZONE_URL=%s\n' "$1" > "$CORE_ENV"; }
origin_of() { git -C "$REPO" remote get-url origin; }

# (1) The step stays small and shellcheck-clean.
[ "$(wc -l < "$STEP")" -le 120 ] || fail "05-zone is over 120 lines"
shellcheck "$STEP" || fail "shellcheck on 05-zone"

# (2) Apply with the first origin: the clone and the copy are made.
env_for "$T/first.git"
step apply > /dev/null || fail "first apply failed"
grep -q 'ns1 IN A 10.10.0.2' "$ZONE_DST" || fail "first apply did not copy the first zone"

# (3) CORE_ZONE_URL changed: plan names the change and changes nothing.
env_for "$T/second.git"
out="$(step plan)"
grep -Fxq "would: change the zone origin from $T/first.git to $T/second.git" <<< "$out" || fail "plan did not say would: change the zone origin"
[ "$(origin_of)" = "$T/first.git" ] || fail "plan changed the clone's origin"
grep -q 'ns1 IN A 10.10.0.2' "$ZONE_DST" || fail "plan changed the copy"

# (4) apply repoints the clone, makes the served zone the second one, and checks it.
# The copy follows the clone, so apply also copies the new zone (plan cannot know that until the fetch).
[ "$(step apply)" = "$(printf '%s\n' "done: change the zone origin from $T/first.git to $T/second.git" "done: copy $ZONE_FILE to $T/root/svr/core/data/zone" 'changes: 2')" ] \
  || fail "apply did not print the origin change and the copy with changes: 2"
[ "$(origin_of)" = "$T/second.git" ] || fail "apply did not set the clone's origin"
grep -q 'ns1 IN A 10.10.0.3' "$ZONE_DST" || fail "served zone is not the second origin's"
[ "$(grep -c '^named-checkzone' "$T/calls")" -eq 2 ] || fail "the new copy was not checked"
[ ! -e "$REPO.old" ] || fail "the old clone was left beside the new one"

# (5) The next plan and apply end changes: 0.
[ "$(step plan)" = "changes: 0" ] || fail "plan after the change did not end changes: 0"
[ "$(step apply)" = "changes: 0" ] || fail "rerun after the change did not end changes: 0"

# (6) An unreadable new origin: exit 1 with git's own error line, and the first clone and copy are untouched.
env_for "$T/first.git"
step apply > /dev/null || fail "apply back to the first origin failed"
env_for "$T/none.git"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed with an unreadable new origin"; fi
grep -Fq "fatal: repository '$T/none.git' does not exist" "$T/err" || fail "git's own error line did not come through"
[ "$(origin_of)" = "$T/first.git" ] || fail "a failed fetch changed the clone's origin"
grep -q 'ns1 IN A 10.10.0.2' "$ZONE_DST" || fail "a failed fetch changed the served zone"
[ ! -e "$REPO.old" ] || fail "a failed fetch left the old clone set aside"
! grep -q '^done:' "$T/out" || fail "a failed fetch printed done"

# (7) Plan does not fetch, so it still names the change with an unreadable new origin.
env_for "$T/none.git"
out="$(step plan)"
grep -Fxq "would: change the zone origin from $T/first.git to $T/none.git" <<< "$out" || fail "plan with an unreadable origin did not name the change"

echo "ok: core-zone-origin.test"
