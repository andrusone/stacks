#!/usr/bin/env bash
# SI-FR-05, CORE-FR-11 (ST563): the dry run prints a step's note: lines. With only CORE_ZONE_URL in the env file, ./setup-stacks.sh --stack core
# prints a note: for CORE_LAN and one for CORE_ADMIN (both found on the node). Stub ip, ping, resolvectl and sudo; CORE_ROOT is a temp folder. Nothing is applied.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$T/bin" "$T/root"
# sudo: the dry run asks for a sudo login first; a cached login is stubbed so the test never prompts.
printf '%s\n' '#!/usr/bin/env bash' '[ "$*" = "-n true" ] && exit 0' 'exit 1' > "$T/bin/sudo"
# ip: this node is 10.10.0.2 on eth0, the default route's interface, with the LAN subnet as a proto kernel route (02-limits and 01-values read it).
printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in' \
  '  *route*) echo "default via 10.10.0.1 dev eth0"; echo "10.10.0.0/16 dev eth0 proto kernel scope link src 10.10.0.2" ;;' \
  '  *addr*) echo "2: eth0    inet 10.10.0.2/16 brd 10.10.255.255 scope global eth0" ;;' \
  'esac' > "$T/bin/ip"
# ping and resolvectl: the gateway answers, and DNS is not this node.
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$T/bin/ping"
printf '%s\n' '#!/usr/bin/env bash' 'echo "Link 2 (eth0): 1.1.1.1 9.9.9.9"' > "$T/bin/resolvectl"
chmod +x "$T/bin/sudo" "$T/bin/ip" "$T/bin/ping" "$T/bin/resolvectl"

# The env file holds only the zone URL, so CORE_LAN and CORE_ADMIN are absent and must be found.
printf 'CORE_ZONE_URL=https://example.invalid/andrusone/zone.git\n' > "$T/core.env"

# unset SSH_CONNECTION: otherwise CORE_ADMIN comes from the caller's SSH session, not from the LAN subnet this test expects.
out="$(cd "$ROOT" && env -u SSH_CONNECTION PATH="$T/bin:$PATH" CORE_ENV="$T/core.env" CORE_ROOT="$T/root" CORE_SUDO="" \
  ./setup-stacks.sh --stack core 2> "$T/err" || true)"

grep -Fxq 'note: CORE_LAN is not set; using 10.10.0.0/16 (found: the subnet of eth0, the default route'"'"'s interface)' <<< "$out" \
  || fail "dry run did not print a note: for CORE_LAN; output: $out"
grep -Fxq 'note: CORE_ADMIN is not set; using 10.10.0.0/16 (found: the LAN subnet, no IPv4 SSH client)' <<< "$out" \
  || fail "dry run did not print a note: for CORE_ADMIN; output: $out"
echo "ok: core-note-lines.test"
