#!/usr/bin/env bash
# QBT-FR-16 (ST418): the six qbt check files, healthy and then each part broken in turn, with stubs for dpkg-query, systemctl, ip,
# mullvad, curl and ufw in a temp folder. Nothing here touches the real system.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/.." && pwd -P)"
CHECK="$ROOT/stacks/qbt/check.d"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$T/bin" "$T/s"
export S="$T/s" QBT_ROOT="$T/root" QBT_SUDO="$T/bin/rootcmd -n" PATH="$T/bin:$PATH"
cat > "$T/bin/rootcmd" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = -n ] && shift
exec "$@"
STUB
# Each stub reads its state from flag or value files in $S.
cat > "$T/bin/dpkg-query" <<'STUB'
#!/usr/bin/env bash
[ -f "$S/pkg-$3" ] || exit 1
cat "$S/pkg-$3"
STUB
cat > "$T/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
[ -f "$S/$1-$3" ]
STUB
cat > "$T/bin/ip" <<'STUB'
#!/usr/bin/env bash
[ -f "$S/tunnel" ]
STUB
cat > "$T/bin/mullvad" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  status) if [ -f "$S/connected" ]; then echo Connected; echo "Tunnel: wg0-mullvad"; else echo Disconnected; fi ;;
  auto-connect | lockdown-mode) echo "Setting: $(cat "$S/$1")" ;;
esac
STUB
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
[ -f "$S/webui" ]
STUB
cat > "$T/bin/ufw" <<'STUB'
#!/usr/bin/env bash
if [ -f "$S/ufw-active" ]; then echo "Status: active"; else echo "Status: inactive"; fi
cat "$S/ufw-rules" 2> /dev/null || true
STUB
chmod +x "$T/bin"/*

# heal: a healthy host with every part right.
heal() {
  rm -rf "${S:?}"/* "${QBT_ROOT:?}"
  echo 2026.5 > "$S/pkg-mullvad-vpn"; echo 5.1.4-dmo1 > "$S/pkg-qbittorrent-nox"
  touch "$S/is-enabled-mullvad-daemon" "$S/is-active-mullvad-daemon" "$S/is-enabled-qbittorrent-nox" \
    "$S/is-active-qbittorrent-nox" "$S/is-enabled-mullvad-health.timer" "$S/tunnel" "$S/connected" "$S/webui" "$S/ufw-active"
  echo on > "$S/auto-connect"; echo on > "$S/lockdown-mode"; echo "8080/tcp ALLOW 10.10.0.0/16" > "$S/ufw-rules"
  mkdir -p "$QBT_ROOT/svr/qbt/qBittorrent/config"
  echo 'Session\Interface=wg0-mullvad' > "$QBT_ROOT/svr/qbt/qBittorrent/config/qBittorrent.conf"
}
# break_part NAME: break that one part and nothing else.
break_part() {
  case "$1" in
    10-package) echo 2026.4 > "$S/pkg-mullvad-vpn" ;;
    20-units) rm -f "$S/is-enabled-mullvad-health.timer" ;;
    30-tunnel) rm -f "$S/tunnel" ;;
    40-settings) echo off > "$S/lockdown-mode" ;;
    50-webui) rm -f "$S/webui" ;;
    60-firewall) : > "$S/ufw-rules" ;;
  esac
}
expect_ok() { # NAME: exits 0 and prints nothing
  local out
  out="$(bash "$CHECK/$1" 2>&1)" || fail "$1 failed on a healthy host: $out"
  [ -z "$out" ] || fail "$1 printed on a healthy host: $out"
}
expect_fail() { # NAME: exits 1 and prints exactly one line
  local out
  if out="$(bash "$CHECK/$1" 2>&1)"; then fail "$1 passed on a broken host"; fi
  [ "$(wc -l <<< "$out")" -eq 1 ] || fail "$1 did not print one line: $out"
}

# (1) Six executable files, at most 60 lines each, shellcheck-clean.
for part in 10-package 20-units 30-tunnel 40-settings 50-webui 60-firewall; do
  [ -x "$CHECK/$part" ] || fail "$part is not executable"
  [ "$(wc -l < "$CHECK/$part")" -le 60 ] || fail "$part is over 60 lines"
done
shellcheck "$CHECK"/* || fail "shellcheck on check.d"

# (2) Healthy: every part is silent and exits 0; an empty QBT_SUDO still runs the stubs.
heal
for part in 10-package 20-units 30-tunnel 40-settings 50-webui 60-firewall; do expect_ok "$part"; done
[ -z "$(QBT_SUDO='' bash "$CHECK/60-firewall")" ] || fail "empty QBT_SUDO did not run ufw directly"

# (3) Each part broken in turn: that part alone prints one line and exits 1; the others stay silent.
for part in 10-package 20-units 30-tunnel 40-settings 50-webui 60-firewall; do
  heal; break_part "$part"
  expect_fail "$part"
  for other in 10-package 20-units 30-tunnel 40-settings 50-webui 60-firewall; do
    [ "$other" = "$part" ] || expect_ok "$other"
  done
done

echo "ok: qbt-check.test"
