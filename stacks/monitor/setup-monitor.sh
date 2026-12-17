#!/usr/bin/env bash
# MVP2 monitor setup (mvp1 install, then a test config proves it, then config.yaml from this folder): Gatus v5.38.0 from its checked source tarball, run as user monitor. Asks for nothing but sudo.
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
  want_g=root; [ "$o" = monitor ] || [ "$p" = "$CFG" ] && want_g=monitor
  if [ ! -d "$p" ] || [ "$(stat -c '%U:%G:%a' "$p")" != "$o:$want_g:${m#0}" ]; then
    sudo install -d -o "$o" -g "$want_g" -m "$m" "$p"
    note "done: folder $p"
  fi
done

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

# config: Gatus reads the whole config folder: storage.yaml (history) plus config.yaml (the targets).
cfgtmp="$(mktemp)"; unittmp="$(mktemp)"; stortmp="$(mktemp)"; testtmp="$(mktemp)"
trap 'rm -rf "${tmp:-}" "$cfgtmp" "$unittmp" "$stortmp" "$testtmp"' EXIT
REAL="$HERE/config.yaml"
[ -s "$REAL" ] || { echo "error: $REAL is missing or empty" >&2; exit 1; }
grep -q '^suites:\|^endpoints:' "$REAL" || { echo "error: $REAL has no endpoints or suites; nothing changed" >&2; exit 1; }
echo 'storage: {type: sqlite, path: /svr/monitor/data/data.db}' > "$stortmp"
# deterministic test config: three checks that only need this host, so they pass when the setup works
cat > "$testtmp" <<'CFG'
# MVP2 test config: deterministic checks of the setup itself (port, health, status API).
endpoints:
  - {name: test listener, group: setup-test, url: 'tcp://127.0.0.1:8080', interval: 5s, conditions: ['[CONNECTED] == true']}
  - {name: test health, group: setup-test, url: 'http://127.0.0.1:8080/health', interval: 5s, conditions: ['[STATUS] == 200', '[BODY].status == UP']}
  - {name: test status api, group: setup-test, url: 'http://127.0.0.1:8080/api/v1/endpoints/statuses', interval: 5s, conditions: ['[STATUS] == 200']}
CFG
cat > "$unittmp" <<'UNIT'
[Unit]
Description=Gatus status page (monitor stack)
After=network-online.target
Wants=network-online.target

[Service]
User=monitor
Environment=GATUS_CONFIG_PATH=/svr/monitor/config
ExecStart=/opt/monitor/current/gatus
Restart=on-failure
AmbientCapabilities=CAP_NET_RAW
CapabilityBoundingSet=CAP_NET_RAW
NoNewPrivileges=yes

[Install]
WantedBy=multi-user.target
UNIT
put() { # put SRC DST: install root:monitor 0640 when different; returns 0 if written
  sudo cmp -s "$1" "$2" 2>/dev/null && return 1
  sudo install -m 0640 -o root -g monitor "$1" "$2"; return 0
}
wait_health() {
  for _ in $(seq 1 30); do
    curl -fsS http://127.0.0.1:8080/health 2>/dev/null | grep -q '"UP"' && return 0; sleep 1
  done
  sudo journalctl -u gatus.service -n 30 --no-pager >&2; echo "error: /health did not answer UP" >&2; return 1
}
restart_unit() {
  if ! sudo systemctl restart gatus.service; then
    sudo journalctl -u gatus.service -n 30 --no-pager >&2; echo "error: gatus.service failed to start" >&2; exit 1
  fi
}
restart=0
if put "$stortmp" "$CFG/storage.yaml"; then note "done: write storage.yaml"; restart=1; fi
# the old mvp1 placeholder is the only other file the folder may hold
if sudo cmp -s "$REAL" "$CFG/config.yaml" 2>/dev/null; then real_in=1; else real_in=0; fi
if [ "$real_in" = 0 ]; then
  # prove the setup with the test config first, then install the real one
  put "$testtmp" "$CFG/config.yaml" || true; note "done: write test config.yaml"
  if sudo cmp -s "$unittmp" "$UNIT" 2>/dev/null; then :; else sudo install -m 0644 "$unittmp" "$UNIT"; sudo systemctl daemon-reload; note "done: write unit gatus.service"; fi
  systemctl is-enabled --quiet gatus.service 2>/dev/null || { sudo systemctl enable gatus.service >/dev/null 2>&1; note "done: enable gatus.service"; }
  systemctl is-failed --quiet gatus.service && sudo systemctl reset-failed gatus.service
  restart_unit; note "done: restart gatus.service (test config)"
  wait_health || exit 1
  okc=0
  for _ in $(seq 1 40); do
    st="$(curl -fsS http://127.0.0.1:8080/api/v1/endpoints/statuses 2>/dev/null || true)"
    n="$(echo "$st" | grep -o '"success":true' | wc -l)"; bad="$(echo "$st" | grep -c '"success":false' || true)"
    if [ "$n" -ge 3 ] && [ "$bad" = 0 ]; then okc=1; break; fi; sleep 1
  done
  if [ "$okc" != 1 ]; then
    echo "error: the test config checks did not all pass: $st" >&2; sudo journalctl -u gatus.service -n 30 --no-pager >&2; exit 1
  fi
  note "done: test config verified (3 checks pass)"
  put "$REAL" "$CFG/config.yaml" || true; note "done: write config.yaml (real targets)"
  restart=1
fi
if sudo cmp -s "$unittmp" "$UNIT" 2>/dev/null; then :; else sudo install -m 0644 "$unittmp" "$UNIT"; sudo systemctl daemon-reload; note "done: write unit gatus.service"; restart=1; fi
systemctl is-enabled --quiet gatus.service 2>/dev/null || { sudo systemctl enable gatus.service >/dev/null 2>&1; note "done: enable gatus.service"; }
# a failed unit is reset so a rerun recovers
systemctl is-failed --quiet gatus.service && sudo systemctl reset-failed gatus.service
if [ "$restart" = 1 ] || ! systemctl is-active --quiet gatus.service; then
  restart_unit; note "done: restart gatus.service"
fi
wait_health || exit 1
# backup: root job (reads the monitor files, writes the NAS); gatus itself never gets NAS access
BK=/opt/monitor/backup-monitor.sh; BSVC=/etc/systemd/system/monitor-backup.service; BTMR=/etc/systemd/system/monitor-backup.timer
if ! command -v sqlite3 >/dev/null 2>&1; then sudo apt-get install -y sqlite3 >/dev/null; note "done: package sqlite3"; fi
if ! sudo cmp -s "$HERE/backup-monitor.sh" "$BK" 2>/dev/null; then sudo install -m 0755 -o root -g root "$HERE/backup-monitor.sh" "$BK"; note "done: install $BK"; fi
if [ -d /nas/cloud-backup ] && [ ! -d /nas/cloud-backup/services/monitor ]; then sudo install -d -m 0775 /nas/cloud-backup/services/monitor; note "done: folder /nas/cloud-backup/services/monitor"; fi
cat > "$unittmp" <<'UNIT'
[Unit]
Description=Back up the monitor stack to the NAS
RequiresMountsFor=/nas/cloud-backup

[Service]
Type=oneshot
ExecStart=/opt/monitor/backup-monitor.sh
UNIT
cat > "$stortmp" <<'UNIT'
[Unit]
Description=Daily backup of the monitor stack

[Timer]
OnCalendar=*-*-* 03:30:00 UTC
Persistent=true

[Install]
WantedBy=timers.target
UNIT
bchg=0
sudo cmp -s "$unittmp" "$BSVC" 2>/dev/null || { sudo install -m 0644 "$unittmp" "$BSVC"; bchg=1; note "done: write monitor-backup.service"; }
sudo cmp -s "$stortmp" "$BTMR" 2>/dev/null || { sudo install -m 0644 "$stortmp" "$BTMR"; bchg=1; note "done: write monitor-backup.timer"; }
[ "$bchg" = 0 ] || sudo systemctl daemon-reload
systemctl is-enabled --quiet monitor-backup.timer 2>/dev/null || { sudo systemctl enable --now monitor-backup.timer >/dev/null 2>&1; note "done: enable monitor-backup.timer"; }
systemctl is-active --quiet monitor-backup.timer || sudo systemctl start monitor-backup.timer
echo "changes: $changes"
