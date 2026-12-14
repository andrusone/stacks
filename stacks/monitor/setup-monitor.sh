#!/usr/bin/env bash
# MVP 1 of the monitor stack (OC21, MON-FR-02 to MON-FR-05): Gatus v5.38.0 built from its checked source tarball,
# run as user monitor with CAP_NET_RAW as its only capability, serving one built-in placeholder check on port 8080.
# Usage: setup-monitor.sh (no arguments; run it as your own user, it asks for sudo itself).
# Prints one line per change and ends "changes: n". A rerun changes nothing and ends "changes: 0".
# Overrides for tests: MON_ROOT (/opt/monitor), MON_SVR (/svr/monitor), MON_UNIT_DIR (/etc/systemd/system),
# MON_USER (monitor), MON_GATUS_URL, MON_GATUS_SHA256, MON_SUDO (default sudo; empty means none), LISTEN_WAIT (30).
set -euo pipefail

[ "$#" -eq 0 ] || { echo "error: setup-monitor.sh takes no arguments" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || { echo "error: run setup-monitor.sh as your own user; it asks for sudo itself" >&2; exit 1; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="${MON_ROOT:-/opt/monitor}"
SVR="${MON_SVR:-/svr/monitor}"
UNIT_DIR="${MON_UNIT_DIR:-/etc/systemd/system}"
MONUSER="${MON_USER:-monitor}"
URL="${MON_GATUS_URL:-https://github.com/TwiN/gatus/archive/refs/tags/v5.38.0.tar.gz}"
SHA="${MON_GATUS_SHA256:-31f14f397188e3d1ffcc8917f0d249572ae5fffb99fe7121d122a90adfb65931}"
SUDO="${MON_SUDO-sudo}"
WAIT="${LISTEN_WAIT:-30}"
VER="v5.38.0"
UNIT="gatus.service"
PORT=8080
LAN="10.10.0.0/16"
GOVER="$(sed -n 's/^go = "\(.*\)"$/\1/p' "$HERE/mise.toml")"
[ -n "$GOVER" ] || { echo "error: no go version in $HERE/mise.toml" >&2; exit 1; }
root_run() { ${SUDO:+"$SUDO"} "$@"; }

n=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
if [ -n "$SUDO" ]; then
  "$SUDO" -v || { echo "error: sudo is needed; run setup-monitor.sh in a terminal" >&2; exit 1; }
fi
for tool in curl tar sha256sum systemctl; do
  command -v "$tool" >/dev/null 2>&1 || { echo "error: $tool is not installed" >&2; exit 1; }
done
# A failed unit from an earlier run is cleared first, so a rerun can recover.
root_run systemctl reset-failed "$UNIT" 2>/dev/null || true

# 1. The service user.
if ! id "$MONUSER" >/dev/null 2>&1; then
  root_run useradd --system --no-create-home --shell /usr/sbin/nologin "$MONUSER"
  echo "done: create user $MONUSER"; n=$((n + 1))
fi

# 2. Gatus, built from the tarball whose SHA-256 is the pin. A go at the pin or newer builds it; otherwise mise installs the pin.
go_ok() {
  local v
  [ -x "$1" ] || return 1
  v="$(cd / && "$1" version 2>/dev/null | sed -n 's/^go version go\([0-9.]*\).*/\1/p')"
  [ -n "$v" ] && [ "$(printf '%s\n%s\n' "$GOVER" "$v" | sort -V | head -n 1)" = "$GOVER" ]
}
find_go() {
  local p
  while IFS= read -r p; do
    case "$p" in */shims/go) continue ;; esac
    if go_ok "$p"; then GO="$p"; return 0; fi
  done < <(cd / && type -ap go)
  p="$(cd / && mise which go 2>/dev/null)" && go_ok "$p" && GO="$p"
}
has_bin() { [ -x "$ROOT/$VER/gatus" ] && grep -Fq "sha256 $SHA" "$ROOT/$VER/source.txt" 2>/dev/null; }
if ! has_bin; then
  curl -fsSL -o "$tmp/gatus.tar.gz" "$URL" || { echo "error: download failed: $URL" >&2; exit 1; }
  got="$(sha256sum "$tmp/gatus.tar.gz" | cut -d' ' -f1)"
  if [ "$got" != "$SHA" ]; then
    echo "error: gatus tarball sha256 $got is not the pinned $SHA; nothing built" >&2
    exit 1
  fi
  mkdir "$tmp/src"
  tar -xzf "$tmp/gatus.tar.gz" -C "$tmp/src" --strip-components=1
  if find_go; then
    (cd "$tmp/src" && GOTOOLCHAIN=local "$GO" build -trimpath -o "$tmp/gatus" .)
  else
    command -v mise >/dev/null 2>&1 || { echo "error: no go $GOVER or newer and no mise; machine setup.sh --profile server provides mise" >&2; exit 1; }
    mise install "go@$GOVER" >&2
    (cd "$tmp/src" && GOTOOLCHAIN=local mise exec "go@$GOVER" -- go build -trimpath -o "$tmp/gatus" .)
  fi
  printf 'gatus %s from %s\nsha256 %s\n' "$VER" "$URL" "$SHA" > "$tmp/source.txt"
  root_run mkdir -p "$ROOT/$VER"
  root_run install -m 0755 "$tmp/gatus" "$ROOT/$VER/gatus"
  root_run install -m 0644 "$tmp/source.txt" "$ROOT/$VER/source.txt"
  echo "done: build gatus $VER into $ROOT/$VER"; n=$((n + 1))
fi
if [ "$(readlink "$ROOT/current" 2>/dev/null || true)" != "$ROOT/$VER" ]; then
  root_run ln -sfn "$ROOT/$VER" "$ROOT/current"
  echo "done: point $ROOT/current at $ROOT/$VER"; n=$((n + 1))
fi

# 3. The folders: /svr/monitor (root), config and data (owned by the service user, so it can read and write them).
if [ ! -d "$SVR" ]; then root_run install -d -m 0755 "$SVR"; echo "done: make $SVR"; n=$((n + 1)); fi
for d in config data; do
  if [ ! -d "$SVR/$d" ]; then
    root_run install -d -m 0750 -o "$MONUSER" -g "$MONUSER" "$SVR/$d"
    echo "done: make $SVR/$d"; n=$((n + 1))
  fi
done

# 4. The unit: the binary as MONUSER, CAP_NET_RAW only (as in SPEC-monitor MON-FR-03).
cat > "$tmp/gatus.service" <<UNIT_TEXT
[Unit]
Description=Gatus status page (monitor stack)
After=network-online.target
Wants=network-online.target
RequiresMountsFor=/svr

[Service]
User=$MONUSER
Environment=GATUS_CONFIG_PATH=$SVR/config
ExecStart=$ROOT/current/gatus
Restart=on-failure
AmbientCapabilities=CAP_NET_RAW
CapabilityBoundingSet=CAP_NET_RAW

[Install]
WantedBy=multi-user.target
UNIT_TEXT
if ! cmp -s "$tmp/gatus.service" "$UNIT_DIR/$UNIT" 2>/dev/null; then
  root_run install -m 0644 "$tmp/gatus.service" "$UNIT_DIR/$UNIT"
  root_run systemctl daemon-reload
  echo "done: write unit $UNIT_DIR/$UNIT"; n=$((n + 1))
fi
if ! systemctl is-enabled --quiet "$UNIT" 2>/dev/null; then
  root_run systemctl enable "$UNIT" >/dev/null
  echo "done: enable $UNIT"; n=$((n + 1))
fi

# 5. The checks file and the storage file (history in SQLite, so it survives a restart). The one check is a placeholder:
# loopback ping, no owner target. The stack's config.yaml replaces it in a later rung.
cat > "$tmp/config.yaml" <<'CONFIG_TEXT'
# MVP 1 placeholder: one built-in check on the loopback address, so the page has a suite. Owner targets come later.
suites:
  - name: Placeholder
    group: MVP 1
    interval: 1m
    endpoints:
      - name: loopback ping
        url: 'icmp://127.0.0.1'
        conditions: ['[CONNECTED] == true']
CONFIG_TEXT
printf 'storage: {type: sqlite, path: %s/data/data.db}\n' "$SVR" > "$tmp/storage.yaml"
cfg_changed=0
want() { # want NAME: make $SVR/config/NAME equal $tmp/NAME, owned by MONUSER, mode 640. Reads go through root: the folder is the service user's.
  if root_run test -f "$SVR/config/$1" && root_run cmp -s "$tmp/$1" "$SVR/config/$1"; then return 0; fi
  root_run install -m 0640 -o "$MONUSER" -g "$MONUSER" "$tmp/$1" "$SVR/config/$1"
  echo "wrote: $1"; n=$((n + 1))
  if [ "$1" = config.yaml ]; then cfg_changed=1; fi
}
want config.yaml
want storage.yaml

# 6. Start, or restart once after a changed config.yaml (a reload alone crashed it once; SPEC-monitor MON-FR-04).
if [ "$cfg_changed" = 1 ]; then
  root_run systemctl restart "$UNIT"; echo "done: restart $UNIT (config.yaml changed)"; n=$((n + 1))
elif ! systemctl is-active --quiet "$UNIT"; then
  root_run systemctl start "$UNIT"; echo "done: start $UNIT"; n=$((n + 1))
fi

# 7. ufw: 8080 from the LAN only. ufw itself is not enabled here. "ufw show added" lists the rule whether or not ufw is on.
if ! command -v ufw >/dev/null 2>&1; then
  root_run env DEBIAN_FRONTEND=noninteractive apt-get install -y -q ufw >/dev/null
  echo "done: install ufw"; n=$((n + 1))
fi
if ! root_run ufw show added 2>/dev/null | grep -Fq "allow from $LAN to any port $PORT proto tcp"; then
  root_run ufw allow from "$LAN" to any port "$PORT" proto tcp >/dev/null
  echo "done: allow $PORT/tcp from $LAN"; n=$((n + 1))
fi

# 8. /health must answer UP. On failure, the service's own journal lines are shown.
up=0
for _ in $(seq "$WAIT"); do
  if reply="$(curl -fsS "http://127.0.0.1:$PORT/health" 2>/dev/null)" && printf '%s' "$reply" | grep -Fq '"status":"UP"'; then
    up=1; break
  fi
  sleep 1
done
if [ "$up" -ne 1 ]; then
  root_run journalctl -u "$UNIT" -n 40 --no-pager >&2 || true
  echo "error: gatus /health on port $PORT did not answer UP within $WAIT seconds; the journal lines above say why" >&2
  exit 1
fi
echo "changes: $n"
