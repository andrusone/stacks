#!/usr/bin/env bash
# PLEX-FR-06 (ST409): the plex stack's install step 50-firewall with a stub ufw that keeps its state in a temp folder.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/plex/install.d/50-firewall"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here may touch the real system: root commands go through a wrapper that logs and runs the stub ufw.
export STUB_DIR="$T" PLEX_ENV="$T/plex.env" PLEX_SUDO="$T/bin/rootcmd -n" PATH="$T/bin:$PATH"
mkdir -p "$T/bin"
: > "$PLEX_ENV"

# The stub: "active" once enabled, "deny" once the default is set, rules as "port ALLOW source" lines.
cat > "$T/bin/ufw" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "status verbose")
    [ ! -f "$STUB_DIR/status_fail" ] || { echo "ERROR: stub status failure" >&2; exit 1; }
    if [ ! -f "$STUB_DIR/active" ]; then echo "Status: inactive"; exit 0; fi
    echo "Status: active"
    if [ -f "$STUB_DIR/deny" ]; then echo "Default: deny (incoming), allow (outgoing), disabled (routed)"; else echo "Default: allow (incoming), allow (outgoing), disabled (routed)"; fi
    echo ""; echo "To                         Action      From"; echo "--                         ------      ----"
    touch "$STUB_DIR/rules"
    while read -r port allow src; do printf '%-26s %-11s %s\n' "$port" "$allow" "$src"; done < "$STUB_DIR/rules" ;;
  allow\ from\ *) # allow from SRC to any port P proto PROTO
    echo "$7/$9 ALLOW $3" >> "$STUB_DIR/rules" ;;
  "default deny incoming") touch "$STUB_DIR/deny" ;;
  "--force enable") touch "$STUB_DIR/active" ;;
  *) echo "stub: unexpected ufw $*" >&2; exit 1 ;;
esac
STUB
# The wrapper drops -n, logs the command it was given, and runs it.
cat > "$T/bin/rootcmd" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = -n ] && shift
echo "$*" >> "$STUB_DIR/calls"
exec "$@"
STUB
chmod +x "$T/bin/ufw" "$T/bin/rootcmd"

step() { bash "$STEP" "$@"; }
reset() { rm -f "$T/active" "$T/deny" "$T/rules" "$T/status_fail"; : > "$T/calls"; }
lines() { printf '%s\n' "$@"; }

# (1) The step is executable, small, shellcheck-clean and rejects a bad or missing argument.
[ -x "$STEP" ] || fail "50-firewall is not executable"
[ "$(wc -l < "$STEP")" -le 120 ] || fail "50-firewall is over 120 lines"
shellcheck "$STEP" || fail "shellcheck on 50-firewall"
if step bogus > /dev/null 2>&1; then fail "accepted a bogus argument"; fi
if step > /dev/null 2>&1; then fail "accepted no argument"; fi

# (2) From inactive with PLEX_ADMIN unset: plan lists four changes and runs only the status.
reset
[ "$(step plan)" = "$(lines 'would: allow 22/tcp from 10.10.0.0/16' 'would: allow 32400/tcp from 10.10.0.0/16' \
  'would: set ufw default deny incoming' 'would: enable ufw' 'changes: 4')" ] || fail "plan from inactive is wrong"
[ "$(cat "$T/calls")" = "ufw status verbose" ] || fail "plan changed something"

# (3) Apply runs the ssh rule, then 32400, then the default, then enable, and prints one done line each.
reset
[ "$(step apply)" = "$(lines 'done: allow 22/tcp from 10.10.0.0/16' 'done: allow 32400/tcp from 10.10.0.0/16' \
  'done: set ufw default deny incoming' 'done: enable ufw' 'changes: 4')" ] || fail "apply from inactive is wrong"
[ "$(cat "$T/calls")" = "$(lines 'ufw status verbose' 'ufw allow from 10.10.0.0/16 to any port 22 proto tcp' \
  'ufw allow from 10.10.0.0/16 to any port 32400 proto tcp' 'ufw default deny incoming' 'ufw --force enable')" ] || fail "apply order is not ssh, 32400, default, enable"

# (4) A rerun, and a plan after it, change nothing.
: > "$T/calls"
[ "$(step apply)" = "changes: 0" ] || fail "rerun apply did not end changes: 0"
[ "$(step plan)" = "changes: 0" ] || fail "plan after rerun did not end changes: 0"
[ "$(cat "$T/calls")" = "$(lines 'ufw status verbose' 'ufw status verbose')" ] || fail "rerun ran a change"

# (5) PLEX_ADMIN: quotes, spaces and a CR are stripped; an empty value means the LAN; a bad value stops before ufw.
reset
printf 'PLEX_ADMIN="10.20.1.0/24"  \r\n' > "$T/admin.env"
[ "$(PLEX_ENV="$T/admin.env" bash "$STEP" plan)" = "$(lines 'would: allow 22/tcp from 10.20.1.0/24' \
  'would: allow 32400/tcp from 10.10.0.0/16' 'would: set ufw default deny incoming' 'would: enable ufw' 'changes: 4')" ] || fail "quoted PLEX_ADMIN was not read"
printf 'PLEX_ADMIN=\n' > "$T/admin.env"
[ "$(PLEX_ENV="$T/admin.env" bash "$STEP" plan | head -n 1)" = "would: allow 22/tcp from 10.10.0.0/16" ] || fail "empty PLEX_ADMIN did not mean the LAN"
for bad in 10.300.0.0/16 10.10.0.0 10.10.0.0/33; do
  printf 'PLEX_ADMIN=%s\n' "$bad" > "$T/bad.env"
  reset
  if PLEX_ENV="$T/bad.env" bash "$STEP" apply > /dev/null 2> "$T/err"; then fail "accepted PLEX_ADMIN=$bad"; fi
  [ "$(wc -l < "$T/err")" -eq 1 ] || fail "PLEX_ADMIN=$bad did not print one line"
  [ ! -s "$T/calls" ] || fail "PLEX_ADMIN=$bad still ran ufw"
done

# (6) A 32400 rule from the wrong source does not count; the rule is added alone.
reset
touch "$T/active" "$T/deny"
lines '22/tcp ALLOW 10.10.0.0/16' '32400/tcp ALLOW 10.20.0.0/16' > "$T/rules"
[ "$(step plan)" = "$(lines 'would: allow 32400/tcp from 10.10.0.0/16' 'changes: 1')" ] || fail "a 32400 rule from another source counted as in place"
: > "$T/calls"
[ "$(step apply)" = "$(lines 'done: allow 32400/tcp from 10.10.0.0/16' 'changes: 1')" ] || fail "apply did not add only 32400"
[ "$(cat "$T/calls")" = "$(lines 'ufw status verbose' 'ufw allow from 10.10.0.0/16 to any port 32400 proto tcp')" ] || fail "wrong calls for one missing rule"

# (7) Rules in place and ufw active, but the default is allow: only the default is set, and nothing is enabled.
reset
touch "$T/active"
lines '22/tcp ALLOW 10.10.0.0/16' '32400/tcp ALLOW 10.10.0.0/16' > "$T/rules"
[ "$(step apply)" = "$(lines 'done: set ufw default deny incoming' 'changes: 1')" ] || fail "missing default was not set alone"
[ "$(cat "$T/calls")" = "$(lines 'ufw status verbose' 'ufw default deny incoming')" ] || fail "default step ran something else"

# (8) A ufw status failure prints one line, exits 1 and adds nothing.
reset
touch "$T/status_fail"
if step apply > "$T/out" 2> "$T/err"; then fail "apply passed when ufw status failed"; fi
[ "$(wc -l < "$T/err")" -eq 1 ] || fail "status failure did not print one line"
[ ! -s "$T/out" ] || fail "status failure printed a change"
[ "$(cat "$T/calls")" = "ufw status verbose" ] || fail "status failure ran a change"

# (9) PLEX_SUDO empty means no wrapper: plan still works on the stub.
reset
[ "$(PLEX_SUDO='' bash "$STEP" plan | tail -n 1)" = "changes: 4" ] || fail "empty PLEX_SUDO did not run ufw directly"

echo "ok: plex-firewall.test"
