#!/usr/bin/env bash
# PLEX-FR-08 (ST598): install.d/25-settings and check.d/70-settings, with a stub curl that models Plex's /:/prefs (read and PUT) and checks the token, in a temp root.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
SET="$ROOT/stacks/plex/install.d/25-settings"
CHK="$ROOT/stacks/plex/check.d/70-settings"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

STUB_CRED="test-token-not-real-5d2c"
export STUB_DIR="$T/state" PLEX_ROOT="$T/root" PLEX_SUDO="" PLEX_API="http://127.0.0.1:32400"
mkdir -p "$T/bin" "$STUB_DIR" "$T/root/svr/plex/data/Plex Media Server"
export PATH="$T/bin:$PATH"

# curl: the identity file marks Plex up (else connection refused, 7). -K reads the token config; a wrong token is 401 (22).
# GET /:/prefs prints $STUB_DIR/prefs (id=value lines) as Setting elements; PUT --data-urlencode id=value updates it.
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_DIR/calls"
[ -f "$STUB_DIR/up" ] || exit 7
cfg=""; put=0; kv=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -K) cfg="$(cat "$2")"; shift ;;
    -X) [ "$2" = PUT ] && put=1; shift ;;
    --data-urlencode) kv="$2"; shift ;;
    http*) url="$1" ;;
  esac
  shift
done
case "$url" in
  */identity) exit 0 ;;
  */:/prefs) ;;
  *) exit 7 ;;
esac
grep -Fq "X-Plex-Token: $(cat "$STUB_DIR/token" 2> /dev/null)" <<< "$cfg" || exit 22
if [ "$put" = 1 ]; then
  echo "PUT $kv" >> "$STUB_DIR/calls"
  id="${kv%%=*}"; val="${kv#*=}"
  grep -v "^$id=" "$STUB_DIR/prefs" > "$STUB_DIR/prefs.new" || true
  printf '%s=%s\n' "$id" "$val" >> "$STUB_DIR/prefs.new"
  mv "$STUB_DIR/prefs.new" "$STUB_DIR/prefs"
  exit 0
fi
echo "GET /:/prefs" >> "$STUB_DIR/calls"
echo '<MediaContainer size="0">'
while IFS='=' read -r id val; do
  printf '<Setting id="%s" label="x" type="text" default="" value="%s" hidden="0" />\n' "$id" "$val"
done < "$STUB_DIR/prefs"
echo '</MediaContainer>'
STUB
chmod +x "$T/bin/curl"

PREFS_FILE="$T/root/svr/plex/data/Plex Media Server/Preferences.xml"
# healthy: claimed, Plex up, the four settings as the story wants them. Each case breaks one part.
healthy() {
  rm -f "$STUB_DIR/calls"
  echo "$STUB_CRED" > "$STUB_DIR/token"
  : > "$STUB_DIR/up"
  printf '%s\n' 'autoEmptyTrash=0' 'PublishServerOnPlexOnlineKey=0' 'LanNetworksBandwidth=10.10.0.0/16' 'FriendlyName=Andrus Plex' > "$STUB_DIR/prefs"
  printf '<Preferences PlexOnlineToken="%s" FriendlyName="Andrus Plex" />\n' "$STUB_CRED" > "$PREFS_FILE"
  : > "$STUB_DIR/calls"
}
# set_pref ID VALUE: change one setting in the stub's state.
set_pref() { grep -v "^$1=" "$STUB_DIR/prefs" > "$STUB_DIR/prefs.new" || true; printf '%s=%s\n' "$1" "$2" >> "$STUB_DIR/prefs.new"; mv "$STUB_DIR/prefs.new" "$STUB_DIR/prefs"; }
puts() { grep -c '^PUT ' "$STUB_DIR/calls" 2> /dev/null || true; }
# run <script> <mode>: sets rc to the exit status and out to everything it printed.
run() { rc=0; out="$(bash "$1" "$2" 2>&1)" || rc=$?; }
last() { printf '%s\n' "$out" | tail -n 1; }

# (1) Each step is small, executable and shellcheck-clean.
[ -x "$SET" ] && [ -x "$CHK" ] || fail "25-settings or 70-settings is not executable"
[ "$(wc -l < "$SET")" -le 90 ] || fail "25-settings is over 90 lines"
[ "$(wc -l < "$CHK")" -le 60 ] || fail "70-settings is over 60 lines"
shellcheck "$SET" "$CHK" || fail "shellcheck"

# (2) Healthy: the plan ends changes: 0, the check prints nothing and exits 0, and nothing is written.
healthy; run "$SET" plan
[ "$rc" -eq 0 ] && [ "$(last)" = "changes: 0" ] || fail "healthy plan: rc $rc, last '$(last)'"
[ "$(puts)" -eq 0 ] || fail "healthy plan wrote a setting"
healthy; run "$CHK" check
[ "$rc" -eq 0 ] && [ -z "$out" ] || fail "healthy check: rc $rc, output '$out'"

# (3) EmptyTrash on: the plan names it, apply turns it off, and the check says not ok while it is on.
healthy; set_pref autoEmptyTrash 1
run "$SET" plan
printf '%s\n' "$out" | grep -Fq 'would: set' || fail "EmptyTrash on: plan does not say it would set anything"
printf '%s\n' "$out" | grep -Fq 'autoEmptyTrash' || fail "EmptyTrash on: plan does not name autoEmptyTrash"
[ "$(last)" = "changes: 1" ] || fail "EmptyTrash on: plan does not end changes: 1, got '$(last)'"
[ "$(puts)" -eq 0 ] || fail "plan wrote a setting"
run "$CHK" check
[ "$rc" -eq 1 ] || fail "EmptyTrash on: check exit $rc, want 1"
[ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ] || fail "EmptyTrash on: check did not print exactly one line: '$out'"
printf '%s\n' "$out" | grep -Fq 'not ok: autoEmptyTrash is 1, want 0' || fail "EmptyTrash on: check does not name it: '$out'"
run "$SET" apply
[ "$rc" -eq 0 ] && [ "$(last)" = "changes: 1" ] || fail "EmptyTrash on: apply rc $rc, last '$(last)'"
[ "$(puts)" -eq 1 ] || fail "EmptyTrash on: apply made $(puts) writes, want 1"
run "$CHK" check
[ "$rc" -eq 0 ] && [ -z "$out" ] || fail "after apply, check: rc $rc, output '$out'"

# (4) Apply twice, then plan: the second apply and the plan end changes: 0 and write nothing.
healthy; set_pref autoEmptyTrash 1; set_pref FriendlyName "Old Name"
run "$SET" apply
[ "$(last)" = "changes: 2" ] || fail "two wrong: apply ends '$(last)', want changes: 2"
[ "$(puts)" -eq 2 ] || fail "two wrong: apply made $(puts) writes, want 2"
: > "$STUB_DIR/calls"
run "$SET" apply
[ "$rc" -eq 0 ] && [ "$(last)" = "changes: 0" ] || fail "second apply: '$(last)', want changes: 0"
[ "$(puts)" -eq 0 ] || fail "second apply wrote a setting"
run "$SET" plan
[ "$(last)" = "changes: 0" ] || fail "plan after apply: '$(last)', want changes: 0"

# (5) Exactly one wrong setting gives exactly one change, for each of the four.
for pair in 'PublishServerOnPlexOnlineKey 1' 'LanNetworksBandwidth 192.168.0.0/24' 'FriendlyName Other'; do
  healthy; set_pref "${pair% *}" "${pair#* }"
  run "$SET" apply
  [ "$(last)" = "changes: 1" ] || fail "one wrong ($pair): apply ends '$(last)'"
  [ "$(puts)" -eq 1 ] || fail "one wrong ($pair): $(puts) writes"
  run "$CHK" check
  [ "$rc" -eq 0 ] || fail "one wrong ($pair): after apply the check says '$out'"
done

# (6) Check order: EmptyTrash first, and each wrong setting gets its own line.
healthy; set_pref autoEmptyTrash 1; set_pref FriendlyName Other
run "$CHK" check
[ "$rc" -eq 1 ] && [ "$(printf '%s\n' "$out" | grep -c .)" -eq 2 ] || fail "two wrong: check rc $rc, lines: '$out'"
[ "$(printf '%s\n' "$out" | head -n 1)" = "not ok: autoEmptyTrash is 1, want 0" ] || fail "EmptyTrash is not the first line: '$out'"
printf '%s\n' "$out" | grep -Fq 'not ok: FriendlyName is Other, want Andrus Plex' || fail "the name line is missing: '$out'"

# (7) Plex not up yet: one note, no change, changes: 0; the check says not ok, one line.
healthy; rm -f "$STUB_DIR/up"
run "$SET" apply
[ "$rc" -eq 0 ] && [ "$(printf '%s\n' "$out" | grep -c .)" -eq 2 ] || fail "Plex down: apply rc $rc, output '$out'"
printf '%s\n' "$out" | grep -q '^note: ' || fail "Plex down: no note line"
[ "$(last)" = "changes: 0" ] || fail "Plex down: apply does not end changes: 0"
run "$CHK" check
[ "$rc" -eq 1 ] && [ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ] || fail "Plex down: check rc $rc, output '$out'"

# (8) No token yet (not claimed): one note, no change, nothing printed of a token.
healthy; printf '<Preferences FriendlyName="Andrus Plex" />\n' > "$PREFS_FILE"; set_pref autoEmptyTrash 1
run "$SET" apply
[ "$rc" -eq 0 ] && [ "$(last)" = "changes: 0" ] || fail "no token: apply rc $rc, output '$out'"
[ "$(puts)" -eq 0 ] || fail "no token: apply wrote a setting"
printf '%s\n' "$out" | grep -q '^note: ' || fail "no token: no note line"

# (9) The token is never printed: no output line of any case holds it, and the stub saw it only in the -K config.
healthy; set_pref autoEmptyTrash 1
all="$(bash "$SET" apply 2>&1; bash "$CHK" check 2>&1 || true)"
! printf '%s\n' "$all" | grep -Fq "$STUB_CRED" || fail "the token was printed"
! grep -Fq "$STUB_CRED" "$STUB_DIR/calls" || fail "the token was written to a call's arguments"

echo "ok: plex-settings.test"
