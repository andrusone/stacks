#!/usr/bin/env bash
# SI-FR-10 (ST498): setup-stacks.sh checks sudo before any step and asks for the password once, up front.
# The real wrapper runs; a stub sudo and a stub go stand in for them, so nothing real runs and nothing is built.
# A terminal comes from script(1). Runs in a temp folder it removes.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$T/bin"
# The stub sudo records each call. "-n true" succeeds only once a login is cached. "-v" prints the password prompt
# and caches the login. Any other call is a failure.
cat > "$T/bin/sudo" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_DIR/sudo-calls"
case "$*" in
  "-n true") [ -e "$STUB_DIR/cached" ] ;;
  "-v") echo "[sudo] password for tester:"; : > "$STUB_DIR/cached" ;;
  *) echo "stub sudo: unexpected: $*" >&2; exit 1 ;;
esac
STUB
# The stub go writes the program it was asked to build (go build -o <file> ./cmd/setup-stacks): a program that says it ran.
cat > "$T/bin/go" <<'STUB'
#!/usr/bin/env bash
out=""
while [ $# -gt 0 ]; do
  if [ "$1" = -o ]; then out="$2"; shift; fi
  shift
done
printf '#!/usr/bin/env bash\necho "program ran: $*"\n' > "$out"
chmod +x "$out"
STUB
chmod +x "$T/bin/sudo" "$T/bin/go"

export PATH="$T/bin:$PATH" STUB_DIR="$T"

reset() { rm -f "$T/cached"; : > "$T/sudo-calls"; }

# (1) No terminal and no cached login: one line with the single command to run, exit 1, no step, no sudo -v, no blocked.
reset
"$ROOT/setup-stacks.sh" --stack monitor > "$T/out1" 2> "$T/err1" < /dev/null
rc=$?
[ "$rc" -ne 0 ] || fail "no terminal and no sudo login exited 0"
[ "$(wc -l < "$T/err1")" -eq 1 ] || fail "no terminal: stderr is not one line: $(cat "$T/err1")"
grep -Fq "run: sudo -v && $ROOT/setup-stacks.sh --stack monitor" "$T/err1" || fail "no terminal: the one line does not give the command: $(cat "$T/err1")"
grep -q blocked "$T/err1" "$T/out1" && fail "no terminal: printed blocked"
[ -s "$T/out1" ] && fail "no terminal: the program ran: $(cat "$T/out1")"
grep -qx -- '-v' "$T/sudo-calls" && fail "no terminal: sudo -v was called"
echo "ok   no terminal stops with one line"

# (2) A terminal and no cached login: the password is asked once, before the program runs.
reset
out2="$(script -qec "$ROOT/setup-stacks.sh --stack monitor" /dev/null 2>&1)"
rc=$?
[ "$rc" -eq 0 ] || fail "terminal run exited $rc: $out2"
prompts="$(printf '%s\n' "$out2" | grep -c 'password for tester')"
[ "$prompts" -eq 1 ] || fail "terminal run asked for the password $prompts times, want 1: $out2"
[ "$(grep -cx -- '-v' "$T/sudo-calls")" -eq 1 ] || fail "terminal run did not call sudo -v exactly once"
printf '%s\n' "$out2" | grep -Fq 'program ran: --stack monitor' || fail "terminal run did not run the program after the login: $out2"
echo "ok   terminal asks for the password once, then runs"

# (3) A cached login: no prompt, sudo -n true only, the program runs.
reset
touch "$T/cached"
out3="$("$ROOT/setup-stacks.sh" --apply --stack monitor < /dev/null 2>&1)"
rc=$?
[ "$rc" -eq 0 ] || fail "cached login exited $rc: $out3"
[ "$(cat "$T/sudo-calls")" = "-n true" ] || fail "cached login: sudo calls were: $(cat "$T/sudo-calls")"
printf '%s\n' "$out3" | grep -Fq 'program ran: --apply --stack monitor' || fail "cached login: the program did not run: $out3"
echo "ok   cached login: no prompt"

# (4) --help (or no flags) needs no root: no sudo call at all.
reset
"$ROOT/setup-stacks.sh" --help < /dev/null > /dev/null 2>&1 || fail "--help exited non-zero"
[ ! -s "$T/sudo-calls" ] || fail "--help called sudo: $(cat "$T/sudo-calls")"
echo "ok   --help calls no sudo"

echo "PASS: sudo-first"
