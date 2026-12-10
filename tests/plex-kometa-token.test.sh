#!/usr/bin/env bash
# PLEX-FR-10 (ST602): install.d/22-claim puts the account token on kometa.yml's REPLACE_AFTER_CLAIM line, and only that line, in a temp root.
# The stub curl and Preferences.xml are as in plex-claim.test.sh (PLEX-FR-09).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/plex/install.d/22-claim"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

export STUB_CRED="account-token-not-real-3c9e" STUB_CLAIM="fresh-claim-7f3b"
export STUB_DIR="$T/state" PLEX_ROOT="$T/root" PLEX_SUDO="" PLEX_API="http://127.0.0.1:32400" PLEX_ENV="$T/plex.env"
export STUB_PREFS="$T/root/svr/plex/data/Plex Media Server/Preferences.xml"
PREFS="$STUB_PREFS"
KCFG="$T/root/svr/plex/config/kometa.yml"
PLACEHOLDER='  token: "REPLACE_AFTER_CLAIM"'
WANT="  token: \"$STUB_CRED\""
unset PLEX_CLAIM
SNAP="$T/snap"
mkdir -p "$SNAP" "$T/bin" "$STUB_DIR" "$(dirname "$PREFS")" "$(dirname "$KCFG")"
export PATH="$T/bin:$PATH"

# curl: a stub Plex. Its claim is a POST to .../myplex/claim?token=, the URL given in a -K config. A valid claim writes
# PlexOnlineToken into its Preferences.xml and answers 200; any other claim answers 401. No "up" file means Plex is down.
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
      if [ "$claim" = "$STUB_CLAIM" ]; then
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

# unclaimed: Plex up, no token. claimed: Plex up, a token in Preferences.xml. Both clear the call log.
unclaimed() { : > "$STUB_DIR/up"; : > "$STUB_DIR/calls"; printf '<Preferences FriendlyName="Andrus Plex" />\n' > "$PREFS"; }
claimed() { unclaimed; printf '<Preferences PlexOnlineToken="%s" FriendlyName="Andrus Plex" />\n' "$STUB_CRED" > "$PREFS"; }
set_claim() { printf 'PLEX_CLAIM=%s\n' "$1" > "$PLEX_ENV"; }
has_token() { grep -Fq "$STUB_CRED" "$PREFS"; }
# kometa_config: the file 30-kometa-timer writes: the placeholder under plex:, and the owner's edited mdblist key.
kometa_config() {
  cat > "$KCFG" <<'EOF'
plex:
  url: "http://127.0.0.1:32400"
  token: "REPLACE_AFTER_CLAIM"
tmdb:
  apikey: "tmdb-stub"
mdblist:
  apikey: "owner-edited-key"
radarr:
  url: ""
  token: ""
libraries: {}
EOF
  chmod 0640 "$KCFG"
}
# run <mode>: sets rc to the exit status and out to everything the step printed.
run() { rc=0; out="$(bash "$STEP" "$1" 2>&1)" || rc=$?; }
last() { printf '%s\n' "$out" | tail -n 1; }
# only_line_changed BEFORE: the config differs from the copy BEFORE on exactly one line: the placeholder became the account token.
only_line_changed() {
  local d
  d="$(diff "$1" "$KCFG" || true)"
  [ "$(grep -c '^[<>]' <<< "$d")" -eq 2 ] || fail "more than one line changed in kometa.yml: $d"
  grep -Fxq "< $PLACEHOLDER" <<< "$d" || fail "the placeholder line was not the one replaced: $d"
  grep -Fxq "> $WANT" <<< "$d" || fail "the account token is not on the replaced line: $d"
}
all=""

# (1) Unclaimed, valid claim, placeholder config: the claim writes the token to kometa.yml; only that line changes; the owner's key survives.
unclaimed; set_claim "$STUB_CLAIM"; kometa_config; cp "$KCFG" "$SNAP/before"
run apply; all+="$out"
[ "$rc" -eq 0 ] && [ "$(last)" = "changes: 2" ] || fail "claim with a placeholder config: rc $rc, output '$out'"
has_token || fail "apply did not claim"
only_line_changed "$SNAP/before"
grep -Fxq '  apikey: "owner-edited-key"' "$KCFG" || fail "the owner's mdblist key did not survive"

# (2) A rerun changes nothing and leaves the file byte-identical.
cp "$KCFG" "$SNAP/after1"
run apply; all+="$out"
[ "$rc" -eq 0 ] && [ "$out" = "changes: 0" ] || fail "rerun after the token: rc $rc, output '$out'"
cmp -s "$SNAP/after1" "$KCFG" || fail "rerun changed kometa.yml"

# (3) Claimed, placeholder still there (a config made after the claim): plan says would and changes nothing; apply replaces only that line.
claimed; set_claim ""; kometa_config; cp "$KCFG" "$SNAP/before"
run plan; all+="$out"
[ "$rc" -eq 0 ] || fail "plan on a claimed server: rc $rc, output '$out'"
[ "$(last)" = "changes: 1" ] || fail "plan on a claimed server does not end changes: 1: '$out'"
grep -Fxq 'would: put the account token in kometa.yml' <<< "$out" || fail "plan on a claimed server does not say would: put the token: '$out'"
cmp -s "$SNAP/before" "$KCFG" || fail "plan changed kometa.yml"
run apply; all+="$out"
[ "$rc" -eq 0 ] && [ "$(last)" = "changes: 1" ] || fail "apply on a claimed server: rc $rc, output '$out'"
only_line_changed "$SNAP/before"
run apply; all+="$out"
[ "$rc" -eq 0 ] && [ "$out" = "changes: 0" ] || fail "rerun on a claimed server: rc $rc, output '$out'"

# (4) A config with no placeholder (already replaced, or the owner's own value) is byte-identical, and the apply says changes: 0.
claimed; set_claim ""; kometa_config
sed -i 's/REPLACE_AFTER_CLAIM/owner-typed-value/' "$KCFG"; cp "$KCFG" "$SNAP/before"
run apply; all+="$out"
[ "$rc" -eq 0 ] && [ "$out" = "changes: 0" ] || fail "no placeholder: rc $rc, output '$out'"
cmp -s "$SNAP/before" "$KCFG" || fail "a config with no placeholder changed"

# (5) Unclaimed with a blank claim (ST603): a note, not blocked, rc 0, changes: 0; the placeholder stays.
unclaimed; set_claim ""; kometa_config; cp "$KCFG" "$SNAP/before"
run apply; all+="$out"
[ "$rc" -eq 0 ] && [ "$(last)" = "changes: 0" ] || fail "blank claim: rc $rc, output '$out'"
! grep -q '^blocked:' <<< "$out" || fail "blank claim printed blocked: '$out'"
cmp -s "$SNAP/before" "$KCFG" || fail "a note changed kometa.yml"

# (6) No kometa.yml yet: the claim writes the token and creates no config.
unclaimed; set_claim "$STUB_CLAIM"; rm -f "$KCFG"
run apply; all+="$out"
[ "$rc" -eq 0 ] || fail "claim with no kometa.yml: rc $rc, output '$out'"
has_token || fail "claim with no kometa.yml: no token"
[ ! -e "$KCFG" ] || fail "the claim created kometa.yml"

# (7) Mode and owner are kept.
unclaimed; set_claim "$STUB_CLAIM"; kometa_config
want_stat="$(stat -c '%a %U:%G' "$KCFG")"
run apply; all+="$out"
[ "$(stat -c '%a %U:%G' "$KCFG")" = "$want_stat" ] || fail "mode or owner changed: want $want_stat, got $(stat -c '%a %U:%G' "$KCFG")"
[ "$want_stat" = "640 $(id -un):$(id -gn)" ] || fail "the fixture is not 0640: $want_stat"

# (8) The token is never printed, and it is in no file but Plex's Preferences.xml and kometa.yml.
unclaimed; set_claim "$STUB_CLAIM"; kometa_config
run apply; all+="$out"
! printf '%s\n' "$all" | grep -Fq "$STUB_CRED" || fail "the token was printed"
! grep -Fq "$STUB_CRED" "$STUB_DIR/calls" || fail "the token was in a curl call's arguments"
leaks="$(grep -rlF "$STUB_CRED" "$T" 2> /dev/null | grep -vxF "$PREFS" | grep -vxF "$KCFG" | grep -v "^$SNAP/" || true)"
[ -z "$leaks" ] || fail "the token is in a file other than Preferences.xml and kometa.yml: $leaks"

echo "ok: plex-kometa-token.test"
