#!/usr/bin/env bash
# MON-FR-08 to MON-FR-11 (OC21 MVP 3, ST584, ST585): one monitor backup run.
# Usage: backup.sh [DATA_DIR [TARGET_DIR]]. DATA_DIR defaults to /svr/monitor, TARGET_DIR to
# /nas/cloud-backup/services/monitor. DATA_DIR holds config/config.yaml, config/storage.yaml and data/data.db.
# The database is copied with sqlite3 .backup (never cp of the live file). The archive is written as
# .<name>.part and renamed only when whole; its .sha256 is written the same way and renamed last.
# A name that already exists is never overwritten: the run prints one "blocked:" line and stops.
# Prints one "done:" line with the archive path.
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
final="$target/$name"
sidecar="$final.sha256"
part="$target/.$name.part"
sidecar_part="$target/.$name.sha256.part"
stage=""
cleanup() {
  rm -f -- "$part" "$sidecar_part"
  if [ -n "$stage" ]; then rm -rf -- "$stage"; fi
}
trap cleanup EXIT

if [ -e "$final" ] || [ -e "$sidecar" ]; then
  echo "blocked: $final already exists; not overwritten"
  exit 1
fi

stage="$(mktemp -d)"
cp -- "$cfg" "$stage/config.yaml"
cp -- "$storage" "$stage/storage.yaml"
sqlite3 "$db" ".backup '$stage/data.db'"
tar -C "$stage" -czf "$part" config.yaml storage.yaml data.db
printf '%s  %s\n' "$(sha256sum "$part" | cut -d' ' -f1)" "$name" > "$sidecar_part"
mv -- "$part" "$final"
mv -- "$sidecar_part" "$sidecar"

echo "done: $final"
