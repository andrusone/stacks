#!/usr/bin/env bash
# Backup of the monitor stack: config.yaml, storage.yaml, data.db -> monitor-<UTC>.tar.gz + .sha256 in the NAS folder.
# Run by monitor-backup.service as root (installed to /opt/monitor/backup-monitor.sh). Never touches an existing archive.
set -euo pipefail
SRC=/svr/monitor
DEST="${MONITOR_BACKUP_DIR:-/nas/cloud-backup/services/monitor}"
fail() { echo "backup-monitor: FAILED: $*" >&2; exit 1; }
[ -d "$DEST" ] || fail "backup folder $DEST does not exist (is the NAS mounted?)"
# root ignores mode bits, so check them: no write bit anywhere means the folder was made read-only on purpose
[ $(( 0$(stat -c %a "$DEST") & 0222 )) -ne 0 ] || fail "backup folder $DEST is not writable (mode $(stat -c %a "$DEST"))"
[ -w "$DEST" ] || fail "backup folder $DEST is not writable"
# check the inputs first, so a missing file gets a clear message instead of a bare cp/sqlite3 error
for f in "$SRC/config/config.yaml" "$SRC/config/storage.yaml" "$SRC/data/data.db"; do
  [ -f "$f" ] || fail "missing $f (is monitor installed and set up?)"
done
# names have one-second resolution: if this second is already taken, wait for the next one (never overwrite)
name="monitor-$(date -u +%Y%m%dT%H%M%SZ)"
while [ -e "$DEST/$name.tar.gz" ] || [ -e "$DEST/$name.tar.gz.sha256" ]; do
  sleep 1
  name="monitor-$(date -u +%Y%m%dT%H%M%SZ)"
done
stage="$(mktemp -d /var/tmp/monitor-backup.XXXXXX)"
trap 'rm -rf "$stage"; rm -f "$DEST/.$name.tar.gz.part" "$DEST/.$name.sha256.part"' EXIT
cp "$SRC/config/config.yaml" "$SRC/config/storage.yaml" "$stage/"
# consistent copy of the live sqlite file
sqlite3 "$SRC/data/data.db" ".backup '$stage/data.db'" || fail "could not snapshot data.db"
tar -C "$stage" --owner=0 --group=0 -czf "$DEST/.$name.tar.gz.part" config.yaml storage.yaml data.db || fail "could not write the archive in $DEST"
gzip -t "$DEST/.$name.tar.gz.part" || fail "archive failed its integrity test"
(cd "$DEST" && sha256sum "./.$name.tar.gz.part" | sed "s#  .*#  $name.tar.gz#" > ".$name.sha256.part") || fail "could not write the checksum"
# publish: checksum first, then the archive; if the second step fails the checksum is removed again by the trap
mv "$DEST/.$name.sha256.part" "$DEST/$name.tar.gz.sha256"
if ! mv "$DEST/.$name.tar.gz.part" "$DEST/$name.tar.gz"; then rm -f "$DEST/$name.tar.gz.sha256"; fail "could not publish the archive"; fi
(cd "$DEST" && sha256sum -c "$name.tar.gz.sha256") || fail "published archive does not match its checksum"
echo "backup-monitor: wrote $DEST/$name.tar.gz"
