#!/usr/bin/env bash
# MVP1 monitor setup: Gatus v5.38.0 from its checked source tarball, run as user monitor. Asks for nothing but sudo.
# Reruns change nothing and end "changes: 0". Usage: setup-monitor.sh
set -euo pipefail

VER="v5.38.0"
URL="https://github.com/TwiN/gatus/archive/refs/tags/$VER.tar.gz"
SHA="31f14f397188e3d1ffcc8917f0d249572ae5fffb99fe7121d122a90adfb65931"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
GOVER="$(sed -n 's/^go = "\(.*\)"$/\1/p' "$HERE/mise.toml")"
ROOT=/opt/monitor
CFG=/svr/monitor/config
DATA=/svr/monitor/data
UNIT=/etc/systemd/system/gatus.service
changes=0
note() { echo "$*"; changes=$((changes + 1)); }

[ -n "$GOVER" ] || { echo "error: no go version in mise.toml" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || { echo "error: run as your own user; setup asks for sudo itself" >&2; exit 1; }
sudo -v

# user and folders
if ! id monitor >/dev/null 2>&1; then
  sudo useradd --system --home-dir /svr/monitor --no-create-home --shell /usr/sbin/nologin monitor
  note "done: user monitor"
fi
for d in /svr/monitor:root:0755 "$CFG:root:0750" "$DATA:monitor:0750"; do
  IFS=: read -r p o m <<<"$d"
  want_o="$o"; [ "$o" = root ] && want_g=root || want_g=monitor
  if [ ! -d "$p" ] || [ "$(stat -c '%U:%G:%a' "$p")" != "$o:$want_g:${m#0}" ]; then
    sudo install -d -o "$o" -g "$want_g" -m "$m" "$p"
    note "done: folder $p"
  fi
done
# the config folder is read by monitor through group access
sudo chgrp monitor "$CFG"; sudo chmod 0750 "$CFG"

# binary
if [ ! -x "$ROOT/$VER/gatus" ]; then
  go_ok() { local v; [ -x "$1" ] || return 1; v="$(cd / && "$1" version 2>/dev/null | sed -n 's/^go version go\([0-9.]*\).*/\1/p')"
    [ -n "$v" ] && [ "$(printf '%s\n%s\n' "$GOVER" "$v" | sort -V | head -n1)" = "$GOVER" ]; }
  GO=
  while IFS= read -r p; do case "$p" in */shims/go) continue ;; esac; go_ok "$p" && { GO="$p"; break; }; done < <(cd / && type -ap go 2>/dev/null)
  if [ -z "$GO" ]; then
    if ! command -v mise >/dev/null 2>&1 && [ -x "$HOME/.local/bin/mise" ]; then export PATH="$HOME/.local/bin:$PATH"; fi
    command -v mise >/dev/null 2>&1 || { echo "error: no go >= $GOVER and no mise on the PATH (machine setup.sh --for development installs mise)" >&2; exit 1; }
    mise install "go@$GOVER" >&2
    GO="$(mise which --tool "go@$GOVER" go)"
  fi
  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
  mkdir "$tmp/dl" "$tmp/src"
  curl -fsSL -o "$tmp/dl/gatus.tar.gz" "$URL" || { echo "error: download failed: $URL" >&2; exit 1; }
  got="$(sha256sum "$tmp/dl/gatus.tar.gz" | cut -d' ' -f1)"
  [ "$got" = "$SHA" ] || { echo "error: tarball sha256 $got is not the pinned $SHA; nothing built" >&2; exit 1; }
  tar -xzf "$tmp/dl/gatus.tar.gz" -C "$tmp/src" --strip-components=1
  (cd "$tmp/src" && GOTOOLCHAIN=local "$GO" build -trimpath -o "$tmp/gatus" .)
  sudo install -d -m 0755 "$ROOT/$VER"
  sudo install -m 0755 "$tmp/gatus" "$ROOT/$VER/gatus"
  note "done: build gatus $VER into $ROOT/$VER"
fi
if [ "$(readlink "$ROOT/current" 2>/dev/null || true)" != "$ROOT/$VER" ]; then
  sudo ln -sfn "$ROOT/$VER" "$ROOT/current"
  note "done: point $ROOT/current at $VER"
fi

# config: one built-in placeholder check, until the owner's targets arrive
cfgtmp="$(mktemp)"; unittmp="$(mktemp)"; trap 'rm -rf "${tmp:-}" "$cfgtmp" "$unittmp"' EXIT
cat > "$cfgtmp" <<'CFG'
# MVP1 placeholder: one built-in check so Gatus starts. Real targets come later.
storage: {type: sqlite, path: /svr/monitor/data/data.db}
endpoints:
  - name: placeholder
    group: monitor
    url: tcp://127.0.0.1:8080
    interval: 1m
    conditions: ['[CONNECTED] == true']
CFG
cat > "$unittmp" <<'UNIT'
[Unit]
Description=Gatus status page (monitor stack)
After=network-online.target
Wants=network-online.target

[Service]
User=monitor
Environment=GATUS_CONFIG_PATH=/svr/monitor/config/config.yaml
ExecStart=/opt/monitor/current/gatus
Restart=on-failure
AmbientCapabilities=CAP_NET_RAW
CapabilityBoundingSet=CAP_NET_RAW
NoNewPrivileges=yes

[Install]
WantedBy=multi-user.target
UNIT
restart=0
if ! sudo cmp -s "$cfgtmp" "$CFG/config.yaml" 2>/dev/null; then
  sudo install -m 0640 -o root -g monitor "$cfgtmp" "$CFG/config.yaml"
  note "done: write config.yaml"; restart=1
fi
if ! sudo cmp -s "$unittmp" "$UNIT" 2>/dev/null; then
  sudo install -m 0644 "$unittmp" "$UNIT"; sudo systemctl daemon-reload
  note "done: write unit gatus.service"; restart=1
fi
systemctl is-enabled --quiet gatus.service 2>/dev/null || { sudo systemctl enable gatus.service >/dev/null 2>&1; note "done: enable gatus.service"; }
# a failed unit is reset so a rerun recovers
systemctl is-failed --quiet gatus.service && sudo systemctl reset-failed gatus.service
if [ "$restart" = 1 ] || ! systemctl is-active --quiet gatus.service; then
  # the config is written first, then the unit restarts (Gatus crashed on a live reload once)
  if ! sudo systemctl restart gatus.service; then
    sudo journalctl -u gatus.service -n 30 --no-pager >&2; echo "error: gatus.service failed to start" >&2; exit 1
  fi
  note "done: restart gatus.service"
fi
# wait for health
ok=0
for _ in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:8080/health 2>/dev/null | grep -q '"UP"'; then ok=1; break; fi
  sleep 1
done
if [ "$ok" != 1 ]; then
  sudo journalctl -u gatus.service -n 30 --no-pager >&2; echo "error: /health did not answer UP" >&2; exit 1
fi
echo "changes: $changes"
