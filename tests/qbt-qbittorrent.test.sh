#!/usr/bin/env bash
# QBT-FR-13 (ST415): the qbt stack's install step 20-qbittorrent with stubs for apt-get, dpkg-query, id, getent, usermod and chown in a temp folder.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
STEP="$ROOT/stacks/qbt/install.d/20-qbittorrent"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Nothing here touches the real system: root commands go through a logging wrapper; the files sit under QBT_ROOT.
mkdir -p "$T/bin" "$T/tmp"
export STUB_DIR="$T" TMPDIR="$T/tmp" QBT_ENV="$T/qbt.env" QBT_ROOT="$T/root" QBT_SUDO="$T/bin/rootcmd -n" PATH="$T/bin:$PATH"
CFG="$T/root/svr/qbt/qBittorrent/config"
CONF="$CFG/qBittorrent.conf"
CATS="$CFG/categories.json"
CATS_WANT='{"tv-sonarr": {"save_path": "/nas/plex/qbt/sonarr"}, "radarr": {"save_path": ""}}'

cat > "$T/bin/rootcmd" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = -n ] && shift
echo "$*" >> "$STUB_DIR/calls"
exec "$@"
STUB
cat > "$T/bin/apt-get" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in qbittorrent-nox=*) echo "${a#qbittorrent-nox=}" > "$STUB_DIR/version" ;; esac; done
STUB
cat > "$T/bin/dpkg-query" <<'STUB'
#!/usr/bin/env bash
[ -f "$STUB_DIR/version" ] || exit 1
cat "$STUB_DIR/version"
STUB
cat > "$T/bin/id" <<'STUB'
#!/usr/bin/env bash
cat "$STUB_DIR/groups"
STUB
cat > "$T/bin/usermod" <<'STUB'
#!/usr/bin/env bash
echo "qbt nas" > "$STUB_DIR/groups"
STUB
cat > "$T/bin/getent" <<'STUB'
#!/usr/bin/env bash
[ -f "$STUB_DIR/nasgroup" ]
STUB
cat > "$T/bin/chown" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$T/bin"/*

step() { bash "$STEP" "$@"; }
# reset: a clean host: no package, qbt in no group but nas exists, no files, no env value.
reset() {
  rm -rf "$T/root" "$T/version" "$T/calls" "$T/out" "$T/qbt.env"
  : > "$T/calls"; echo qbt > "$T/groups"; touch "$T/nasgroup"
  printf 'OTHER=1\r\n' > "$T/qbt.env"
}
last() { tail -n 1 <<< "$1"; }

# (1) Executable, at most 120 lines, and a bad argument is refused.
[ -x "$STEP" ] || fail "step is not executable"
[ "$(wc -l < "$STEP")" -le 120 ] || fail "step is over 120 lines"
if step nope > /dev/null 2>&1; then fail "accepted a bad argument"; fi

# (2) Plan from clean: four changes, nothing written, no root command run.
reset; out="$(step plan)"
[ "$(last "$out")" = "changes: 4" ] || fail "plan from clean is not 4: $out"
grep -qx "would: install qbittorrent-nox 5.1.4-dmo1" <<< "$out" || fail "plan misses the package"
[ ! -e "$CONF" ] && [ ! -e "$CATS" ] || fail "plan wrote a file"
[ ! -s "$T/calls" ] || fail "plan ran a root command"

# (3) Apply from clean: the package, the group, both files, each as done:.
reset; out="$(step apply)"
[ "$(last "$out")" = "changes: 4" ] || fail "apply from clean is not 4: $out"
grep -qx "done: install qbittorrent-nox 5.1.4-dmo1" <<< "$out" || fail "apply misses the package"
[ "$(cat "$T/version")" = "5.1.4-dmo1" ] || fail "package not at the pin"
[ "$(grep -c '^usermod -aG nas qbt$' "$T/calls")" = 1 ] || fail "group not added once"
for line in '[BitTorrent]' 'Session\Interface=wg0-mullvad' 'Session\InterfaceName=wg0-mullvad' \
  'Session\DefaultSavePath=/nas/plex/qbt/save' 'Session\TempPath=/nas/plex/qbt/incomplete' \
  'Session\TempPathEnabled=true' '[Preferences]' 'WebUI\Port=8080' 'WebUI\Address=*' \
  'WebUI\LocalHostAuth=false' 'WebUI\AuthSubnetWhitelistEnabled=true' \
  'WebUI\AuthSubnetWhitelist=10.10.0.0/16' 'FileLogger\Path=/svr/qbt/logs' 'FileLogger\Enabled=true'; do
  grep -qxF -- "$line" "$CONF" || fail "conf lacks: $line"
done
if grep -qiE 'password|hash' "$CONF"; then fail "conf holds a password or hash"; fi
[ "$(stat -c %a "$CONF")" = 640 ] || fail "conf is not mode 0640"
[ "$(cat "$CATS")" = "$CATS_WANT" ] || fail "categories.json is not as decided"

# (4) Rerun: nothing changes, and the group is not added again.
out="$(step apply)"; [ "$(last "$out")" = "changes: 0" ] || fail "rerun is not 0: $out"
[ "$(step plan | tail -n 1)" = "changes: 0" ] || fail "plan after rerun is not 0"
[ "$(grep -c '^usermod -aG nas qbt$' "$T/calls")" = 1 ] || fail "rerun added the group again"

# (5) QBT_WEBUI_WHITELIST from the env file: quotes, spaces and a trailing CR are stripped.
reset; printf "QBT_WEBUI_WHITELIST='192.168.7.0/24'  \r\n" > "$T/qbt.env"
step apply > /dev/null
grep -qxF 'WebUI\AuthSubnetWhitelist=192.168.7.0/24' "$CONF" || fail "whitelist from env not used"

# (6) An existing conf is left alone; categories.json is still written.
reset; mkdir -p "$CFG"; printf 'custom\n' > "$CONF"
out="$(step apply)"; [ "$(last "$out")" = "changes: 3" ] || fail "existing conf: not 3 changes: $out"
[ "$(cat "$CONF")" = custom ] || fail "existing conf was changed"
[ "$(cat "$CATS")" = "$CATS_WANT" ] || fail "categories.json not written beside existing conf"

# (7) A missing nas group stops with one line, and no group change is attempted.
reset; rm "$T/nasgroup"
if step apply > "$T/out" 2>&1; then fail "a missing nas group did not fail"; fi
grep -qx "error: the group nas is missing" "$T/out" || fail "missing group message is wrong"
if grep -q usermod "$T/calls"; then fail "usermod was attempted"; fi

# (8) The package is judged against the pin: another version counts, the pin does not.
reset; echo 5.0.0 > "$T/version"
grep -qx "would: install qbittorrent-nox 5.1.4-dmo1" <<< "$(step plan)" || fail "other version not counted"
echo 5.1.4-dmo1 > "$T/version"
if step plan | grep -q "install qbittorrent-nox"; then fail "pinned version counted"; fi

# (9) An empty QBT_SUDO runs the root commands directly.
reset; QBT_SUDO='' bash "$STEP" apply > /dev/null
[ -f "$CONF" ] || fail "empty QBT_SUDO did not write the conf"
[ ! -s "$T/calls" ] || fail "empty QBT_SUDO still went through the wrapper"

echo "ok: qbt-qbittorrent.test"
