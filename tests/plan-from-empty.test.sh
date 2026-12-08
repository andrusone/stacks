#!/usr/bin/env bash
# SI-FR-05 (ST473): every stack's install plan exits 0 and prints no error: line when the tools an earlier step installs are absent.
# Two cases per stack (core, plex, qbt, monitor): an empty machine, and a half-finished apply (later files present, no packages).
# PATH holds only base system tools (no named, unbound, ufw, chronyc, dpkg-query, apt-get, systemctl, mullvad), and every root command is empty, so nothing real is touched.
# shellcheck disable=SC2016
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# The base tools the steps use, linked from the host. Installer tools are left out on purpose.
BIN="$T/bin"; mkdir -p "$BIN"
for tool in bash sh env cat cut cmp cp mkdir mktemp rm grep sed awk tr head tail find sort stat date dirname basename id tee wc ls readlink realpath uname getent git sha256sum timeout touch chmod ln mv test true false paste sleep install xargs expr chown tar gzip; do
  real="$(command -v "$tool" 2> /dev/null || true)"
  if [ -n "$real" ]; then ln -s "$real" "$BIN/$tool"; fi
done
# The NAS share is a fixture: 05-nas-mount sees every folder as mounted. No step installs a mount, so the stub is not an installer tool.
printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN/mountpoint"; chmod +x "$BIN/mountpoint"
# ufw is in the golden image (REF-golden-image.md), so it is a base tool here: inactive with default allow, as a fresh node has it.
printf '#!/usr/bin/env bash\necho "Status: inactive"\necho "Default: allow (incoming), allow (outgoing)"\n' > "$BIN/ufw"; chmod +x "$BIN/ufw"
# ST550: 02-limits reads this node's addresses and the default route from ip, pings the gateway, and reads the DNS servers from resolvectl.
# Stubs of a good node: the gateway answers, and DNS is not this node, so the real gateway check never runs here.
printf '#!/usr/bin/env bash\ncase "$*" in *route*) echo "default via 10.10.0.1 dev eth0" ;; *addr*) echo "2: eth0    inet 10.10.0.2/16 brd 10.10.255.255 scope global eth0" ;; esac\n' > "$BIN/ip"
printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN/ping"
printf '#!/usr/bin/env bash\necho "Link 2 (eth0): 1.1.1.1 9.9.9.9"\n' > "$BIN/resolvectl"
chmod +x "$BIN/ip" "$BIN/ping" "$BIN/resolvectl"
export PATH="$BIN"

# One env file per stack (placeholder values only). Each stack names its env, root and sudo variables; SUDO is empty, so no sudo is asked.
mkenv() { # mkenv <stack>: writes $T/<stack>.env
  local env="$T/$1.env"
  case "$1" in
    core) printf 'CORE_ROLE=primary\nCORE_PEER=10.10.0.3\nCORE_ZONE_URL=%s\nCORE_LAN=10.10.0.0/16\nCORE_ADMIN=10.10.0.9\nCORE_ADDR=10.10.0.2\n' "$T/zone.git" > "$env"
      # ST542: the zone-sync timer needs its deploy key to exist (45-zone-timer); a placeholder file stands in for the registered key.
      : > "$T/deploy-key" && printf 'CORE_DEPLOY_KEY=%s\n' "$T/deploy-key" >> "$env" ;;
    plex) printf 'PLEX_CLAIM=claim-placeholder\nTMDB_API_KEY=placeholder\nMDBLIST_API_KEY=placeholder\nRADARR_URL=http://192.0.2.30:7878\nRADARR_API_KEY=placeholder\n' > "$env" ;;
    qbt) printf 'MULLVAD_ACCOUNT=placeholder-mullvad-account\nQBT_ADMIN=10.10.0.0/16\n' > "$env" ;;
  esac
}

# The core zone lives in a local bare repository, as core-plan-fresh does, so 05-zone can clone it.
git init -q --bare "$T/zone.git"
git init -q "$T/src"
printf '%s\n' '$ORIGIN core.andrusonline.com.' '$TTL 3600' \
  '@ IN SOA ns1.core.andrusonline.com. hostmaster.core.andrusonline.com. 1 3600 900 604800 300' \
  '@ IN NS ns1.core.andrusonline.com.' 'ns1 IN A 10.10.0.2' > "$T/src/db.core.andrusonline.com"
git -C "$T/src" add db.core.andrusonline.com
git -C "$T/src" -c user.name=test -c user.email=test@example.invalid commit -q -m zone
git -C "$T/src" push -q "$T/zone.git" HEAD:refs/heads/main

# check_plan <case> <stack> <root>: the stack's whole plan exits 0, prints no error: line, and ends "changes: n".
check_plan() {
  local case_name="$1" stack="$2" root="$3" out rc=0 last prefix
  case "$stack" in
    core) prefix=CORE ;;
    plex) prefix=PLEX ;;
    qbt) prefix=QBT ;;
    monitor) prefix=MON ;;  # ST473: MON_SUDO empty (no sudo asked); monitor has no env file to name
  esac
  mkenv "$stack"
  out="$(env "${prefix}_ENV=$T/$stack.env" "${prefix}_ROOT=$root" "${prefix}_SUDO=" \
    bash "$ROOT/stacks/$stack/install" plan 2>&1)" || rc=$?
  [ "$rc" -eq 0 ] || { printf '%s\n' "$out" >&2; fail "$stack plan ($case_name) exited $rc"; }
  if grep -q '^error:' <<< "$out"; then printf '%s\n' "$out" >&2; fail "$stack plan ($case_name) printed an error: line"; fi
  last="$(tail -n 1 <<< "$out")"
  [[ "$last" =~ ^changes:\ [0-9]+$ ]] || fail "$stack plan ($case_name) does not end with changes: n (got: $last)"
  echo "ok: $stack plan ($case_name): $last"
}

# (1) An empty machine: no files under the root and no installed tools.
for stack in core plex qbt monitor; do
  empty="$T/empty-$stack"; mkdir -p "$empty"
  check_plan empty "$stack" "$empty"
done

# (2) A half-finished apply: the later files exist, the packages do not.
for stack in core plex qbt monitor; do
  half="$T/half-$stack"; mkdir -p "$half"
  case "$stack" in
    monitor) ;;  # no step of monitor depends on an earlier stack's install: its half-finished case is its empty one
    core)
      mkdir -p "$half/svr/core/data/zone" "$half/etc/bind" "$half/etc/unbound/unbound.conf.d" "$half/etc/chrony/conf.d"
      cp "$T/src/db.core.andrusonline.com" "$half/svr/core/data/zone/db.core.andrusonline.com"
      printf 'options {\n};\n' > "$half/etc/bind/named.conf.options"
      ;;
    plex)
      mkdir -p "$half/svr/plex/config" "$half/opt/plex/kometa/current"
      printf 'plex: {}\n' > "$half/svr/plex/config/kometa.yml"
      ;;
    qbt)
      mkdir -p "$half/etc/apt/sources.list.d" "$half/etc/systemd/system"
      printf 'deb [signed-by=/usr/share/keyrings/mullvad-keyring.asc] https://repository.mullvad.net/deb/stable stable main\n' > "$half/etc/apt/sources.list.d/mullvad.list"
      ;;
  esac
  check_plan half-finished "$stack" "$half"
done

# (3) SI-FR-05 (ST473): the apply of 20-qbittorrent and 20-kometa refreshes the apt index by 10-packages' rule. Stub apt tools in their own
# folder, first on PATH; the stub install gets 404 until an update ran (or the install_404 or apt_fail marker is set). Nothing real is installed.
export APT_STATE="$T/apt-state"
APT_BIN="$T/apt-bin"; mkdir -p "$APT_BIN"
cat > "$APT_BIN/apt-get" <<'STUB'
#!/usr/bin/env bash
echo "apt-get $*" >> "$APT_STATE/calls"
if [ "$1" = update ]; then touch "$APT_STATE/updated"; exit 0; fi
[ -f "$APT_STATE/apt_fail" ] && { echo "E: stub failure" >&2; exit 100; }
if [ ! -f "$APT_STATE/updated" ] || [ -f "$APT_STATE/install_404" ]; then echo "E: Failed to fetch 404 Not Found" >&2; exit 100; fi
exit 0
STUB
cat > "$APT_BIN/dpkg-query" <<'STUB'
#!/usr/bin/env bash
if [ -f "$APT_STATE/pinned" ]; then printf '5.1.4-dmo1'; exit 0; fi
exit 1
STUB
cat > "$APT_BIN/id" <<'STUB'
#!/usr/bin/env bash
echo "qbt nas"
STUB
cat > "$APT_BIN/curl" <<'STUB'
#!/usr/bin/env bash
cp "$APT_STATE/kometa.tar.gz" "$3"
STUB
for stub in getent chown chmod systemctl; do printf '#!/usr/bin/env bash\nexit 0\n' > "$APT_BIN/$stub"; done
# mullvad: logged in, so the step makes no login; the settings read as empty and are set (each set exits 0).
cat > "$APT_BIN/mullvad" <<'STUB'
#!/usr/bin/env bash
if [ "$1 $2" = "account get" ]; then echo "Mullvad account: 1234 5678 9012"; fi
if [ "$1" = status ]; then echo "Connected to test"; fi
exit 0
STUB
chmod +x "$APT_BIN"/*

# apt_case fresh|stale [marker...]: a clean state. The index is fresh (written now) or stale (two days old); each marker is a flag file.
apt_case() {
  local age="$1"; shift
  rm -rf "$APT_STATE" "$T/apt-lists"; mkdir -p "$APT_STATE" "$T/apt-lists"
  if [ "$age" = fresh ]; then touch "$T/apt-lists/stub_Packages"; else touch -d '2 days ago' "$T/apt-lists/stub_Packages"; fi
  for marker in "$@"; do touch "$APT_STATE/$marker"; done
}
apt_calls() { cat "$APT_STATE/calls" 2> /dev/null || true; }
# apt_run FILE ENV...: one apply of a step with the stub tools first on PATH; sets rc, and keeps its output in apt-out and apt-err.
apt_run() {
  local file="$1"; shift
  rc=0; env "$@" PATH="$APT_BIN:$BIN" bash "$file" apply > "$T/apt-out" 2> "$T/apt-err" || rc=$?
}
QBT_STEP="$ROOT/stacks/qbt/install.d/20-qbittorrent"
PLEX_STEP="$ROOT/stacks/plex/install.d/20-kometa"
QBT_ENV_ARGS=("QBT_ENV=$T/none.env" "QBT_ROOT=$T/qbt-root" "QBT_SUDO=" "QBT_APT_LISTS=$T/apt-lists")
PLEX_ENV_ARGS=("PLEX_ENV=$T/none.env" "PLEX_ROOT=$T/plex-root" "PLEX_SUDO=" "PLEX_APT_LISTS=$T/apt-lists")

# qbt: a stale index refreshes once before the install; the pinned package is one install.
apt_case stale
apt_run "$QBT_STEP" "${QBT_ENV_ARGS[@]}"
[ "$rc" -eq 0 ] || { cat "$T/apt-err" >&2; fail "qbt apply with a stale index exited $rc"; }
[ "$(apt_calls)" = "$(printf '%s\n' 'apt-get update' 'apt-get install -y qbittorrent-nox=5.1.4-dmo1')" ] \
  || fail "qbt stale index: expected update then the pinned install, got: $(apt_calls | tr '\n' ' ')"
echo "ok: qbt apply, stale index: update then install"

# qbt: a fresh index tries the install first; the 404 refreshes once and the retry installs.
apt_case fresh
apt_run "$QBT_STEP" "${QBT_ENV_ARGS[@]}"
[ "$rc" -eq 0 ] || { cat "$T/apt-err" >&2; fail "qbt apply with a fresh index exited $rc after a 404"; }
[ "$(apt_calls)" = "$(printf '%s\n' 'apt-get install -y qbittorrent-nox=5.1.4-dmo1' 'apt-get update' 'apt-get install -y qbittorrent-nox=5.1.4-dmo1')" ] \
  || fail "qbt fresh index: expected install, update, install, got: $(apt_calls | tr '\n' ' ')"
echo "ok: qbt apply, fresh index: install, 404, update, retry"

# qbt: a stale index, and the install still gets 404: one update, no retry, exit 1.
apt_case stale install_404
apt_run "$QBT_STEP" "${QBT_ENV_ARGS[@]}"
[ "$rc" -eq 1 ] || fail "qbt 404 after a refresh did not exit 1 (rc $rc)"
[ "$(apt_calls | grep -c '^apt-get update')" -eq 1 ] && [ "$(apt_calls | wc -l)" -eq 2 ] \
  || fail "qbt 404 after a refresh did not stop after one update and one install"
echo "ok: qbt apply, 404 after a refresh: no second update"

# qbt: a fresh index and a non-404 failure: no update at all, one install, exit 1.
apt_case fresh apt_fail
apt_run "$QBT_STEP" "${QBT_ENV_ARGS[@]}"
if [ "$rc" -ne 1 ] || [ "$(apt_calls | wc -l)" -ne 1 ] || grep -q 'apt-get update' <<< "$(apt_calls)"; then
  fail "qbt non-404 failure: expected one install and no update, exit 1 (rc $rc)"
fi
echo "ok: qbt apply, non-404 failure: one install, no update"

# qbt: the pinned package is present: no apt-get at all.
apt_case stale pinned
apt_run "$QBT_STEP" "${QBT_ENV_ARGS[@]}"
[ "$rc" -eq 0 ] && [ -z "$(apt_calls)" ] || fail "qbt rerun with the pinned package ran apt-get (rc $rc)"
echo "ok: qbt apply, pinned package present: no apt-get"

# kometa: the tarball and requirements.txt are the fixtures, so the pins match. Python3 is absent, so the step needs python3-venv
# from apt first; the venv build then stops the step (exit 1), which is not what this checks: only the apt calls are.
mkdir -p "$T/kometa-src/Kometa-2.4.8"; printf 'requests\n' > "$T/kometa-src/Kometa-2.4.8/requirements.txt"
kometa_pins() {
  tar -czf "$APT_STATE/kometa.tar.gz" -C "$T/kometa-src" Kometa-2.4.8
  KOMETA_PINS=("PLEX_KOMETA_URL=https://example.invalid/kometa.tar.gz" \
    "PLEX_KOMETA_SHA256=$(sha256sum "$APT_STATE/kometa.tar.gz" | cut -d' ' -f1)" \
    "PLEX_KOMETA_REQ_SHA256=$(sha256sum "$T/kometa-src/Kometa-2.4.8/requirements.txt" | cut -d' ' -f1)")
}
kometa_case() { # kometa_case fresh|stale [marker...]: a clean state, then the fixtures
  apt_case "$@"
  kometa_pins
}
kometa_case stale
apt_run "$PLEX_STEP" "${PLEX_ENV_ARGS[@]}" "${KOMETA_PINS[@]}"
[ "$(apt_calls | head -n 2)" = "$(printf '%s\n' 'apt-get update' 'apt-get install -y python3-venv')" ] \
  || fail "kometa stale index: expected update then python3-venv, got: $(apt_calls | tr '\n' ' ')"
echo "ok: kometa apply, stale index: update then python3-venv"

kometa_case fresh
apt_run "$PLEX_STEP" "${PLEX_ENV_ARGS[@]}" "${KOMETA_PINS[@]}"
[ "$(apt_calls | head -n 3)" = "$(printf '%s\n' 'apt-get install -y python3-venv' 'apt-get update' 'apt-get install -y python3-venv')" ] \
  || fail "kometa fresh index: expected install, update, install, got: $(apt_calls | tr '\n' ' ')"
echo "ok: kometa apply, fresh index: install, 404, update, retry"

kometa_case fresh apt_fail
apt_run "$PLEX_STEP" "${PLEX_ENV_ARGS[@]}" "${KOMETA_PINS[@]}"
if [ "$(apt_calls | wc -l)" -ne 1 ] || grep -q 'apt-get update' <<< "$(apt_calls)" || ! grep -q 'apt-get install python3-venv failed' "$T/apt-err"; then
  fail "kometa non-404 failure: expected one install, no update, and its error line"
fi
echo "ok: kometa apply, non-404 failure: one install, no update"

# (4) SI-FR-05 (ST473): the Plex .deb install (10-plex) and the Mullvad install (10-mullvad) follow the same rule: at most one apt-get
# update per step. The .deb is the tarball fixture (its SHA-256 is the pin), so the step's download and check pass.
plex_case() { # plex_case fresh|stale [marker...]: a clean apt state, then the .deb fixture and its pin
  apt_case "$@"
  kometa_pins
  PLEX_DEB_PINS=("PLEX_DEB_URL=https://example.invalid/plexmediaserver.deb" \
    "PLEX_DEB_SHA256=$(sha256sum "$APT_STATE/kometa.tar.gz" | cut -d' ' -f1)")
}
# The .deb path is a temp file, so the calls are compared with it made fixed.
plex_calls() { apt_calls | sed -E 's#^apt-get install -y .*plexmediaserver\.deb$#apt-get install -y DEB#'; }
PLEX_DEB_ARGS=("PLEX_ENV=$T/none.env" "PLEX_ROOT=$T/plex-deb-root" "PLEX_SUDO=" "PLEX_APT_LISTS=$T/apt-lists")
DEB_STEP="$ROOT/stacks/plex/install.d/10-plex"

plex_case stale
apt_run "$DEB_STEP" "${PLEX_DEB_ARGS[@]}" "${PLEX_DEB_PINS[@]}"
[ "$rc" -eq 0 ] && [ "$(plex_calls)" = "$(printf '%s\n' 'apt-get update' 'apt-get install -y DEB')" ] \
  || { cat "$T/apt-err" >&2; fail "plex .deb stale index: expected update then install, rc $rc, got: $(plex_calls | tr '\n' ' ')"; }
echo "ok: plex .deb apply, stale index: update then install"

plex_case fresh
apt_run "$DEB_STEP" "${PLEX_DEB_ARGS[@]}" "${PLEX_DEB_PINS[@]}"
[ "$rc" -eq 0 ] && [ "$(plex_calls)" = "$(printf '%s\n' 'apt-get install -y DEB' 'apt-get update' 'apt-get install -y DEB')" ] \
  || { cat "$T/apt-err" >&2; fail "plex .deb fresh index: expected install, update, install, rc $rc, got: $(plex_calls | tr '\n' ' ')"; }
echo "ok: plex .deb apply, fresh index: install, 404, update, retry"

plex_case stale install_404
apt_run "$DEB_STEP" "${PLEX_DEB_ARGS[@]}" "${PLEX_DEB_PINS[@]}"
[ "$rc" -eq 1 ] && [ "$(plex_calls)" = "$(printf '%s\n' 'apt-get update' 'apt-get install -y DEB')" ] \
  || fail "plex .deb 404 after a refresh: expected one update, one install, exit 1 (rc $rc)"
echo "ok: plex .deb apply, 404 after a refresh: no second update"

# Mullvad: the key is already in the root (its fingerprint check is not this test), and the source list is present or absent.
MV_LIST='deb [signed-by=/usr/share/keyrings/mullvad-keyring.asc] https://repository.mullvad.net/deb/stable stable main'
MV_ARGS=("QBT_ENV=$T/none.env" "QBT_ROOT=$T/mv-root" "QBT_SUDO=" "QBT_APT_LISTS=$T/apt-lists")
MV_STEP="$ROOT/stacks/qbt/install.d/10-mullvad"
mv_case() { # mv_case with-list|no-list fresh|stale [marker...]: a clean apt state and a Mullvad root
  local listed="$1"; shift
  rm -rf "$T/mv-root"; mkdir -p "$T/mv-root/usr/share/keyrings"
  touch "$T/mv-root/usr/share/keyrings/mullvad-keyring.asc"
  if [ "$listed" = with-list ]; then
    mkdir -p "$T/mv-root/etc/apt/sources.list.d"; printf '%s\n' "$MV_LIST" > "$T/mv-root/etc/apt/sources.list.d/mullvad.list"
  fi
  apt_case "$@"
}
MV_PIN='apt-get install -y mullvad-vpn=2026.5'

mv_case with-list stale
apt_run "$MV_STEP" "${MV_ARGS[@]}"
[ "$rc" -eq 0 ] && [ "$(apt_calls)" = "$(printf '%s\n' 'apt-get update' "$MV_PIN")" ] \
  || { cat "$T/apt-err" >&2; fail "mullvad stale index: expected update then the pinned install, rc $rc, got: $(apt_calls | tr '\n' ' ')"; }
echo "ok: mullvad apply, stale index: update then install"

mv_case with-list fresh
apt_run "$MV_STEP" "${MV_ARGS[@]}"
[ "$rc" -eq 0 ] && [ "$(apt_calls)" = "$(printf '%s\n' "$MV_PIN" 'apt-get update' "$MV_PIN")" ] \
  || { cat "$T/apt-err" >&2; fail "mullvad fresh index: expected install, update, install, rc $rc, got: $(apt_calls | tr '\n' ' ')"; }
echo "ok: mullvad apply, fresh index: install, 404, update, retry"

# No list yet: step 2 writes it and updates once. The index is still stale on disk, but that update is this step's only one.
mv_case no-list stale
apt_run "$MV_STEP" "${MV_ARGS[@]}"
[ "$rc" -eq 0 ] && [ "$(apt_calls)" = "$(printf '%s\n' 'apt-get update' "$MV_PIN")" ] \
  || { cat "$T/apt-err" >&2; fail "mullvad new list, stale index: expected one update then install, rc $rc, got: $(apt_calls | tr '\n' ' ')"; }
echo "ok: mullvad apply, new source list: one update (step 2), then install"

mv_case no-list fresh install_404
apt_run "$MV_STEP" "${MV_ARGS[@]}"
[ "$rc" -eq 1 ] && [ "$(apt_calls)" = "$(printf '%s\n' 'apt-get update' "$MV_PIN")" ] \
  || fail "mullvad 404 after step 2's update: expected one update, one install, exit 1 (rc $rc)"
echo "ok: mullvad apply, 404 after the step's update: no second update"

mv_case with-list fresh apt_fail
apt_run "$MV_STEP" "${MV_ARGS[@]}"
[ "$rc" -eq 1 ] && [ "$(apt_calls)" = "$MV_PIN" ] \
  || fail "mullvad non-404 failure: expected one install and no update, exit 1 (rc $rc)"
echo "ok: mullvad apply, non-404 failure: one install, no update"

echo "ok: plan-from-empty.test"
