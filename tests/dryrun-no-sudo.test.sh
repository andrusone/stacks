#!/usr/bin/env bash
# SI-FR-05 (ST421): each stack's install plan, with a stub sudo first on PATH, calls sudo only with -n, never waits for a
# password, and with no cached sudo login prints one blocked: line and exits non-zero. Runs in a temp folder; nothing real runs.
# shellcheck disable=SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# The stub sudo records each call. Without -n it fails, as a real sudo would prompt. With -n it runs only true (a cached login)
# and the reads a plan makes inside the temp folder. STUB_NO_LOGIN set means no cached login: it refuses as sudo -n does.
mkdir -p "$T/bin"
cat > "$T/bin/sudo" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_DIR/calls"
[ "${1:-}" = -n ] || { echo "stub sudo: called without -n: $*" >&2; exit 1; }
shift
[ -z "${STUB_NO_LOGIN:-}" ] || { echo "sudo: a password is required" >&2; exit 1; }
case "${1:-}" in
  true) exit 0 ;;
  test | cmp | diff | awk | named-checkzone) exec "$@" ;;
  ufw) echo "Status: active"; exit 0 ;;
esac
exit 1
STUB
for checker in named-checkzone unbound-checkconf; do
  printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/$checker"
done
# The stub mountpoint says only plex's /nas/plex under the temp root is a mount point (ST432: plex's first step checks it).
cat > "$T/bin/mountpoint" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = -q ] && shift
[ "${1:-}" = "$STUB_DIR/root/nas/plex" ]
STUB
# ST550: 02-limits reads this node's addresses and the default route from ip, pings the gateway, and reads the DNS servers from resolvectl.
# Stubs of a good node, so the real gateway check never runs here.
printf '#!/usr/bin/env bash\ncase "$*" in *route*) echo "default via 10.10.0.1 dev eth0" ;; *addr*) echo "2: eth0    inet 10.10.0.2/16 brd 10.10.255.255 scope global eth0" ;; esac\n' > "$T/bin/ip"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/ping"
printf '#!/usr/bin/env bash\necho "Link 2 (eth0): 1.1.1.1 9.9.9.9"\n' > "$T/bin/resolvectl"
chmod +x "$T/bin/sudo" "$T/bin/mountpoint" "$T/bin/named-checkzone" "$T/bin/unbound-checkconf" "$T/bin/ip" "$T/bin/ping" "$T/bin/resolvectl"
export PATH="$T/bin:$PATH"

# setup <stack>: the stack's example env, a zone copy for core's 20-bind, and an empty calls file.
setup() {
  local d="$T/$1"
  mkdir -p "$d/root/svr/core/data/zone" "$d/root/nas/plex" "$d/src"
  cp "$ROOT/stacks/$1/example.env" "$d/stack.env"
  # ST542: core's zone-sync timer needs its deploy key to exist (45-zone-timer); a placeholder file stands in for the registered key.
  if [ "$1" = core ]; then : > "$d/deploy-key"; printf 'CORE_DEPLOY_KEY=%s\n' "$d/deploy-key" >> "$d/stack.env"; fi
  printf '$ORIGIN andrusonline.com.\n' > "$d/root/svr/core/data/zone/db.core.andrusonline.com"
  : > "$d/calls"
}

# run_plan <stack>: sets out (stdout and stderr) and rc to the stack's install plan run in the temp folder.
run_plan() {
  local stack=$1 u
  u="$(printf '%s' "$stack" | tr '[:lower:]' '[:upper:]')"
  out="$(env "${u}_ENV=$T/$stack/stack.env" "${u}_ROOT=$T/$stack/root" MON_CONFIG_DIR="$T/$stack/root/cfg" \
    STK_UNIT_DIR="$T/$stack/root/units" PLEX_SRC="$T/$stack/src" STUB_DIR="$T/$stack" \
    "$ROOT/stacks/$stack/install" plan 2>&1)"
  rc=$?
}

for stack in core monitor plex qbt; do
  setup "$stack"
  run_plan "$stack"
  [ "$rc" -eq 0 ] || fail "$stack plan exited $rc: $(printf '%s\n' "$out" | tail -n 2)"
  if grep -qv '^-n ' "$T/$stack/calls"; then
    fail "$stack plan called sudo without -n: $(grep -v '^-n ' "$T/$stack/calls" | head -n 1)"
  fi
  [ -s "$T/$stack/calls" ] || fail "$stack plan made no sudo call, so the test proves nothing"
  case "$out" in *"stub sudo"* | *[Pp]assword*) fail "$stack plan printed a prompt or stub failure: $out" ;; esac

  STUB_NO_LOGIN=1 run_plan "$stack"
  [ "$rc" -ne 0 ] || fail "$stack plan with no cached sudo exited 0"
  printf '%s\n' "$out" | grep -q '^blocked: needs sudo to read ' || fail "$stack plan with no cached sudo printed no blocked: line"
  case "$out" in *[Pp]assword*) fail "$stack plan with no cached sudo printed password text: $out" ;; esac
  echo "ok   $stack"
done
echo "PASS: dryrun-no-sudo"
