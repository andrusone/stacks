#!/usr/bin/env bash
# Usage: restore-monitor.sh [ARCHIVE]   (default: the latest archive in the NAS folder)
# Checks the .sha256 first; a bad archive changes nothing. Restores config.yaml, storage.yaml, data.db (owner monitor), starts gatus.
set -euo pipefail
DIR="${MONITOR_BACKUP_DIR:-/nas/cloud-backup/services/monitor}"
CFG=/svr/monitor/config; DATA=/svr/monitor/data
[ "$(id -u)" -ne 0 ] || { echo "error: run as your own user; this asks for sudo itself" >&2; exit 1; }
if [ -n "${1:-}" ]; then A="$1"; else A="$(ls "$DIR"/monitor-*.tar.gz 2>/dev/null | sort | tail -n1 || true)"; fi
[ -n "$A" ] && [ -f "$A" ] || { echo "error: no archive found (${A:-$DIR})" >&2; exit 1; }
[ -f "$A.sha256" ] || { echo "error: $A.sha256 is missing; nothing changed" >&2; exit 1; }
sum="$(cut -d' ' -f1 "$A.sha256")"; got="$(sha256sum "$A" | cut -d' ' -f1)"
[ "$sum" = "$got" ] || { echo "error: checksum mismatch for $A (expected $sum, got $got); nothing changed" >&2; exit 1; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
list="$(tar tzf "$A" | sort | tr '\n' ' ')"
[ "$list" = "config.yaml data.db storage.yaml " ] || { echo "error: unexpected archive content: $list; nothing changed" >&2; exit 1; }
tar -xzf "$A" -C "$tmp" --no-same-owner
sudo -v
sudo systemctl stop gatus.service
sudo rm -f "$DATA"/data.db "$DATA"/data.db-wal "$DATA"/data.db-shm
sudo install -d -o root -g monitor -m 0750 "$CFG"; sudo install -d -o monitor -g monitor -m 0750 "$DATA"
sudo install -o monitor -g monitor -m 0640 "$tmp/config.yaml" "$CFG/config.yaml"
sudo install -o monitor -g monitor -m 0640 "$tmp/storage.yaml" "$CFG/storage.yaml"
sudo install -o monitor -g monitor -m 0640 "$tmp/data.db" "$DATA/data.db"
sudo systemctl start gatus.service
for _ in $(seq 1 30); do curl -fsS http://127.0.0.1:8080/health 2>/dev/null | grep -q '"UP"' && { echo "restore-monitor: restored from $A; health UP"; exit 0; }; sleep 1; done
sudo journalctl -u gatus.service -n 30 --no-pager >&2; echo "error: restored but /health is not UP" >&2; exit 1
