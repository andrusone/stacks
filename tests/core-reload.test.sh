#!/usr/bin/env bash
# CORE-FR-18 (ST592): a changed zone copy makes BIND reload once and notify the peer once; an unchanged or bad copy makes neither. Stub rndc, named-checkzone, root runner, chown and getent on PATH; a local bare repository as origin; a temp folder.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/05-zone"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

export STUB_DIR="$T" CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="$T/bin/rootcmd"
mkdir -p "$T/bin"
ZONE_FILE=db.core.andrusonline.com
ZONE=core.andrusonline.com
REPO="$T/root/svr/core/data/zone-repo"
ZONE_DST="$T/root/svr/core/data/zone/$ZONE_FILE"

# named-checkzone: passes unless the zone holds the word "broken"; its one error line goes to stderr.
cat > "$T/bin/named-checkzone" <<'STUB'
#!/usr/bin/env bash
if grep -q broken "$2"; then echo "zone $1: broken record in $2" >&2; exit 1; fi
echo "zone $1/IN: loaded serial 1 OK"
STUB
cat > "$T/bin/rootcmd" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = -n ] && shift
exec "$@"
STUB
# rndc: every call is logged in $STUB_DIR/rndc.log; status fails while $STUB_DIR/named-down exists (no running named).
cat > "$T/bin/rndc" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_DIR/rndc.log"
case "$1" in status) [ ! -e "$STUB_DIR/named-down" ] ;; esac
STUB
cat > "$T/bin/chown" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
cat > "$T/bin/getent" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$T/bin/named-checkzone" "$T/bin/rootcmd" "$T/bin/rndc" "$T/bin/chown" "$T/bin/getent"
export PATH="$T/bin:$PATH"

GOOD=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2')
NEWER=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 2 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.3')
BROKEN=$(printf '%s\n' '$ORIGIN core.andrusonline.com.' 'broken IN A not-an-address')

# The origin is a bare repository; the work tree commits each zone body and pushes it to its main.
ORIGIN_GIT="$T/origin.git"
WORK="$T/work"
git init -q --bare "$ORIGIN_GIT"
git --git-dir="$ORIGIN_GIT" symbolic-ref HEAD refs/heads/main
git init -q "$WORK"
# publish <zone body>: commit the body as the zone file and push it to the origin's main.
publish() {
  printf '%s\n' "$1" > "$WORK/$ZONE_FILE"
  git -C "$WORK" add -A
  git -C "$WORK" -c user.name=test -c user.email=test@example.invalid commit -q -m zone
  git -C "$WORK" push -q "$ORIGIN_GIT" HEAD:refs/heads/main
}
# pull_clone: what 45-zone-timer does before 05-zone apply each time.
pull_clone() { git -C "$REPO" pull -q --ff-only; }

step() { bash "$STEP" "$@"; }
# calls: the reload and notify calls made so far, in order.
calls() { grep -E '^(reload|notify)' "$T/rndc.log" 2> /dev/null || true; }
reset_log() { : > "$T/rndc.log"; }

publish "$GOOD"
printf 'CORE_ZONE_URL=%s\n' "$ORIGIN_GIT" > "$CORE_ENV"

# (1) A fresh node: the copy is new, so named reloads once and then notifies the peer once, for the zone name without its dot.
reset_log
step apply > "$T/out" || fail "apply on a fresh node failed"
[ "$(calls)" = "$(printf 'reload\nnotify %s' "$ZONE")" ] || fail "a new copy did not give one reload then one notify: $(calls)"

# (2) An unchanged copy: a rerun makes no reload and no notify.
reset_log
[ "$(step apply)" = "changes: 0" ] || fail "rerun did not end changes: 0"
[ -z "$(calls)" ] || fail "an unchanged copy reloaded or notified: $(calls)"

# (3) A changed copy: one reload and one notify.
publish "$NEWER"
pull_clone
reset_log
step apply > /dev/null || fail "apply with a changed copy failed"
grep -q 'ns1 IN A 10.10.0.3' "$ZONE_DST" || fail "the changed copy was not served"
[ "$(calls)" = "$(printf 'reload\nnotify %s' "$ZONE")" ] || fail "a changed copy did not give one reload then one notify: $(calls)"

# (4) Plan names the change and runs no rndc at all; the apply after it gives the one reload and notify.
publish "$GOOD"
pull_clone
reset_log
step plan > /dev/null || fail "plan with a changed copy failed"
[ ! -s "$T/rndc.log" ] || fail "plan called rndc: $(cat "$T/rndc.log")"
step apply > /dev/null || fail "apply after the plan failed"
[ "$(calls)" = "$(printf 'reload\nnotify %s' "$ZONE")" ] || fail "the apply after plan did not give one reload then one notify: $(calls)"

# (5) A bad zone is pulled: apply fails and neither reload nor notify runs.
publish "$BROKEN"
pull_clone
reset_log
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed a bad zone"; fi
[ -z "$(calls)" ] || fail "a bad zone reloaded or notified: $(calls)"

# (6) No running named (rndc status fails): the copy is made, apply passes with one note: line, and neither reload nor notify runs.
publish "$NEWER"
pull_clone
reset_log
touch "$T/named-down"
step apply > "$T/out" 2> "$T/err" || fail "apply with named not running failed: $(cat "$T/err")"
rm -f "$T/named-down"
grep -q '^note: ' "$T/err" || fail "named not running printed no note: line on stderr"
grep -q 'ns1 IN A 10.10.0.3' "$ZONE_DST" || fail "named not running: the copy was not made"
[ -z "$(calls)" ] || fail "named not running still reloaded or notified: $(calls)"

echo "ok: core-reload.test"
