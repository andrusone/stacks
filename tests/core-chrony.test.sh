#!/usr/bin/env bash
# CORE-FR-05 (ST400): the core stack's install step 40-chrony, with a temp root, a temp env file and a stub systemctl.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/core/install.d/40-chrony"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
has() { grep -Fxq -- "$2" "$1" || fail "$1 lacks line: $2"; }

# Nothing here may touch the real system: root commands run without sudo, the path is under the temp root, and systemctl is a stub that logs its calls.
export CORE_SUDO="" CORE_ROOT="$T/root" CORE_ENV="$T/core.env" STUB_CALLS="$T/calls"
export PATH="$T/bin:$PATH"
mkdir -p "$T/bin" "$CORE_ROOT"
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STUB_CALLS"
STUB
chmod +x "$T/bin/systemctl"
conf="$CORE_ROOT/etc/chrony/conf.d/core.conf"

set_lan() { printf 'CORE_ROLE=primary\nCORE_LAN=%s\n' "$1" > "$CORE_ENV"; }

# (1) A missing env file or a CORE_LAN that is not an IPv4 CIDR is refused with one line and exit 1, and nothing is written.
rm -f "$CORE_ENV"
if bash "$STEP" apply > /dev/null 2> "$T/err"; then fail "accepted a missing env file"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "a missing env file did not give one line"
for bad in "" "192.0.2.0" "192.0.2.0/33" "256.0.0.0/8" "lan" "2001:db8::/64"; do
  set_lan "$bad"
  if bash "$STEP" apply > /dev/null 2> "$T/err"; then fail "accepted CORE_LAN=$bad"; fi
  [ "$(wc -l < "$T/err")" -eq 1 ] || fail "CORE_LAN=$bad did not give one line"
  [ ! -e "$conf" ] || fail "CORE_LAN=$bad wrote the file"
done
if bash "$STEP" bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi

# (2) plan writes nothing and counts the change; apply writes the two lines, then enables and restarts chrony.
set_lan "192.0.2.0/24"
[ "$(bash "$STEP" plan)" = "$(printf 'would: write %s, then restart chrony\nchanges: 1' "$conf")" ] || fail "plan output is wrong"
[ ! -e "$conf" ] || fail "plan wrote the file"
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 1" ] || fail "apply did not end changes: 1"
has "$conf" 'allow 192.0.2.0/24'
has "$conf" 'pool ntp.ubuntu.com iburst maxsources 4'
[ "$(wc -l < "$conf")" -eq 2 ] || fail "core.conf does not hold exactly two lines"
has "$STUB_CALLS" 'systemctl enable chrony'
has "$STUB_CALLS" 'systemctl restart chrony'

# (3) A rerun changes nothing, writes nothing and calls no systemctl.
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 0" ] || fail "rerun did not end changes: 0"
[ "$(bash "$STEP" plan | tail -n 1)" = "changes: 0" ] || fail "plan after apply did not end changes: 0"
[ ! -s "$STUB_CALLS" ] || fail "a rerun called systemctl"

# (4) A changed CORE_LAN rewrites the file and restarts chrony.
set_lan "192.0.2.128/25"
: > "$STUB_CALLS"
[ "$(bash "$STEP" apply | tail -n 1)" = "changes: 1" ] || fail "a changed CORE_LAN did not end changes: 1"
has "$conf" 'allow 192.0.2.128/25'
has "$STUB_CALLS" 'systemctl restart chrony'

[ "$(wc -l < "$STEP")" -le 120 ] || fail "40-chrony is over 120 lines"

echo "ok: core-chrony.test"
