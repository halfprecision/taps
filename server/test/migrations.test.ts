import { describe, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { openDatabase, schemaVersion } from "../src/db/database.ts";
import { migrate } from "../src/db/migrations.ts";

function migrationRows(db: Database): number[] {
  return db
    .query<{ version: number }, []>("SELECT version FROM schema_migrations ORDER BY version ASC")
    .all()
    .map((row) => row.version);
}

function tableExists(db: Database, name: string): boolean {
  return (
    db.query<{ name: string }, [string]>("SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?").get(name) !==
    null
  );
}

describe("migrate", () => {
  test("a fresh database ends with exactly one row for the schema version", () => {
    const db = openDatabase(":memory:");
    expect(schemaVersion(db)).toBe(2);
    expect(migrationRows(db)).toEqual([2]);
    expect(tableExists(db, "bots")).toBe(true);
    db.close();
  });

  test("a hand-made version 1 file upgrades and keeps rows 1 and 2", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true });
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      hand.run("INSERT INTO schema_migrations (version) VALUES (1)");
      hand.close();

      const db = openDatabase(path);
      expect(schemaVersion(db)).toBe(2);
      expect(migrationRows(db)).toEqual([1, 2]);
      expect(tableExists(db, "bots")).toBe(true);
      db.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("reopening a migrated file is a no-op", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const first = openDatabase(path);
      first.close();
      const second = openDatabase(path);
      expect(migrationRows(second)).toEqual([2]);
      second.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("a file with a newer version is refused", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true });
      hand.run("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL DEFAULT '')");
      hand.run("INSERT INTO schema_migrations (version) VALUES (99)");
      hand.close();

      expect(() => openDatabase(path)).toThrow(/99.*newer|newer.*99/);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("a failing migration leaves nothing behind", () => {
    const db = new Database(":memory:", { create: true, strict: true });
    expect(() =>
      migrate(db, [
        {
          version: 1,
          up: (d) => {
            d.run("CREATE TABLE marker (id INTEGER)");
          },
        },
        {
          version: 2,
          up: () => {
            throw new Error("boom");
          },
        },
      ]),
    ).toThrow("boom");
    expect(tableExists(db, "marker")).toBe(false);
    expect(tableExists(db, "schema_migrations")).toBe(false);
    db.close();
  });
});
