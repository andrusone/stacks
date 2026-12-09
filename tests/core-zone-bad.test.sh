#!/usr/bin/env bash
# CORE-FR-16 (ST588): a zone that fails named-checkzone never replaces the served copy. Real named-checkzone when on PATH, never stubbed; local bare repositories as origins, stub root runner, chown and getent, in a temp folder.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/05-zone"
CHECK="$ROOT/stacks/core/check.d/20-zone"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# The real checker is the point of this test: without it on PATH there is nothing to prove, and the test says so.
if ! command -v named-checkzone > /dev/null; then
  echo "skip: named-checkzone is not on PATH (bind9-utils); the real check did not run"
  exit 0
fi

export STUB_DIR="$T" CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="$T/bin/rootcmd"
mkdir -p "$T/bin"
ZONE_FILE=db.core.andrusonline.com
REPO="$T/root/svr/core/data/zone-repo"
ZONE_DIR="$T/root/svr/core/data/zone"
ZONE_DST="$ZONE_DIR/$ZONE_FILE"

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
chmod +x "$T/bin/rootcmd" "$T/bin/chown" "$T/bin/getent"
export PATH="$T/bin:$PATH"

GOOD=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2')
NEWER=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 2 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.3')
# The bad record is line 6 of the file: the checker must report it.
BAD=$(printf '%s\n' "$GOOD" 'broken IN A not-an-address')

# make_origin <bare dir> <zone body>: a bare repository whose main holds one zone file, and a working copy kept at $T/work for later commits.
make_origin() {
  local bare="$1" body="$2"
  rm -rf "$T/work" && git init -q "$T/work"
  publish "$body" "$bare" fresh
}
# publish <zone body> <bare dir> [fresh]: commit the body as the zone file and push it to main of the bare repository.
publish() {
  local body="$1" bare="$2"
  printf '%s\n' "$body" > "$T/work/$ZONE_FILE"
  git -C "$T/work" add -A
  git -C "$T/work" -c user.name=test -c user.email=test@example.invalid commit -q -m zone
  if [ "${3:-}" = fresh ]; then git init -q --bare "$bare"; git --git-dir="$bare" symbolic-ref HEAD refs/heads/main; fi
  git -C "$T/work" push -q "$bare" HEAD:refs/heads/main
}
make_origin "$T/origin.git" "$GOOD"

step() { bash "$STEP" "$@"; }
check() { bash "$CHECK"; }
reset() { rm -rf "$T/root"; : > "$T/calls"; }
env_for() { printf 'CORE_ZONE_URL=%s\n' "$1" > "$CORE_ENV"; }
# pull_clone: what 45-zone-timer does before 05-zone apply each time.
pull_clone() { git -C "$REPO" pull -q --ff-only; }
# only_served <dir>: the only thing in the zone folder is the served copy.
only_served() { [ "$(find "$1" -mindepth 1 | wc -l)" -eq 1 ] && [ -e "$ZONE_DST" ]; }

# (1) A good zone is in place and served.
reset
env_for "file://$T/origin.git"
step apply > /dev/null || fail "apply with a good zone failed"
cmp -s "$ZONE_DST" <(printf '%s\n' "$GOOD") || fail "the good zone was not served"
cp "$ZONE_DST" "$T/good.zone"

# (2) A bad zone is pulled: apply exits non-zero with one line naming the file and the checker's line; the served bytes do not change.
publish "$BAD" "$T/origin.git"
pull_clone
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed a zone that named-checkzone rejected"; fi
cmp -s "$ZONE_DST" "$T/good.zone" || fail "a bad pulled zone replaced the served copy"
only_served "$ZONE_DIR" || fail "a bad pulled zone left a staged file in the zone folder"
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a bad pulled zone did not print exactly one line: $(cat "$T/err")"
grep -Fq "$ZONE_FILE" "$T/err" || fail "the line does not name the file"
grep -Fq ':6:' "$T/err" || fail "the line does not name line 6 as the checker reported it: $(cat "$T/err")"
! grep -q '^done: copy' "$T/out" || fail "a bad pulled zone printed done: copy"
# The served last good copy still answers: check passes.
check > /dev/null || fail "check failed with the last good copy in place"

# (3) A good zone pulled after the bad one replaces the old copy.
publish "$NEWER" "$T/origin.git"
pull_clone
step apply > /dev/null || fail "apply with a good zone after a bad one failed"
cmp -s "$ZONE_DST" <(printf '%s\n' "$NEWER") || fail "a good zone did not replace the old copy"
check > /dev/null || fail "check failed after a good zone replaced the old copy"

# (4) A fresh node with only a bad zone has no copy.
bad_origin="$T/bad.git"
make_origin "$bad_origin" "$BAD"
reset
env_for "file://$bad_origin"
if step apply > /dev/null 2> "$T/err"; then fail "a fresh node with only a bad zone passed apply"; fi
[ ! -e "$ZONE_DST" ] || fail "a fresh node with only a bad zone has a copy"
[ -z "$(ls -A "$ZONE_DIR" 2> /dev/null || true)" ] || fail "a fresh node with only a bad zone left a file in the zone folder"
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a fresh node with only a bad zone did not print exactly one line"
grep -Fq "$ZONE_FILE" "$T/err" || fail "the fresh node's line does not name the file"

# (5) check names the file and the line of a bad served copy.
mkdir -p "$ZONE_DIR" && printf '%s\n' "$BAD" > "$ZONE_DST"
if check > "$T/out" 2>&1; then fail "check passed a bad served copy"; fi
[ "$(wc -l < "$T/out")" -eq 1 ] || fail "check did not print exactly one line: $(cat "$T/out")"
grep -Fq 'not ok' "$T/out" || fail "check did not say not ok"
grep -Fq "$ZONE_FILE" "$T/out" || fail "check did not name the file"
grep -Fq ':6:' "$T/out" || fail "check did not name line 6: $(cat "$T/out")"

echo "ok: core-zone-bad.test"
