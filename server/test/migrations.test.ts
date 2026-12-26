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
    expect(schemaVersion(db)).toBe(5);
    expect(migrationRows(db)).toEqual([5]);
    expect(tableExists(db, "bots")).toBe(true);
    db.close();
  });

  test("a hand-made version 1 file upgrades and keeps rows 1 and 5", () => {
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
      expect(schemaVersion(db)).toBe(5);
      expect(migrationRows(db)).toEqual([1, 5]);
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
      expect(migrationRows(second)).toEqual([5]);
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

  test("a version 3 file upgrades without changing rows, with task constraints and triggers", () => {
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
        ["bot_old", "Legacy", "Be kind.", "mock", "m", "2024-01-01T00:00:00.000Z", "2024-01-01T00:00:00.000Z"],
      );
      hand.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat_old", "bot_old", "Old chat", "2024-01-02T00:00:00.000Z", "2024-01-02T00:00:00.000Z"],
      );
      hand.run(
        "INSERT INTO turns (id, chat_id, status, provider, model, started_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        [
          "turn_old",
          "chat_old",
          "completed",
          "mock",
          "m",
          "2024-01-03T00:00:00.000Z",
          "2024-01-03T00:00:05.000Z",
        ],
      );
      hand.run(
        `INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        [
          "msg_old",
          "chat_old",
          "turn_old",
          1,
          "user",
          "visible",
          "complete",
          "2024-01-03T00:00:00.000Z",
          "2024-01-03T00:00:00.000Z",
        ],
      );
      hand.run(
        "INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)",
        ["msg_old", 0, "text", '{"text":"hello"}'],
      );
      hand.run(
        "INSERT INTO memory_nodes (id, bot_id, path, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        [
          "mem_old",
          "bot_old",
          "rules",
          "Old rule",
          "Keep this.",
          "2024-01-04T00:00:00.000Z",
          "2024-01-04T00:00:00.000Z",
        ],
      );
      hand.close();

      const db = openDatabase(path);
      expect(schemaVersion(db)).toBe(5);
      expect(tableExists(db, "tasks")).toBe(true);
      expect(tableExists(db, "task_events")).toBe(true);
      expect(db.query("SELECT * FROM bots").all()).toEqual([
        {
          id: "bot_old",
          name: "Legacy",
          instructions: "Be kind.",
          provider: "mock",
          model: "m",
          created_at: "2024-01-01T00:00:00.000Z",
          updated_at: "2024-01-01T00:00:00.000Z",
        },
      ]);
      expect(db.query("SELECT * FROM chats").all()).toEqual([
        {
          id: "chat_old",
          bot_id: "bot_old",
          title: "Old chat",
          created_at: "2024-01-02T00:00:00.000Z",
          updated_at: "2024-01-02T00:00:00.000Z",
        },
      ]);
      expect(db.query("SELECT * FROM turns").all()).toEqual([
        {
          id: "turn_old",
          chat_id: "chat_old",
          status: "completed",
          provider: "mock",
          model: "m",
          error_code: null,
          error_message: null,
          started_at: "2024-01-03T00:00:00.000Z",
          finished_at: "2024-01-03T00:00:05.000Z",
        },
      ]);
      expect(db.query("SELECT * FROM messages").all()).toEqual([
        {
          id: "msg_old",
          chat_id: "chat_old",
          turn_id: "turn_old",
          seq: 1,
          role: "user",
          visibility: "visible",
          status: "complete",
          created_at: "2024-01-03T00:00:00.000Z",
          completed_at: "2024-01-03T00:00:00.000Z",
        },
      ]);
      expect(db.query("SELECT * FROM message_blocks").all()).toEqual([
        { message_id: "msg_old", position: 0, type: "text", data: '{"text":"hello"}' },
      ]);
      expect(
        db.query("SELECT id, bot_id, path, title, body, created_at, updated_at FROM memory_nodes").all(),
      ).toEqual([
        {
          id: "mem_old",
          bot_id: "bot_old",
          path: "rules",
          title: "Old rule",
          body: "Keep this.",
          created_at: "2024-01-04T00:00:00.000Z",
          updated_at: "2024-01-04T00:00:00.000Z",
        },
      ]);

      const now = "2024-02-01T00:00:00.000Z";
      db.run(
        `INSERT INTO tasks (id, bot_id, chat_id, title, prompt, status, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
        ["task_old", "bot_old", "chat_old", "Task", "Do it.", "completed", now, now],
      );
      db.run("INSERT INTO task_events (task_id, type, message, created_at) VALUES (?, ?, ?, ?)", [
        "task_old",
        "completed",
        "Done.",
        now,
      ]);
      expect(() => db.run("UPDATE task_events SET message = 'changed' WHERE task_id = 'task_old'")).toThrow(
        /task_events is append-only/,
      );

      db.run("DELETE FROM chats WHERE id = ?", ["chat_old"]);
      const kept = db.query<{ chat_id: string | null }, []>("SELECT chat_id FROM tasks WHERE id = 'task_old'").get();
      expect(kept?.chat_id).toBeNull();

      db.run(
        `INSERT INTO tasks (id, bot_id, chat_id, title, prompt, status, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
        ["task_more", "bot_old", null, "Another", "Do more.", "queued", now, now],
      );
      db.run("INSERT INTO task_events (task_id, type, message, created_at) VALUES (?, ?, ?, ?)", [
        "task_more",
        "created",
        "",
        now,
      ]);
      db.run("DELETE FROM bots WHERE id = ?", ["bot_old"]);
      expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM tasks").get()?.n).toBe(0);
      expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM task_events").get()?.n).toBe(0);
      db.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("a version 4 file upgrades to 5, keeps its tasks and gets the managed providers table", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true, strict: true });
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      for (const migration of MIGRATIONS.slice(0, 4)) migration.up(hand);
      hand.run("INSERT INTO schema_migrations (version) VALUES (4)");
      hand.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot_old", "Legacy", "", "mock", "m", "2024-01-01T00:00:00.000Z", "2024-01-01T00:00:00.000Z"],
      );
      const now = "2024-02-01T00:00:00.000Z";
      hand.run(
        `INSERT INTO tasks (id, bot_id, chat_id, title, prompt, status, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
        ["task_old", "bot_old", null, "Task", "Do it.", "queued", now, now],
      );
      hand.run("INSERT INTO task_events (task_id, type, message, created_at) VALUES (?, ?, ?, ?)", [
        "task_old",
        "created",
        "Kept.",
        now,
      ]);
      const before = {
        bots: hand.query("SELECT * FROM bots").all(),
        tasks: hand.query("SELECT * FROM tasks").all(),
        events: hand.query("SELECT * FROM task_events").all(),
      };
      hand.close();

      const db = openDatabase(path);
      expect(schemaVersion(db)).toBe(5);
      expect(migrationRows(db)).toEqual([4, 5]);
      expect(tableExists(db, "managed_providers")).toBe(true);
      expect({
        bots: db.query("SELECT * FROM bots").all(),
        tasks: db.query("SELECT * FROM tasks").all(),
        events: db.query("SELECT * FROM task_events").all(),
      }).toEqual(before);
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
