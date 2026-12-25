import { Database } from "bun:sqlite";
import { mkdirSync } from "node:fs";
import { dirname } from "node:path";

export const SCHEMA_VERSION = 1;

/**
 * Opens (or creates) the SQLite database and brings the schema up to date.
 * Only bootstrap tables live here for now; the full schema arrives with the server features.
 */
export function openDatabase(path: string): Database {
  if (path !== ":memory:") mkdirSync(dirname(path), { recursive: true });
  const db = new Database(path, { create: true, strict: true });
  db.run("PRAGMA journal_mode = WAL");
  db.run("PRAGMA foreign_keys = ON");
  migrate(db);
  return db;
}

function migrate(db: Database): void {
  db.run(`CREATE TABLE IF NOT EXISTS schema_migrations (
    version INTEGER PRIMARY KEY,
    applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
  )`);
  const row = db.query<{ version: number | null }, []>("SELECT MAX(version) AS version FROM schema_migrations").get();
  const current = row?.version ?? 0;
  if (current >= SCHEMA_VERSION) return;

  db.transaction(() => {
    // Full-text search is required by memory recall later on, so check it is available now.
    db.run("CREATE VIRTUAL TABLE IF NOT EXISTS search_bootstrap USING fts5(content)");
    db.run("DROP TABLE search_bootstrap");
    db.run("INSERT INTO schema_migrations (version) VALUES (?)", [SCHEMA_VERSION]);
  })();
}

export function schemaVersion(db: Database): number {
  const row = db.query<{ version: number | null }, []>("SELECT MAX(version) AS version FROM schema_migrations").get();
  return row?.version ?? 0;
}
