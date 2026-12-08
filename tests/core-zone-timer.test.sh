#!/usr/bin/env bash
# CORE-FR-06 MVP 2 (ST542, MV4-4): 45-zone-timer pulls with the zone's read-only deploy key, never an account key; with the key missing it prints one blocked: line, runs nothing and writes nothing. Stubs for systemctl and git-access.sh, a temp folder it removes; no network, no real key.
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
WANT_ACCESS="$GIT_ACCESS_SH --role prod --deploy-repo andrusone/zone"

# (a) With the key present, the written unit pulls with that key and no other key path.
printf '%s\n' 'not a key: a placeholder file for the path test' > "$KEY"
printf 'CORE_DEPLOY_KEY=%s\n' "$KEY" > "$CORE_ENV"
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
printf 'CORE_DEPLOY_KEY=%s\n' "$ABSENT" > "$CORE_ENV"
set +e
out="$(bash "$STEP" plan 2>&1)"
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "plan with no key exits 0"
[ "$out" = "blocked: no deploy key at $ABSENT; run: bash $WANT_ACCESS" ] || fail "plan with no key printed: $out"
set +e
out="$(bash "$STEP" apply 2>&1)"
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "apply with no key exits 0"
[ ! -e "$T/root" ] || fail "apply with no key wrote a unit"
[ ! -e "$T/calls" ] || fail "apply with no key ran a command: $(cat "$T/calls")"
[ ! -e "$ABSENT" ] || fail "a key was created at $ABSENT"

# The default path is used when CORE_DEPLOY_KEY is unset; checked only where that file is absent, so the test never reads a real key.
rm -f "$CORE_ENV"
if [ ! -e /var/lib/stacks/core/zone-deploy-key ]; then
  out="$(bash "$STEP" plan 2>&1 || true)"
  [ "$out" = "blocked: no deploy key at /var/lib/stacks/core/zone-deploy-key; run: bash $WANT_ACCESS" ] \
    || fail "default key path not used: $out"
fi

# No code in the core stack creates, copies or registers a key.
if grep -rq 'ssh-keygen\|gh auth' "$ROOT/stacks/core"; then
  fail "stacks/core runs ssh-keygen or gh auth"
fi

echo "ok core-zone-timer"
