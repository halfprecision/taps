# Backups, Verification and Restore

Taps keeps everything except attachments in one SQLite database (`TAPS_DB_PATH`,
default `./data/taps.sqlite`). The server can create a consistent hot snapshot
while it is running, through the admin HTTP API or the CLI. Restore is
CLI-only and should be done with the server stopped.

## Security and what is in a backup

> **Warning:** a backup file contains the full chat history, every message and
> page, long-term memory, and credentials stored in the database in plaintext
> (including managed provider API keys and MCP connector headers or environment
> values). Treat backup files as secrets. They are written with mode `0600`;
> keep them on a private volume, restrict access to the backup directory, and
> encrypt any copy stored off-host or in remote storage.

The SQLite database does **not** contain attachment files. Also back up the
attachments directory, which is `<data-dir>/attachments`, where `<data-dir>` is
`TAPS_DATA_DIR` if set and otherwise the directory holding the database file.
Keep the directory mode private (`0700`/`0600`) and encrypt off-host copies the
same way.

Backups are full snapshots. They are checked with SQLite `integrity_check` and
`foreign_key_check` when created and again when verified. A backup records the
schema version so a file from a newer server is refused instead of being
opened or restored by an older one.

## HTTP Admin API

Both routes are read-only with respect to configuration and data, so they also
work when `TAPS_CONFIG_READONLY=1`. Both return `Cache-Control: no-store`. If
`TAPS_ADMIN_TOKEN` is set, requests need either
`Authorization: Bearer <token>` or `X-Taps-Admin-Token: <token>`; otherwise
they return `401` with `WWW-Authenticate: Bearer`. When no admin token is
configured, the routes are open like the other local admin routes. Restore is
not exposed over HTTP.

### Status

`GET /v1/admin/backup/status` returns schema version, database and WAL file
sizes, the integrity result, and exact row counts. It never returns message
text, page content, memory bodies, tokens or API keys.

```sh
curl -H "Authorization: Bearer $TAPS_ADMIN_TOKEN" \
  http://127.0.0.1:8787/v1/admin/backup/status
```

Example response:

```json
{
  "schemaVersion": 13,
  "dbSizeBytes": 409600,
  "walSizeBytes": 12288,
  "integrityOk": true,
  "tables": {
    "chats": 12,
    "messages": 345,
    "pages": 4,
    "tasks": 8,
    "memory": 56,
    "providers": 2
  }
}
```

### Create a backup

`POST /v1/admin/backup` creates a hot snapshot and streams it back as a single
SQLite file. The snapshot is verified before it is sent, then the temporary
working directory is removed on completion, cancellation or error.

```sh
curl -X POST \
  -H "Authorization: Bearer $TAPS_ADMIN_TOKEN" \
  -D backup.headers \
  -o taps-backup.sqlite \
  http://127.0.0.1:8787/v1/admin/backup
```

Response headers include:

- `Content-Type: application/vnd.sqlite3`
- `Content-Disposition: attachment; filename="taps-backup-<timestamp>.sqlite"`
- `Content-Length: <bytes>`
- `Cache-Control: no-store`
- `X-Taps-Schema-Version: <schema version>`
- `X-Taps-Backup-SHA256: <lowercase hex SHA-256>`

Check the downloaded file's SHA-256 against `X-Taps-Backup-SHA256` and verify
the SQLite file before trusting or restoring it:

```sh
grep -i '^x-taps-backup-sha256:' backup.headers
sha256sum taps-backup.sqlite
```

The header value and `sha256sum` output must match. Then run the verifier (or
simply restore with `restore`, which verifies before touching the target).

## CLI

Run these from the `server/` directory. The CLI reads `TAPS_DB_PATH` through the
normal configuration (`loadConfig()`); set it to point at the database you mean
to back up or restore. The scripts accept an optional leading `--`.

```sh
bun run backup -- <output-path> [--overwrite]
bun run backup:verify -- <backup-path>
bun run restore -- <backup-path> [--force]
```

- `backup` uses a hot snapshot (`VACUUM INTO`) and verifies it. It refuses an
  in-memory database and a missing source database without creating a file. An
  existing output is refused unless `--overwrite` is given; `--overwrite` also
  refuses the live database and its `-wal`, `-shm` or `-journal` sidecars, or a
  destination with a non-empty `-wal` or `-journal`. Temporary files live in a
  private `0700` directory and are published with mode `0600`. It prints the
  path, schema version, size in bytes and SHA-256.
- `backup:verify` opens the file read-only and checks the SQLite header,
  `integrity_check`, `foreign_key_check`, required tables and schema version.
  A file with a non-empty `-wal` or `-journal` beside it is refused as not
  self-contained. It prints `OK`, path, schema version, size, SHA-256,
  integrity, foreign key count and table count. It exits non-zero for missing,
  invalid, corrupt, incomplete or too-new files.
- `restore` verifies the backup first, then creates a timestamped pre-restore
  safety backup of the existing target (`<target>.pre-restore-<timestamp>.sqlite`,
  mode `0600`) when the target exists. It stages and checksums a copy in a
  private `0700` directory beside the target, then replaces the target in one
  `rename`. Stale `-wal` / `-shm` / `-journal` sidecars move aside and are
  rolled back with the target if any step fails. If the old database cannot be
  read, the safety backup is a raw copy of the main file with `-wal` /
  `-journal` files beside it; keep those files together, or turn the set into
  one file with `TAPS_DB_PATH=<file> bun run backup -- <new-file>` before
  restoring. It prints the restored target path, schema version, SHA-256 and
  safety backup path.
- Before replacing an existing database, `restore` checks that no other
  connection holds a lock on it. If the database is busy or locked it exits with
  `database_locked` and tells you to stop the Taps server before restoring.
  `--force` skips the lock check and should only be used when you are certain no
  writer is active. It is useful for disaster recovery from a corrupt or
  otherwise unreadable target.

Example:

```sh
export TAPS_DB_PATH=/srv/taps/data/taps.sqlite
cd /srv/taps/server
bun run backup -- /srv/taps/backups/taps.sqlite
bun run backup:verify -- /srv/taps/backups/taps.sqlite
```

## Automated backup cron example

Use unique timestamped files, verify each backup, compare its SHA-256 and keep a
bounded retention window. A small wrapper script for cron:

```sh
#!/bin/sh
set -eu
APP_DIR=/srv/taps/server
BACKUP_DIR=/srv/taps/backups
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
FILE="$BACKUP_DIR/taps-$STAMP.sqlite"
export TAPS_DB_PATH=/srv/taps/data/taps.sqlite

umask 077
mkdir -p "$BACKUP_DIR"
cd "$APP_DIR"

OUTPUT=$(bun run backup -- "$FILE")
EXPECTED=$(printf '%s\n' "$OUTPUT" | awk '/^SHA-256: / { print $2 }')
ACTUAL=$(sha256sum "$FILE" | awk '{ print $1 }')
[ -n "$EXPECTED" ] && [ "$EXPECTED" = "$ACTUAL" ] || {
  echo "backup checksum mismatch" >&2
  rm -f "$FILE"
  exit 1
}
bun run backup:verify -- "$FILE"

# Keep 14 days of verified backups. Adjust to your retention policy.
find "$BACKUP_DIR" -type f -name 'taps-*.sqlite' -mtime +14 -delete
```

A daily crontab entry:

```cron
0 3 * * * /srv/taps/backup-cron.sh >>/srv/taps/backup.log 2>&1
```

Copy attachments separately (`<data-dir>/attachments`) and encrypt off-host
copies of both the database snapshots and attachments.

## Safe restore procedure

1. **Stop the Taps server** so no process is writing to the database. Make sure
   no other tool has the file open.
2. **Verify the chosen backup** before touching the database:
   ```sh
   bun run backup:verify -- /srv/taps/backups/taps-20261227T030000Z.sqlite
   ```
   Do not restore a file that fails verification or reports an unsupported
   schema version.
3. **Restore with the server stopped**, as the same system user the server runs
   as. The restored file is `0600` and owned by whoever runs the command, so a
   restore run as `root` leaves a file that a server under another user cannot
   open:
   ```sh
   export TAPS_DB_PATH=/srv/taps/data/taps.sqlite
   bun run restore -- /srv/taps/backups/taps-20261227T030000Z.sqlite
   ```
   Keep the printed pre-restore safety backup until you have confirmed the
   restored data is good. If restore reports `database_locked`, stop the
   process still using the database; use `--force` only as a last resort for
   disaster recovery when no writer is active.
4. **Restore attachments** from your copy into `<data-dir>/attachments` if
   needed.
5. **Start the Taps server** normally.
6. **Check status** through `GET /v1/admin/backup/status` (or the health check
   and a quick chat/memory lookup). Confirm `schemaVersion`, `integrityOk` and
   the table counts look right, and keep the pre-restore safety backup until
   you are satisfied.
