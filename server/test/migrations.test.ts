import { describe, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { openDatabase, schemaVersion } from "../src/db/database.ts";
import { MIGRATIONS, migrate } from "../src/db/migrations.ts";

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
    expect(schemaVersion(db)).toBe(4);
    expect(migrationRows(db)).toEqual([4]);
    expect(tableExists(db, "bots")).toBe(true);
    db.close();
  });

  test("a hand-made version 1 file upgrades and keeps rows 1 and 3", () => {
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
      expect(schemaVersion(db)).toBe(4);
      expect(migrationRows(db)).toEqual([1, 4]);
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
      expect(migrationRows(second)).toEqual([4]);
      second.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("a version 2 file upgrades with path notes, searchable rows, working triggers and a valid index", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true, strict: true });
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      for (const migration of MIGRATIONS.slice(0, 2)) migration.up(hand);
      hand.run("INSERT INTO schema_migrations (version) VALUES (2)");
      hand.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot_old", "Legacy", "", "mock", "m", "2024-01-01T00:00:00.000Z", "2024-01-01T00:00:00.000Z"],
      );
      hand.run(
        "INSERT INTO memory_nodes (id, bot_id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
        [
          "mem_old",
          "bot_old",
          "kept title",
          "kept body words",
          "2024-01-02T03:04:05.000Z",
          "2024-01-03T04:05:06.000Z",
        ],
      );
      hand.close();

      const db = openDatabase(path);
      const row = db
        .query<
          {
            id: string;
            bot_id: string | null;
            path: string;
            title: string;
            body: string;
            created_at: string;
            updated_at: string;
          },
          []
        >("SELECT id, bot_id, path, title, body, created_at, updated_at FROM memory_nodes")
        .get();
      expect(row).toEqual({
        id: "mem_old",
        bot_id: "bot_old",
        path: "notes",
        title: "kept title",
        body: "kept body words",
        created_at: "2024-01-02T03:04:05.000Z",
        updated_at: "2024-01-03T04:05:06.000Z",
      });
      const ids = (query: string): string[] =>
        db
          .query<{ id: string }, [string]>(
            "SELECT n.id FROM memory_nodes_fts JOIN memory_nodes n ON n.num = memory_nodes_fts.rowid WHERE memory_nodes_fts MATCH ?",
          )
          .all(query)
          .map((found) => found.id);
      expect(ids('"title"')).toEqual(["mem_old"]);
      expect(ids('"body"')).toEqual(["mem_old"]);
      expect(ids('"notes"')).toEqual(["mem_old"]);

      db.run("UPDATE memory_nodes SET title = ?, body = ?, path = ? WHERE id = ?", [
        "changed title",
        "changed body words",
        "world/city",
        "mem_old",
      ]);
      expect(ids("kept")).toEqual([]);
      expect(ids("changed")).toEqual(["mem_old"]);
      expect(ids('"city"')).toEqual(["mem_old"]);

      db.run(
        "INSERT INTO memory_nodes (id, bot_id, path, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["mem_new", null, "rules", "fresh rule", "fresh words", "2024-02-01T00:00:00.000Z", "2024-02-01T00:00:00.000Z"],
      );
      expect(ids('"fresh"')).toEqual(["mem_new"]);
      db.run("DELETE FROM memory_nodes WHERE id = ?", ["mem_new"]);
      expect(ids('"fresh"')).toEqual([]);
      expect(() => db.run("INSERT INTO memory_nodes_fts (memory_nodes_fts) VALUES ('integrity-check')")).not.toThrow();
      db.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("a version 3 file upgrades and gets the managed providers table", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true, strict: true });
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      for (const migration of MIGRATIONS.slice(0, 3)) migration.up(hand);
      hand.run("INSERT INTO schema_migrations (version) VALUES (3)");
      hand.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot_old", "Legacy", "", "mock", "m", "2024-01-01T00:00:00.000Z", "2024-01-01T00:00:00.000Z"],
      );
      hand.close();

      const db = openDatabase(path);
      expect(schemaVersion(db)).toBe(4);
      expect(migrationRows(db)).toEqual([3, 4]);
      expect(tableExists(db, "managed_providers")).toBe(true);
      expect(db.query<{ id: string }, []>("SELECT id FROM bots").all()).toEqual([{ id: "bot_old" }]);
      db.run(
        "INSERT INTO managed_providers (id, kind, name, base_url, api_key, default_model, enabled, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        ["managed", "chat-completions", "Managed", "https://example.com/v1", "key", "model", 1, "t", "t"],
      );
      expect(() =>
        db.run(
          "INSERT INTO managed_providers (id, kind, name, base_url, api_key, default_model, enabled, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
          ["bad-cli", "codex-cli", "Bad", null, "key", null, 1, "t", "t"],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          "INSERT INTO managed_providers (id, kind, name, base_url, api_key, default_model, enabled, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
          ["bad-chat", "chat-completions", "Bad", null, null, null, 1, "t", "t"],
        ),
      ).toThrow();
      db.close();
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
