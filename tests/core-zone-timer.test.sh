#!/usr/bin/env bash
# CORE-FR-06 MVP 2 (ST542, MV4-4), ST561: 45-zone-timer pulls with the zone's read-only deploy key, never an account key, only when CORE_ZONE_URL is a github.com address; with the key missing it prints one blocked: line, runs nothing and writes nothing. Any other address (a local path, a forge IP) pulls from the clone's origin and asks for no key. Stubs for systemctl and git-access.sh, a temp folder it removes; no network, no real key.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/45-zone-timer"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: units go under CORE_ROOT, systemctl and git-access.sh are stubs.
export STUB_DIR="$T" CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="" GIT_ACCESS_SH="$T/git-access.sh"
export PATH="$T/bin:$PATH"
mkdir -p "$T/bin"
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_DIR/calls"
STUB
cat > "$GIT_ACCESS_SH" <<'STUB'
#!/usr/bin/env bash
echo "git-access $*" >> "$STUB_DIR/calls"
STUB
chmod +x "$T/bin/systemctl" "$GIT_ACCESS_SH"

UNIT="$T/root/etc/systemd/system/core-zone-sync.service"
KEY="$T/zone-deploy-key"
ABSENT="$T/absent-key"
GH_URL=https://github.com/andrusone/zone.git
WANT_ACCESS="$GIT_ACCESS_SH --role prod --deploy-repo andrusone/zone"

# write_env <zone url> <deploy key path>: a core.env with the two keys this step reads.
write_env() { printf 'CORE_ZONE_URL=%s\nCORE_DEPLOY_KEY=%s\n' "$1" "$2" > "$CORE_ENV"; }

# (a) With the key present and a github.com address, the written unit pulls with that key and no other key path.
printf '%s\n' 'not a key: a placeholder file for the path test' > "$KEY"
write_env "$GH_URL" "$KEY"
bash "$STEP" apply > "$T/out" 2>&1 || fail "apply with the key exits $?: $(cat "$T/out")"
[ -e "$UNIT" ] || fail "no service unit written at $UNIT"
grep -qx "Environment=\"GIT_SSH_COMMAND=ssh -i $KEY -o IdentitiesOnly=yes -o BatchMode=yes\"" "$UNIT" \
  || fail "unit lacks the deploy-key GIT_SSH_COMMAND: $(cat "$UNIT")"
grep -q 'pull --ff-only --quiet git@github.com:andrusone/zone.git HEAD' "$UNIT" \
  || fail "unit does not pull from the ssh clone URL of andrusone/zone"
[ "$(grep -c ' -i ' "$UNIT")" = 1 ] || fail "unit names more than one key path"
if grep -q 'id_\|\.ssh/' "$UNIT"; then fail "unit names an account key path"; fi

# (b) With the key missing: one blocked: line naming the exact command, exit 1, nothing written or run, no key made.
rm -rf "$T/root" "$T/calls"
write_env "$GH_URL" "$ABSENT"
set +e
out="$(bash "$STEP" plan 2>&1)"
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "plan with no key exits 0"
[ "$out" = "blocked: no deploy key at $ABSENT; run: bash $WANT_ACCESS --key $ABSENT" ] || fail "plan with no key printed: $out"
set +e
out="$(bash "$STEP" apply 2>&1)"
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "apply with no key exits 0"
[ ! -e "$T/root" ] || fail "apply with no key wrote a unit"
[ ! -e "$T/calls" ] || fail "apply with no key ran a command: $(cat "$T/calls")"
[ ! -e "$ABSENT" ] || fail "a key was created at $ABSENT"

# The default path is used when CORE_DEPLOY_KEY is unset; checked only where that file is absent, so the test never reads a real key.
printf 'CORE_ZONE_URL=%s\n' "$GH_URL" > "$CORE_ENV"
if [ ! -e /var/lib/stacks/core/zone-deploy-key ]; then
  out="$(bash "$STEP" plan 2>&1 || true)"
  [ "$out" = "blocked: no deploy key at /var/lib/stacks/core/zone-deploy-key; run: bash $WANT_ACCESS --key /var/lib/stacks/core/zone-deploy-key" ] \
    || fail "default key path not used: $out"
fi

# (c) ST561: a local bare repository and a forge IP are not github: no key is asked for, no blocked line, the unit has no key.
# Their pull goes to the clone's own origin, which 05-zone set to CORE_ZONE_URL.
git init --bare -q "$T/zone.git"
for addr in "$T/zone.git" https://192.0.2.10/andrusone/zone.git; do
  rm -rf "$T/root" "$T/calls"
  write_env "$addr" "$ABSENT"
  for mode in plan apply; do
    out="$(bash "$STEP" "$mode" 2>&1)" || fail "$mode with $addr (no key) exits non-zero: $out"
    if grep -q 'blocked:' <<< "$out"; then fail "$mode with $addr printed a blocked line: $out"; fi
    grep -q 'deploy key\|GitHub\|github' <<< "$out" && fail "$mode with $addr mentions a key or GitHub: $out"
  done
  bash "$STEP" apply > "$T/out" 2>&1 || fail "apply with $addr exits $?: $(cat "$T/out")"
  grep -q 'pull --ff-only --quiet origin HEAD' "$UNIT" || fail "unit for $addr does not pull from origin: $(cat "$UNIT")"
  if grep -q 'GIT_SSH_COMMAND\|ssh -i\|git@github' "$UNIT"; then fail "unit for $addr names a key or ssh: $(cat "$UNIT")"; fi
  [ ! -e "$ABSENT" ] || fail "a key was created at $ABSENT"
done

# (d) ST561: owner and repo come from the URL, not from andrusone/zone. https with or without .git, and the ssh form.
rm -rf "$T/root" "$T/calls"
write_env "https://github.com/someone/notes" "$ABSENT"
out="$(bash "$STEP" plan 2>&1 || true)"
[ "$out" = "blocked: no deploy key at $ABSENT; run: bash $GIT_ACCESS_SH --role prod --deploy-repo someone/notes --key $ABSENT" ] \
  || fail "https github without .git printed: $out"

# (e) ST567: the blocked line names the key path the timer's unit uses, so the command makes exactly that file.
write_env "$GH_URL" "/k/z"
out="$(bash "$STEP" plan 2>&1 || true)"
case "$out" in
  *"--deploy-repo andrusone/zone --key /k/z"*) ;;
  *) fail "CORE_DEPLOY_KEY=/k/z: blocked line does not name --key /k/z: $out" ;;
esac

write_env "git@github.com:someone/notes.git" "$KEY"
bash "$STEP" apply > "$T/out" 2>&1 || fail "ssh github apply exits $?: $(cat "$T/out")"
grep -q 'pull --ff-only --quiet git@github.com:someone/notes.git HEAD' "$UNIT" \
  || fail "ssh github unit does not pull someone/notes: $(cat "$UNIT")"
grep -qx "Environment=\"GIT_SSH_COMMAND=ssh -i $KEY -o IdentitiesOnly=yes -o BatchMode=yes\"" "$UNIT" \
  || fail "ssh github unit lacks the deploy-key GIT_SSH_COMMAND"

# No code in the core stack creates, copies or registers a key.
if grep -rq 'ssh-keygen\|gh auth' "$ROOT/stacks/core"; then
  fail "stacks/core runs ssh-keygen or gh auth"
fi

echo "ok core-zone-timer"
