#!/usr/bin/env bash
# MON-FR-08 to MON-FR-11 (OC21 MVP 3, ST584): stacks/monitor/tools/backup.sh on generated data (warden T1).
# A WAL database with 500 rows not yet checkpointed (wal_autocheckpoint=0) and a writer connection still open.
# Fails, never skips, when sqlite3 is not on PATH.
set -euo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }

command -v sqlite3 > /dev/null || fail "sqlite3 is not on PATH (the test does not skip)"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SCRIPT="$HERE/../stacks/monitor/tools/backup.sh"
[ -f "$SCRIPT" ] || fail "missing $SCRIPT"

T="$(mktemp -d)"
W=""
cleanup() {
  exec 3>&- 2> /dev/null || true
  [ -n "$W" ] && kill "$W" 2> /dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

D="$T/data"
mkdir -p "$D/config" "$D/data" "$D/target"
printf '%s\n' 'name: test-monitor' > "$D/config/config.yaml"
printf '%s\n' 'storage: {type: sqlite, path: /svr/monitor/data/data.db}' > "$D/config/storage.yaml"

# The writer: one connection, statements read from a FIFO, kept open until the test closes fd 3.
db="$D/data/data.db"
sqlite3 "$db" "PRAGMA journal_mode=WAL;" > /dev/null
mkfifo "$T/writer.fifo"
sqlite3 "$db" < "$T/writer.fifo" > "$T/writer.log" 2>&1 &
W=$!
exec 3> "$T/writer.fifo"
printf '%s\n' \
  "PRAGMA wal_autocheckpoint=0;" \
  "CREATE TABLE hist(id INTEGER PRIMARY KEY, v TEXT);" \
  "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x < 500) INSERT INTO hist(v) SELECT 'row' || x FROM c;" >&3

# Wait until the 500 rows are committed (a reader sees them; the writer stays open).
for _ in $(seq 1 100); do
  n="$(sqlite3 "$db" "SELECT count(*) FROM hist;" 2> /dev/null || echo 0)"
  [ "$n" = 500 ] && break
  sleep 0.1
done
[ "$n" = 500 ] || fail "the writer did not commit 500 rows (saw '$n'); see $T/writer.log"
[ -s "$db-wal" ] || fail "the rows are not in a WAL file: the test would prove nothing"

# Run the backup while the writer is open.
out="$T/out"
bash "$SCRIPT" "$D" "$D/target" > "$out" 2> "$T/err" || fail "backup.sh exited non-zero: $(cat "$T/err")"

# One done line, naming the archive in the target folder.
[ "$(grep -c '^done: ' "$out")" = 1 ] || fail "want exactly one done: line, got: $(cat "$out")"
grep -Eq "^done: $D/target/monitor-[0-9]{8}T[0-9]{6}Z\.tar\.gz$" "$out" || fail "done: line does not name a monitor-<UTC>.tar.gz in the target: $(cat "$out")"

shopt -s nullglob
archives=("$D"/target/monitor-*.tar.gz)
[ "${#archives[@]}" = 1 ] || fail "want exactly one archive, found ${#archives[@]}"
archive="${archives[0]}"
name="$(basename "$archive")"

# MB-3: the member list is exactly the three files.
[ "$(tar -tzf "$archive" | sort)" = "$(printf '%s\n' config.yaml data.db storage.yaml)" ] || fail "the archive members are not exactly config.yaml, storage.yaml, data.db: $(tar -tzf "$archive" | tr '\n' ' ')"

# MB-1: the copy in the archive is consistent and holds every row written before the run.
x="$T/extracted"
mkdir "$x"
tar -xzf "$archive" -C "$x"
[ "$(sqlite3 "$x/data.db" "PRAGMA integrity_check;")" = ok ] || fail "the copy in the archive fails PRAGMA integrity_check"
rows="$(sqlite3 "$x/data.db" "SELECT count(*) FROM hist;" 2> /dev/null || echo "no table")"
[ "$rows" = 500 ] || fail "the copy holds $rows rows, want 500 (rows still in the WAL were lost)"
cmp -s "$D/config/config.yaml" "$x/config.yaml" || fail "config.yaml in the archive differs from the source"
cmp -s "$D/config/storage.yaml" "$x/storage.yaml" || fail "storage.yaml in the archive differs from the source"

# MB-4: the sidecar exists beside the archive and passes sha256sum -c.
[ -f "$archive.sha256" ] || fail "no $name.sha256 beside the archive"
(cd "$D/target" && sha256sum -c "$name.sha256" > /dev/null) || fail "sha256sum -c does not pass on $name.sha256"

echo "PASS: monitor-backup (archive $name, 500 rows, members config.yaml storage.yaml data.db, sidecar ok)"
