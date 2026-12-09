#!/usr/bin/env bash
# MON-FR-08 to MON-FR-11 (OC21 MVP 3, ST584): one monitor backup run.
# Usage: backup.sh [DATA_DIR [TARGET_DIR]]. DATA_DIR defaults to /svr/monitor, TARGET_DIR to
# /nas/cloud-backup/services/monitor. DATA_DIR holds config/config.yaml, config/storage.yaml and data/data.db.
# The database is copied with sqlite3 .backup (never cp of the live file), then the archive
# monitor-<UTC>.tar.gz holds exactly config.yaml, storage.yaml and data.db, with its .sha256 beside it.
# Prints one "done:" line with the archive path. Rough on purpose (ST584): no .part, no trap, no retention.
set -euo pipefail

data="${1:-/svr/monitor}"
target="${2:-/nas/cloud-backup/services/monitor}"
db="$data/data/data.db"
cfg="$data/config/config.yaml"
storage="$data/config/storage.yaml"

command -v sqlite3 > /dev/null || { echo "monitor-backup: sqlite3 is not installed" >&2; exit 1; }
for f in "$db" "$cfg" "$storage"; do
  [ -f "$f" ] || { echo "monitor-backup: missing $f" >&2; exit 1; }
done
[ -d "$target" ] || { echo "monitor-backup: target folder $target is missing" >&2; exit 1; }

stamp="$(date -u +%Y%m%dT%H%M%SZ)"
name="monitor-$stamp.tar.gz"
stage="$(mktemp -d)"

cp -- "$cfg" "$stage/config.yaml"
cp -- "$storage" "$stage/storage.yaml"
sqlite3 "$db" ".backup '$stage/data.db'"
tar -C "$stage" -czf "$target/$name" config.yaml storage.yaml data.db
(cd "$target" && sha256sum "$name" > "$name.sha256")
rm -rf -- "$stage"

echo "done: $target/$name"
