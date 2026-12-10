#!/usr/bin/env bash
# PLEX-FR-09 (ST599): install.d/22-claim, with a stub curl that models Plex's local claim call and its Preferences.xml, in a temp root.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/plex/install.d/22-claim"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# The account token Plex writes on a claim. The claim token is a different, one-time value that only the env file holds.
export STUB_CRED="account-token-not-real-3c9e" STUB_CLAIM="fresh-claim-7f3b"
export STUB_DIR="$T/state" PLEX_ROOT="$T/root" PLEX_SUDO="" PLEX_API="http://127.0.0.1:32400" PLEX_ENV="$T/plex.env"
export STUB_PREFS="$T/root/svr/plex/data/Plex Media Server/Preferences.xml"
PREFS="$STUB_PREFS"
unset PLEX_CLAIM
mkdir -p "$T/bin" "$STUB_DIR" "$(dirname "$PREFS")"
export PATH="$T/bin:$PATH"

# curl: a stub Plex. Its claim is a POST to .../myplex/claim?token=, the URL given in a -K config. A valid claim writes
# PlexOnlineToken into its Preferences.xml and answers 200 with the token in the body (printed only when no -o file is given);
# any other claim answers 401. No "up" file means Plex is down (000, exit 7). A "die" file makes the claim die midway (exit 56).
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_DIR/calls"
cfg=""; out=""; want_code=0
while [ $# -gt 0 ]; do
  case "$1" in
    -K) cfg="$(cat "$2")"; shift ;;
    -o) out="$2"; shift ;;
    -w) want_code=1; shift ;;
    -X) shift ;;
  esac
  shift
done
code=000; rc=7
url="$(sed -n 's/^url = "\(.*\)"$/\1/p' <<< "$cfg")"
if [ -f "$STUB_DIR/up" ]; then
  case "$url" in
    */myplex/claim\?token=*)
      claim="${url##*token=}"
      echo "claim" >> "$STUB_DIR/calls"
      if [ -f "$STUB_DIR/die" ]; then
        rm -f "$STUB_DIR/die"; rc=56
      elif [ "$claim" = "$STUB_CLAIM" ]; then
        printf '<Preferences PlexOnlineToken="%s" FriendlyName="Andrus Plex" />\n' "$STUB_CRED" > "$STUB_PREFS"
        code=200; rc=0
        if [ -z "$out" ]; then printf '{"authToken":"%s"}\n' "$STUB_CRED"; fi
      else
        code=401; rc=0
      fi ;;
  esac
fi
if [ "$want_code" = 1 ]; then printf '%s' "$code"; fi
exit "$rc"
STUB
chmod +x "$T/bin/curl"

# unclaimed: Plex up, Preferences.xml with no token. claimed: Plex up, a token in Preferences.xml. Both clear the call log.
unclaimed() { : > "$STUB_DIR/up"; rm -f "$STUB_DIR/die"; : > "$STUB_DIR/calls"; printf '<Preferences FriendlyName="Andrus Plex" />\n' > "$PREFS"; }
claimed() { unclaimed; printf '<Preferences PlexOnlineToken="%s" FriendlyName="Andrus Plex" />\n' "$STUB_CRED" > "$PREFS"; }
# set_claim VALUE: the env file's PLEX_CLAIM.
set_claim() { printf 'PLEX_CLAIM=%s\n' "$1" > "$PLEX_ENV"; }
claims() { grep -c '^claim$' "$STUB_DIR/calls" || true; }
has_token() { grep -Fq "$STUB_CRED" "$PREFS"; }
# run <mode>: sets rc to the exit status and out to everything the step printed.
run() { rc=0; out="$(bash "$STEP" "$1" 2>&1)" || rc=$?; }
last() { printf '%s\n' "$out" | tail -n 1; }
all=""

# (1) The step is small, executable and shellcheck-clean.
[ -x "$STEP" ] || fail "22-claim is missing or not executable"
[ "$(wc -l < "$STEP")" -le 90 ] || fail "22-claim is over 90 lines (ST603: the step stays at or under 90)"
shellcheck "$STEP" || fail "shellcheck"

# (2) Claimed, blank claim: changes: 0, no line of blocked, no call to Plex's claim.
claimed; set_claim ""
run apply; all+="$out"
[ "$rc" -eq 0 ] && [ "$out" = "changes: 0" ] || fail "claimed + blank apply: rc $rc, output '$out'"
run plan; all+="$out"
[ "$rc" -eq 0 ] && [ "$out" = "changes: 0" ] || fail "claimed + blank plan: rc $rc, output '$out'"
[ "$(claims)" -eq 0 ] || fail "claimed server called Plex's claim"

# (3) Claimed with a valid claim: still changes: 0, and the claim is not used again.
claimed; set_claim "$STUB_CLAIM"
run apply; all+="$out"
[ "$rc" -eq 0 ] && [ "$out" = "changes: 0" ] || fail "claimed + valid apply: rc $rc, output '$out'"
[ "$(claims)" -eq 0 ] || fail "claimed server with a valid claim called Plex's claim"

# (4) Unclaimed, valid claim: the plan says would: claim the server, calls nothing and writes nothing.
unclaimed; set_claim "$STUB_CLAIM"
run plan; all+="$out"
printf '%s\n' "$out" | grep -Fxq 'would: claim the server' || fail "plan does not say would: claim the server: '$out'"
[ "$(last)" = "changes: 1" ] || fail "plan does not end changes: 1: '$out'"
{ [ "$(claims)" -eq 0 ] && ! has_token; } || fail "plan called the claim or wrote a token"

# (5) Unclaimed, valid claim: apply claims once, Plex writes its token, and a rerun is changes: 0 with no second claim.
run apply; all+="$out"
[ "$rc" -eq 0 ] && [ "$(last)" = "changes: 1" ] || fail "apply: rc $rc, output '$out'"
[ "$(claims)" -eq 1 ] || fail "apply made $(claims) claim calls, want 1"
has_token || fail "apply did not leave Plex's token in Preferences.xml"
: > "$STUB_DIR/calls"
run apply; all+="$out"
[ "$rc" -eq 0 ] && [ "$out" = "changes: 0" ] || fail "rerun after claim: rc $rc, output '$out'"
[ "$(claims)" -eq 0 ] || fail "rerun after claim called Plex's claim again"

# (6) Unclaimed with a blank or placeholder claim: one note: line naming the fix, exit 0, changes: 0, nothing changed, no call to Plex.
for claim in "" "claim-placeholder"; do
  unclaimed; set_claim "$claim"
  for mode in apply plan; do
    run "$mode"; all+="$out"
    [ "$rc" -eq 0 ] && [ "$(printf '%s\n' "$out" | grep -c .)" -eq 2 ] && [ "$(last)" = "changes: 0" ] || fail "claim '$claim': $mode rc $rc, want one note line and changes: 0, got '$out'"
    printf '%s\n' "$out" | head -n 1 | grep -q '^note: .*plex\.tv/claim' || fail "claim '$claim': $mode: not a note line naming the fix: '$out'"
    ! printf '%s\n' "$out" | grep -q '^blocked:' || fail "claim '$claim': $mode printed blocked:"
    has_token && fail "claim '$claim': a token was written"
    [ "$(claims)" -eq 0 ] || fail "claim '$claim': Plex was called with a blank or placeholder claim"
  done
done

# (6b) Unclaimed with a real token Plex refuses (expired): one blocked: line naming the fix, exit 1, nothing changed.
unclaimed; set_claim "claim-expired"
run apply; all+="$out"
[ "$rc" -eq 1 ] && [ "$(printf '%s\n' "$out" | grep -c .)" -eq 2 ] && [ "$(last)" = "changes: 0" ] || fail "expired claim: apply rc $rc, want one blocked line and changes: 0, got '$out'"
printf '%s\n' "$out" | head -n 1 | grep -q '^blocked: .*plex\.tv/claim' || fail "expired claim: not a blocked line naming the fix: '$out'"
has_token && fail "expired claim: a token was written"
[ "$(claims)" -eq 1 ] || fail "expired claim: want one refused claim call, got $(claims)"

# (7) A claim call that dies midway writes nothing; the rerun repairs it, and a second rerun is changes: 0.
unclaimed; set_claim "$STUB_CLAIM"; : > "$STUB_DIR/die"
run apply; all+="$out"
[ "$rc" -eq 1 ] && [ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ] || fail "died midway: rc $rc, output '$out'"
has_token && fail "died midway: a token was written"
run apply; all+="$out"
{ [ "$rc" -eq 0 ] && [ "$(last)" = "changes: 1" ] && has_token; } || fail "rerun after a midway death: rc $rc, output '$out'"
run apply; all+="$out"
[ "$rc" -eq 0 ] && [ "$out" = "changes: 0" ] || fail "second rerun: rc $rc, output '$out'"

# (8) Plex down: one line, exit 1, nothing changed.
unclaimed; set_claim "$STUB_CLAIM"; rm -f "$STUB_DIR/up"
run apply; all+="$out"
[ "$rc" -eq 1 ] && [ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ] || fail "Plex down: rc $rc, output '$out'"
has_token && fail "Plex down: a token was written"

# (9) The account token is never printed, never in a call's arguments, and written to no file but Plex's Preferences.xml.
unclaimed; set_claim "$STUB_CLAIM"
run apply; all+="$out"
! printf '%s\n' "$all" | grep -Fq "$STUB_CRED" || fail "the token was printed"
! grep -Fq "$STUB_CRED" "$STUB_DIR/calls" || fail "the token was in a curl call's arguments"
leaks="$(grep -rlF "$STUB_CRED" "$T" 2> /dev/null | grep -vxF "$PREFS" || true)"
[ -z "$leaks" ] || fail "the token is in a file other than Plex's Preferences.xml: $leaks"

echo "ok: plex-claim.test"
