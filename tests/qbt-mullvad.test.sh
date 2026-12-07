#!/usr/bin/env bash
# QBT-FR-12 (ST414): the qbt stack's install step 10-mullvad with stubs for curl, gpg, apt-get, dpkg-query, systemctl and mullvad in a temp folder.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/qbt/install.d/10-mullvad"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here touches the real system: root commands go through a logging wrapper; the key and list sit under QBT_ROOT.
ACCT="1111222233334444"
FPR="A1198702FC3E0A09A9AE5B75D5A1D4F266DE8DDF"
mkdir -p "$T/bin" "$T/tmp"
export STUB_DIR="$T" TMPDIR="$T/tmp" QBT_ENV="$T/qbt.env" QBT_ROOT="$T/root" QBT_SUDO="$T/bin/rootcmd -n" PATH="$T/bin:$PATH"
printf 'MULLVAD_ACCOUNT="%s"  \r\n' "$ACCT" > "$QBT_ENV"
KEY="$T/root/usr/share/keyrings/mullvad-keyring.asc"
LIST="$T/root/etc/apt/sources.list.d/mullvad.list"

cat > "$T/bin/rootcmd" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = -n ] && shift
echo "$*" >> "$STUB_DIR/calls"
exec "$@"
STUB
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_DIR/curl"
while [ $# -gt 0 ]; do if [ "$1" = -o ]; then echo KEY > "$2"; exit 0; fi; shift; done
exit 1
STUB
cat > "$T/bin/gpg" <<'STUB'
#!/usr/bin/env bash
echo "fpr:::::::::$(cat "$STUB_DIR/fpr"):"
STUB
cat > "$T/bin/dpkg-query" <<'STUB'
#!/usr/bin/env bash
[ -f "$STUB_DIR/version" ] || exit 1
cat "$STUB_DIR/version"
STUB
cat > "$T/bin/apt-get" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in mullvad-vpn=*) echo "${a#mullvad-vpn=}" > "$STUB_DIR/version" ;; esac; done
STUB
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "is-enabled --quiet mullvad-daemon") [ -f "$STUB_DIR/enabled" ] ;;
  "is-active --quiet mullvad-daemon") [ -f "$STUB_DIR/active" ] ;;
  "enable --now mullvad-daemon") touch "$STUB_DIR/enabled" "$STUB_DIR/active" ;;
  *) echo "stub: unexpected systemctl $*" >&2; exit 1 ;;
esac
STUB
# The login reads the number on stdin; the stub keeps what it read in login_seen, never in its arguments.
cat > "$T/bin/mullvad" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  account)
    if [ "$2" = get ]; then
      if [ -f "$STUB_DIR/loggedin" ]; then echo "Mullvad account: logged in"; else echo "Not logged in on any account"; fi
    else cat > "$STUB_DIR/login_seen"; touch "$STUB_DIR/loggedin"; fi ;;
  auto-connect | lockdown-mode | lan)
    if [ "$2" = get ]; then echo "Setting: $(cat "$STUB_DIR/$1")"; else echo "$3" > "$STUB_DIR/$1"; fi ;;
  status) if [ -f "$STUB_DIR/connected" ]; then echo "Connected to test relay"; else echo "Disconnected"; fi ;;
  connect) [ -f "$STUB_DIR/never_connect" ] || touch "$STUB_DIR/connected" ;;
  *) echo "stub: unexpected mullvad $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$T/bin"/*

step() { bash "$STEP" "$@"; }
# reset: a clean host: no key, no list, no package, no daemon, logged out, every setting wrong.
reset() {
  rm -rf "$T/root" "$T/enabled" "$T/active" "$T/version" "$T/loggedin" "$T/login_seen" "$T/curl" "$T/calls" "$T/auto-connect" "$T/lockdown-mode" "$T/lan" "$T/connected" "$T/never_connect"
  echo "$FPR" > "$T/fpr"; printf 'off\n' > "$T/auto-connect"; printf 'off\n' > "$T/lockdown-mode"; printf 'block\n' > "$T/lan"; : > "$T/calls"
}
# acts: the root commands that changed something (queries and install's own temp-file call are left out).
acts() { grep -v -e ' get$' -e ' status$' -e '^install ' "$T/calls" || true; }
MANY="changes: 9"
# (1) Executable, small, shellcheck-clean, and rejects a bad or missing argument.
if ! { [ -x "$STEP" ] && [ "$(wc -l < "$STEP")" -le 120 ] && shellcheck "$STEP"; }; then fail "10-mullvad: not executable, over 120 lines, or not shellcheck-clean"; fi
if step bogus > /dev/null 2>&1 || step > /dev/null 2>&1; then fail "accepted a bad or missing argument"; fi

# (2) From a clean host plan lists eight changes and changes nothing.
reset
[ "$(step plan)" = "$(printf '%s\n' "would: save the Mullvad key to $KEY" "would: write $LIST, then apt-get update" \
  'would: install mullvad-vpn 2026.5' 'would: enable and start mullvad-daemon' "would: log in to the Mullvad account from $QBT_ENV" \
  'would: mullvad auto-connect set on' 'would: mullvad lockdown-mode set on' 'would: mullvad lan set allow' \
  'would: mullvad connect, wait for Connected' "$MANY")" ] || fail "plan from clean is wrong"
[ ! -e "$KEY" ] && [ ! -e "$LIST" ] && [ ! -s "$T/curl" ] || fail "plan wrote or fetched something"
[ -z "$(acts)" ] || fail "plan ran a change"

# (3) Apply from clean: the key (right fingerprint), the source, apt, the pinned package, the daemon, the login, the settings, in that order.
reset
[ "$(step apply)" = "$(printf '%s\n' "done: save the Mullvad key to $KEY" "done: write $LIST, apt-get update" \
  'done: install mullvad-vpn 2026.5' 'done: enable and start mullvad-daemon' "done: log in to the Mullvad account from $QBT_ENV" \
  'done: mullvad auto-connect set on' 'done: mullvad lockdown-mode set on' 'done: mullvad lan set allow' \
  'done: mullvad connect, Connected' "$MANY")" ] || fail "apply from clean is wrong"
[ "$(grep -c '^install -D -m 0644 ' "$T/calls")" -eq 1 ] || fail "key was not installed once"
[ "$(acts)" = "$(printf '%s\n' "mkdir -p $(dirname "$LIST")" "tee $LIST" 'apt-get update' 'apt-get install -y mullvad-vpn=2026.5' \
  'systemctl enable --now mullvad-daemon' 'mullvad account login' 'mullvad auto-connect set on' 'mullvad lockdown-mode set on' 'mullvad lan set allow' \
  'mullvad connect')" ] \
  || fail "apply order is wrong: $(acts)"
grep -qx 'deb \[signed-by=/usr/share/keyrings/mullvad-keyring.asc\] https://repository.mullvad.net/deb/stable stable main' "$LIST" || fail "source list text is wrong"

# (4) A rerun, and a plan after it, change nothing.
: > "$T/calls"
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ -z "$(acts)" ] || fail "rerun ran a change: $(acts)"

# (5) A wrong fingerprint is refused in one line, and nothing is installed, written or run after the fetch.
reset
echo "0000000000000000000000000000000000000000" > "$T/fpr"
if step apply > "$T/out" 2> "$T/err"; then fail "accepted a wrong fingerprint"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "wrong fingerprint did not print one line"
[ ! -s "$T/out" ] || fail "wrong fingerprint printed a change"
[ ! -e "$KEY" ] && [ ! -e "$LIST" ] && [ ! -s "$T/calls" ] || fail "wrong fingerprint installed something"
[ -z "$(ls -A "$T/tmp")" ] || fail "the fetched key was left behind"

# (6) A package at another version counts as a change; at the pin it does not.
reset; step apply > /dev/null
echo 2026.4 > "$T/version"
[ "$(step plan)" = "$(printf '%s\n' 'would: install mullvad-vpn 2026.5' 'changes: 1')" ] || fail "another version was not counted"
step apply > /dev/null
[ "$(cat "$T/version")" = 2026.5 ] || fail "apply did not move the package to the pin"
[ "$(step apply)" = "changes: 0" ] || fail "package at the pin was counted"

# (7) Logged out with MULLVAD_ACCOUNT unset: one line, and nothing is logged in.
reset
printf 'OTHER=1\n' > "$T/none.env"
if QBT_ENV="$T/none.env" step plan > /dev/null 2> "$T/err"; then fail "logged out without an account passed"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] && [ ! -s "$T/login_seen" ] || fail "missing account: not one line, or a login ran"

# (8) Each setting wrong in turn: only that one is set again.
reset; step apply > /dev/null
for pair in "auto-connect on" "lockdown-mode on" "lan allow"; do
  name="${pair% *}"; want="${pair#* }"
  printf 'off\n' > "$T/$name"
  [ "$(step apply)" = "$(printf '%s\n' "done: mullvad $name set $want" 'changes: 1')" ] || fail "$name was not set alone"
done

# (9) The account reaches login on stdin only: never on a command line, in output, or in a file (the env file and the stub's stdin copy aside), and no temp file is left.
reset; step apply > /dev/null 2>&1
[ "$(cat "$T/login_seen")" = "$ACCT" ] || fail "the account did not reach login on stdin"
if grep -rl -- "$ACCT" "$T" | grep -v -e '/qbt\.env$' -e '/login_seen$' | grep -q . || grep -q -- "$ACCT" "$T/calls"; then fail "the account number leaked"; fi
[ -z "$(ls -A "$T/tmp")" ] || fail "a temp file was left behind"

# (10) An empty QBT_SUDO means no wrapper: plan still runs the stub.
reset
[ "$(QBT_SUDO='' step plan | tail -n 1)" = "$MANY" ] || fail "empty QBT_SUDO did not run mullvad directly"

# (11) ST525: a Disconnected tunnel is connected once and reported; a Connected one gets no connect call.
reset; step apply > /dev/null 2>&1; rm -f "$T/connected"; : > "$T/calls"
[ "$(step apply)" = "$(printf '%s\n' 'done: mullvad connect, Connected' 'changes: 1')" ] || fail "a disconnected tunnel was not connected alone"
[ "$(grep -c '^mullvad connect$' "$T/calls")" -eq 1 ] || fail "connect was not called once"
: > "$T/calls"
[ "$(step apply)" = "changes: 0" ] && [ -z "$(acts)" ] || fail "a connected tunnel was touched again"

# (12) ST525: a tunnel that never reaches Connected fails in one line, inside QBT_MULLVAD_WAIT (1 s here).
reset; touch "$T/never_connect"; start=$SECONDS
if QBT_MULLVAD_WAIT=1 step apply > "$T/out" 2> "$T/err"; then fail "passed without Connected"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a tunnel that never connected did not print one line"
[ $((SECONDS - start)) -le 5 ] || fail "the wait ran past its limit"

echo "ok: qbt-mullvad.test"
