#!/usr/bin/env bash
# SI-FR-05 (ST473): every stack's install plan exits 0 and prints no error: line when the tools an earlier step installs are absent.
# Two cases per stack (core, plex, qbt): an empty machine, and a half-finished apply (later files present, no packages).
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
for tool in bash sh env cat cut cmp cp mkdir mktemp rm grep sed awk tr head tail find sort stat date dirname basename id tee wc ls readlink realpath uname getent git sha256sum timeout touch chmod ln mv test true false paste sleep install xargs expr chown; do
  real="$(command -v "$tool" 2> /dev/null || true)"
  if [ -n "$real" ]; then ln -s "$real" "$BIN/$tool"; fi
done
# The NAS share is a fixture: 05-nas-mount sees every folder as mounted. No step installs a mount, so the stub is not an installer tool.
printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN/mountpoint"; chmod +x "$BIN/mountpoint"
# ufw is in the golden image (REF-golden-image.md), so it is a base tool here: inactive with default allow, as a fresh node has it.
printf '#!/usr/bin/env bash\necho "Status: inactive"\necho "Default: allow (incoming), allow (outgoing)"\n' > "$BIN/ufw"; chmod +x "$BIN/ufw"
export PATH="$BIN"

# One env file per stack (placeholder values only). Each stack names its env, root and sudo variables; SUDO is empty, so no sudo is asked.
mkenv() { # mkenv <stack>: writes $T/<stack>.env
  local env="$T/$1.env"
  case "$1" in
    core) printf 'CORE_ROLE=primary\nCORE_PEER=10.10.0.3\nCORE_ZONE_URL=%s\nCORE_LAN=10.10.0.0/16\nCORE_ADMIN=10.10.0.9\nCORE_ADDR=10.10.0.2\n' "$T/zone.git" > "$env" ;;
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
for stack in core plex qbt; do
  empty="$T/empty-$stack"; mkdir -p "$empty"
  check_plan empty "$stack" "$empty"
done

# (2) A half-finished apply: the later files exist, the packages do not.
for stack in core plex qbt; do
  half="$T/half-$stack"; mkdir -p "$half"
  case "$stack" in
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

echo "ok: plan-from-empty.test"
