import { describe, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { openDatabase, schemaVersion } from "../src/db/database.ts";
import { MIGRATIONS, migrate } from "../src/db/migrations.ts";
import { MemoryLearningService } from "../src/memory/learning.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { insertMessage } from "../src/store/messages.ts";
import { globalSearch } from "../src/store/search.ts";
import { MockDriver, textThenFinish } from "./support/mock-driver.ts";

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

const TASK_COLUMNS_BEFORE_V10 =
  "id, bot_id, chat_id, title, prompt, status, summary, result, error_code, error_message, created_at, updated_at, started_at, completed_at";
const MEMORY_COLUMNS_BEFORE_V11 =
  "num, id, bot_id, path, title, body, created_at, updated_at";
const PROVIDER_COLUMNS_BEFORE_V13 =
  "id, kind, name, base_url, api_key, default_model, enabled, created_at, updated_at";

describe("migrate", () => {
  test("a fresh database ends with exactly one row for the schema version", () => {
    const db = openDatabase(":memory:");
    expect(schemaVersion(db)).toBe(13);
    expect(migrationRows(db)).toEqual([13]);
    expect(tableExists(db, "bots")).toBe(true);
    db.close();
  });

  test("a hand-made version 1 file upgrades and keeps rows 1 and 9", () => {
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
      expect(schemaVersion(db)).toBe(13);
      expect(migrationRows(db)).toEqual([1, 13]);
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
      expect(migrationRows(second)).toEqual([13]);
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
      expect(schemaVersion(db)).toBe(13);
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

  test("a version 4 file upgrades, keeps its tasks and gets the managed providers table", () => {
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
        tasks: hand.query(`SELECT ${TASK_COLUMNS_BEFORE_V10} FROM tasks`).all(),
        events: hand.query("SELECT * FROM task_events").all(),
      };
      hand.close();

      const db = openDatabase(path);
      expect(schemaVersion(db)).toBe(13);
      expect(migrationRows(db)).toEqual([4, 13]);
      expect(tableExists(db, "managed_providers")).toBe(true);
      expect({
        bots: db.query("SELECT * FROM bots").all(),
        tasks: db.query(`SELECT ${TASK_COLUMNS_BEFORE_V10} FROM tasks`).all(),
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

  test("a version 6 file upgrades with every row unchanged and pages constraints and triggers", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true, strict: true });
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      for (const migration of MIGRATIONS.slice(0, 6)) migration.up(hand);
      hand.run("INSERT INTO schema_migrations (version) VALUES (6)");
      const at = "2025-01-01T00:00:00.000Z";
      hand.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot_old", "Legacy", "Be kind.", "mock", "m", at, at],
      );
      hand.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat_old", "bot_old", "Old chat", at, at],
      );
      hand.run(
        "INSERT INTO turns (id, chat_id, status, provider, model, started_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["turn_old", "chat_old", "completed", "mock", "m", at, at],
      );
      hand.run(
        `INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ["msg_old", "chat_old", "turn_old", 1, "user", "visible", "complete", at, at],
      );
      hand.run(
        "INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)",
        ["msg_old", 0, "text", '{"text":"hello"}'],
      );
      hand.run(
        "INSERT INTO memory_nodes (id, bot_id, path, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["mem_old", "bot_old", "rules", "Old rule", "Keep this.", at, at],
      );
      hand.run(
        `INSERT INTO tasks (id, bot_id, chat_id, title, prompt, status, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
        ["task_old", "bot_old", "chat_old", "Task", "Do it.", "completed", at, at],
      );
      hand.run("INSERT INTO task_events (task_id, type, message, created_at) VALUES (?, ?, ?, ?)", [
        "task_old",
        "completed",
        "Done.",
        at,
      ]);
      hand.run(
        "INSERT INTO managed_providers (id, kind, name, base_url, api_key, default_model, enabled, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        ["managed", "chat-completions", "Managed", "https://example.com/v1", "key", "model", 1, at, at],
      );
      hand.run(
        `INSERT INTO attachments (id, chat_id, message_id, filename, mime_type, size_bytes, sha256, storage_path, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ["att_old", "chat_old", "msg_old", "photo.png", "image/png", 3, "abc", "att_old", at],
      );
      hand.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
        "msg_old",
        1,
        "image",
        '{"attachmentId":"att_old","mimeType":"image/png","filename":"photo.png","sizeBytes":3}',
      ]);
      const tables = ["bots", "chats", "turns", "messages", "message_blocks", "memory_nodes", "task_events", "managed_providers", "attachments"];
      const columnsFor = (table: string): string =>
        table === "tasks"
          ? TASK_COLUMNS_BEFORE_V10
          : table === "memory_nodes"
            ? MEMORY_COLUMNS_BEFORE_V11
            : table === "managed_providers"
              ? PROVIDER_COLUMNS_BEFORE_V13
              : "*";
      const taskSnapshot = (db: Database) =>
        db.query(`SELECT ${TASK_COLUMNS_BEFORE_V10} FROM tasks ORDER BY rowid`).all();
      const before: Record<string, unknown[]> = Object.fromEntries(
        tables.map((table) => [table, hand.query(`SELECT ${columnsFor(table)} FROM ${table} ORDER BY rowid`).all()]),
      );
      before["tasks"] = taskSnapshot(hand);
      hand.close();

      const db = openDatabase(path);
      expect(schemaVersion(db)).toBe(13);
      expect(migrationRows(db)).toEqual([6, 13]);
      for (const table of tables) {
        expect(db.query(`SELECT ${columnsFor(table)} FROM ${table} ORDER BY rowid`).all(), table).toEqual(before[table] ?? []);
      }
      expect(taskSnapshot(db), "tasks").toEqual(before["tasks"] ?? []);

      const at2 = "2025-02-01T00:00:00.000Z";
      const insertPage = (id: string, chatId: string | null): void => {
        db.run(
          `INSERT INTO pages (id, bot_id, chat_id, title, summary, content_type, content, version, created_at, updated_at)
           VALUES (?, 'bot_old', ?, ?, '', 'markdown', 'body', 1, ?, ?)`,
          [id, chatId, id, at2, at2],
        );
        db.run(
          `INSERT INTO page_revisions (page_id, version, title, summary, content_type, content, author, created_at)
           VALUES (?, 1, ?, '', 'markdown', 'body', 'user', ?)`,
          [id, id, at2],
        );
      };
      insertPage("page_one", "chat_old");
      insertPage("page_two", "chat_old");

      expect(() =>
        db.run(
          `INSERT INTO pages (id, bot_id, chat_id, title, summary, content_type, content, version, created_at, updated_at)
           VALUES ('bad_type', 'bot_old', NULL, 'T', '', 'bogus', '', 1, ?, ?)`,
          [at2, at2],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          `INSERT INTO pages (id, bot_id, chat_id, title, summary, content_type, content, version, created_at, updated_at)
           VALUES ('bad_version', 'bot_old', NULL, 'T', '', 'markdown', '', 0, ?, ?)`,
          [at2, at2],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          `INSERT INTO page_revisions (page_id, version, title, summary, content_type, content, author, created_at)
           VALUES ('page_one', 9, 'T', '', 'bogus', '', 'user', ?)`,
          [at2],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          `INSERT INTO page_revisions (page_id, version, title, summary, content_type, content, author, created_at)
           VALUES ('page_one', 9, 'T', '', 'markdown', '', 'bogus', ?)`,
          [at2],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          `INSERT INTO page_revisions (page_id, version, title, summary, content_type, content, author, created_at)
           VALUES ('page_one', 0, 'T', '', 'markdown', '', 'user', ?)`,
          [at2],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          `INSERT INTO page_revisions (page_id, version, title, summary, content_type, content, author, created_at)
           VALUES ('page_one', 1, 'T', '', 'markdown', '', 'user', ?)`,
          [at2],
        ),
      ).toThrow();
      expect(() => db.run("UPDATE page_revisions SET title = 'changed' WHERE page_id = 'page_one'")).toThrow(
        /page_revisions is append-only/,
      );
      expect(() => db.run("DELETE FROM page_revisions WHERE page_id = 'page_one' AND version = 1")).toThrow(
        /page_revisions is append-only/,
      );

      db.run("DELETE FROM chats WHERE id = ?", ["chat_old"]);
      expect(db.query<{ chat_id: string | null }, []>("SELECT chat_id FROM pages WHERE id = 'page_one'").get()?.chat_id).toBeNull();
      expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM pages").get()?.n).toBe(2);

      db.run("DELETE FROM pages WHERE id = ?", ["page_two"]);
      expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM pages WHERE id = 'page_two'").get()?.n).toBe(0);
      expect(
        db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM page_revisions WHERE page_id = 'page_two'").get()?.n,
      ).toBe(0);
      expect(
        db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM page_revisions WHERE page_id = 'page_one'").get()?.n,
      ).toBe(1);

      db.run("DELETE FROM bots WHERE id = ?", ["bot_old"]);
      expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM pages").get()?.n).toBe(0);
      expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM page_revisions").get()?.n).toBe(0);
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

describe("migration version 6", () => {
  test.each([4, 5])("upgrades a version %d file: keeps tasks and providers, copies every old block row, adds image and file, keeps cascades and SET NULL", (from) => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true, strict: true });
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      for (const migration of MIGRATIONS.filter((item) => item.version <= from)) migration.up(hand);
      hand.run("INSERT INTO schema_migrations (version) VALUES (?)", [from]);

      const now = "2024-01-02T03:04:05.000Z";
      hand.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot1", "Bot", "Be brief.", "mock", "m", now, now],
      );
      hand.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat1", "bot1", "chat", now, now],
      );
      hand.run(
        "INSERT INTO turns (id, chat_id, status, provider, model, started_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["turn1", "chat1", "completed", "mock", "m", now, now],
      );
      hand.run(
        "INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        ["m1", "chat1", "turn1", 1, "user", "visible", "complete", now, now],
      );
      const oldBlocks: Array<[string, string]> = [
        ["text", JSON.stringify({ text: "hello" })],
        ["tool_call", JSON.stringify({ callId: "c1", name: "send_message", arguments: { text: "hi" } })],
        ["tool_result", JSON.stringify({ callId: "c1", name: "send_message", ok: true, output: "sent" })],
        ["status", JSON.stringify({ state: "working", text: "thinking" })],
        ["approval", JSON.stringify({ approvalId: "a1", title: "Allow?", state: "pending" })],
      ];
      oldBlocks.forEach(([type, data], position) => {
        hand.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
          "m1",
          position,
          type,
          data,
        ]);
      });
      hand.run(
        "INSERT INTO tasks (id, bot_id, chat_id, title, prompt, status, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        ["task1", "bot1", "chat1", "Task", "Do it.", "queued", now, now],
      );
      hand.run("INSERT INTO task_events (task_id, type, created_at) VALUES (?, ?, ?)", ["task1", "created", now]);
      if (from >= 5) {
        const insertProvider =
          "INSERT INTO managed_providers (id, kind, name, base_url, api_key, default_model, enabled, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)";
        hand.run(insertProvider, ["api", "chat-completions", "API", "https://example.com/v1", "placeholder", "m1", 1, now, now]);
        hand.run(insertProvider, ["cli", "codex-cli", "CLI", null, null, null, 0, now, now]);
      }
      const providersBefore =
        from >= 5 ? hand.query(`SELECT ${PROVIDER_COLUMNS_BEFORE_V13} FROM managed_providers ORDER BY id`).all() : [];
      expect(providersBefore).toHaveLength(from >= 5 ? 2 : 0);
      const tasksBefore = hand.query(`SELECT ${TASK_COLUMNS_BEFORE_V10} FROM tasks`).all();
      const eventsBefore = hand.query("SELECT * FROM task_events").all();
      hand.close();

      const db = openDatabase(path);
      expect(schemaVersion(db)).toBe(13);
      expect(migrationRows(db)).toEqual([from, 13]);
      expect(db.query(`SELECT ${PROVIDER_COLUMNS_BEFORE_V13} FROM managed_providers ORDER BY id`).all()).toEqual(
        providersBefore,
      );
      expect(db.query(`SELECT ${TASK_COLUMNS_BEFORE_V10} FROM tasks`).all()).toEqual(tasksBefore);
      expect(db.query("SELECT * FROM task_events").all()).toEqual(eventsBefore);
      const rows = db
        .query<{ message_id: string; position: number; type: string; data: string }, []>(
          "SELECT message_id, position, type, data FROM message_blocks ORDER BY position",
        )
        .all();
      expect(rows).toEqual(
        oldBlocks.map(([type, data], position) => ({
          message_id: "m1",
          position,
          type,
          data,
        })),
      );
      expect(
        db.query<{ id: string; name: string }, []>("SELECT id, name FROM bots").all(),
      ).toEqual([{ id: "bot1", name: "Bot" }]);
      expect(
        db.query<{ id: string; bot_id: string }, []>("SELECT id, bot_id FROM chats").all(),
      ).toEqual([{ id: "chat1", bot_id: "bot1" }]);
      expect(
        db.query<{ id: string; status: string }, []>("SELECT id, status FROM turns").all(),
      ).toEqual([{ id: "turn1", status: "completed" }]);
      expect(
        db.query<{ id: string; role: string; seq: number }, []>("SELECT id, role, seq FROM messages").all(),
      ).toEqual([{ id: "m1", role: "user", seq: 1 }]);

      const insertBlock = (messageId: string, position: number, type: string, data: string): void => {
        db.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
          messageId,
          position,
          type,
          data,
        ]);
      };
      const imageData = JSON.stringify({
        attachmentId: "a1",
        mimeType: "image/png",
        filename: "cat.png",
        sizeBytes: 12,
      });
      insertBlock("m1", 5, "image", imageData);
      insertBlock("m1", 6, "file", JSON.stringify({
        attachmentId: "a2",
        mimeType: "application/pdf",
        filename: "doc.pdf",
        sizeBytes: 20,
      }));
      expect(() => insertBlock("m1", 7, "bogus", "{}")).toThrow();
      expect(
        db
          .query<{ type: string }, []>("SELECT type FROM message_blocks WHERE message_id = 'm1' ORDER BY position")
          .all()
          .map((row) => row.type),
      ).toEqual(["text", "tool_call", "tool_result", "status", "approval", "image", "file"]);

      db.run(
        "INSERT INTO attachments (id, chat_id, message_id, filename, mime_type, size_bytes, sha256, storage_path, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        ["att1", "chat1", "m1", "cat.png", "image/png", 12, "aa", "file-name", now],
      );
      expect(db.query<{ ok: number }, []>("PRAGMA foreign_key_check").all()).toEqual([]);

      db.run("DELETE FROM messages WHERE id = 'm1'");
      expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM message_blocks").get()?.n).toBe(0);
      const afterMessageDelete = db
        .query<{ chat_id: string | null; message_id: string | null }, []>(
          "SELECT chat_id, message_id FROM attachments WHERE id = 'att1'",
        )
        .get();
      expect(afterMessageDelete).toEqual({ chat_id: "chat1", message_id: null });

      db.run("DELETE FROM chats WHERE id = 'chat1'");
      const afterChatDelete = db
        .query<{ id: string; chat_id: string | null; message_id: string | null }, []>(
          "SELECT id, chat_id, message_id FROM attachments WHERE id = 'att1'",
        )
        .get();
      expect(afterChatDelete).toEqual({ id: "att1", chat_id: null, message_id: null });
      expect(db.query<{ ok: number }, []>("PRAGMA foreign_key_check").all()).toEqual([]);
      db.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("migration version 8", () => {
  test("upgrades a version 7 file without changing rows, adds mcp_connectors and enforces its checks", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true, strict: true });
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      for (const migration of MIGRATIONS.filter((item) => item.version <= 7)) migration.up(hand);
      hand.run("INSERT INTO schema_migrations (version) VALUES (7)");

      const now = "2024-03-04T05:06:07.000Z";
      hand.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot_v7", "Bot", "Be kind.", "mock", "m", now, now],
      );
      hand.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat_v7", "bot_v7", "Old chat", now, now],
      );
      hand.run(
        "INSERT INTO turns (id, chat_id, status, provider, model, started_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["turn_v7", "chat_v7", "completed", "mock", "m", now, now],
      );
      hand.run(
        `INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ["msg_v7", "chat_v7", "turn_v7", 1, "assistant", "visible", "complete", now, now],
      );
      hand.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
        "msg_v7",
        0,
        "text",
        JSON.stringify({ text: "hello" }),
      ]);
      hand.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
        "msg_v7",
        1,
        "tool_call",
        JSON.stringify({ callId: "c1", name: "send_message", arguments: { text: "hi" } }),
      ]);
      hand.run(
        "INSERT INTO tasks (id, bot_id, chat_id, title, prompt, status, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        ["task_v7", "bot_v7", "chat_v7", "Task", "Do it.", "queued", now, now],
      );
      hand.run("INSERT INTO task_events (task_id, type, message, created_at) VALUES (?, ?, ?, ?)", [
        "task_v7",
        "created",
        "",
        now,
      ]);
      hand.run(
        "INSERT INTO managed_providers (id, kind, name, base_url, api_key, default_model, enabled, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        ["api_v7", "chat-completions", "API", "https://example.com/v1", "placeholder", "m", 1, now, now],
      );
      hand.run(
        "INSERT INTO attachments (id, chat_id, message_id, filename, mime_type, size_bytes, sha256, storage_path, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        ["att_v7", "chat_v7", "msg_v7", "notes.txt", "text/plain", 5, "abc", "storage-v7", now],
      );
      hand.run(
        `INSERT INTO pages (id, bot_id, chat_id, title, summary, content_type, content, version, created_at, updated_at)
         VALUES ('page_v7', 'bot_v7', 'chat_v7', 'Page', '', 'markdown', 'body', 1, ?, ?)`,
        [now, now],
      );
      hand.run(
        `INSERT INTO page_revisions (page_id, version, title, summary, content_type, content, author, created_at)
         VALUES ('page_v7', 1, 'Page', '', 'markdown', 'body', 'assistant', ?)`,
        [now],
      );
      const before = {
        bots: hand.query("SELECT * FROM bots").all(),
        chats: hand.query("SELECT * FROM chats").all(),
        turns: hand.query("SELECT * FROM turns").all(),
        messages: hand.query("SELECT * FROM messages").all(),
        blocks: hand.query("SELECT * FROM message_blocks ORDER BY position").all(),
        tasks: hand.query(`SELECT ${TASK_COLUMNS_BEFORE_V10} FROM tasks`).all(),
        taskEvents: hand.query("SELECT * FROM task_events").all(),
        providers: hand.query(`SELECT ${PROVIDER_COLUMNS_BEFORE_V13} FROM managed_providers`).all(),
        attachments: hand.query("SELECT * FROM attachments").all(),
        pages: hand.query("SELECT * FROM pages").all(),
        revisions: hand.query("SELECT * FROM page_revisions").all(),
      };
      hand.close();

      const db = openDatabase(path);
      expect(schemaVersion(db)).toBe(13);
      expect(migrationRows(db)).toEqual([7, 13]);
      expect(tableExists(db, "mcp_connectors")).toBe(true);
      expect({
        bots: db.query("SELECT * FROM bots").all(),
        chats: db.query("SELECT * FROM chats").all(),
        turns: db.query("SELECT * FROM turns").all(),
        messages: db.query("SELECT * FROM messages").all(),
        blocks: db.query("SELECT * FROM message_blocks ORDER BY position").all(),
        tasks: db.query(`SELECT ${TASK_COLUMNS_BEFORE_V10} FROM tasks`).all(),
        taskEvents: db.query("SELECT * FROM task_events").all(),
        providers: db.query(`SELECT ${PROVIDER_COLUMNS_BEFORE_V13} FROM managed_providers`).all(),
        attachments: db.query("SELECT * FROM attachments").all(),
        pages: db.query("SELECT * FROM pages").all(),
        revisions: db.query("SELECT * FROM page_revisions").all(),
      }).toEqual(before);

      const insert = (values: readonly (string | number | null)[]): void => {
        db.run(
          `INSERT INTO mcp_connectors
             (id, name, transport, url, headers_json, command, args_json, env_json, enabled, created_at, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          [...values],
        );
      };
      insert(["http_ok", "HTTP", "streamable-http", "https://example.com/mcp", "{}", null, null, null, 1, now, now]);
      insert(["stdio_ok", "Stdio", "stdio", null, null, "/bin/tool", "[]", "{}", 0, now, now]);
      expect(db.query("SELECT id FROM mcp_connectors ORDER BY id").all()).toEqual([{ id: "http_ok" }, { id: "stdio_ok" }]);

      const badRows: readonly (readonly (string | number | null)[])[] = [
        ["bad_transport", "Bad", "websocket", "https://example.com/mcp", "{}", null, null, null, 1, now, now],
        ["bad_json_headers", "Bad", "streamable-http", "https://example.com/mcp", "not json", null, null, null, 1, now, now],
        ["bad_type_headers", "Bad", "streamable-http", "https://example.com/mcp", "[]", null, null, null, 1, now, now],
        ["bad_json_args", "Bad", "stdio", null, null, "/bin/tool", "not json", "{}", 1, now, now],
        ["bad_type_args", "Bad", "stdio", null, null, "/bin/tool", "{}", "{}", 1, now, now],
        ["bad_json_env", "Bad", "stdio", null, null, "/bin/tool", "[]", "not json", 1, now, now],
        ["bad_type_env", "Bad", "stdio", null, null, "/bin/tool", "[]", "[]", 1, now, now],
        ["bad_enabled", "Bad", "streamable-http", "https://example.com/mcp", "{}", null, null, null, 2, now, now],
        ["http_no_url", "Bad", "streamable-http", null, "{}", null, null, null, 1, now, now],
        ["http_no_headers", "Bad", "streamable-http", "https://example.com/mcp", null, null, null, null, 1, now, now],
        ["http_with_command", "Bad", "streamable-http", "https://example.com/mcp", "{}", "/bin/tool", null, null, 1, now, now],
        ["stdio_no_command", "Bad", "stdio", null, null, null, "[]", "{}", 1, now, now],
        ["stdio_no_args", "Bad", "stdio", null, null, "/bin/tool", null, "{}", 1, now, now],
        ["stdio_no_env", "Bad", "stdio", null, null, "/bin/tool", "[]", null, 1, now, now],
        ["stdio_with_url", "Bad", "stdio", "https://example.com/mcp", null, "/bin/tool", "[]", "{}", 1, now, now],
        ["stdio_with_headers", "Bad", "stdio", null, "{}", "/bin/tool", "[]", "{}", 1, now, now],
      ];
      for (const row of badRows) {
        expect(() => insert(row), String(row[0])).toThrow();
      }
      db.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("migration version 9", () => {
  test("upgrades a version 8 file with every row unchanged and adds approvals and checkpoints", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true, strict: true });
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      for (const migration of MIGRATIONS.filter((item) => item.version <= 8)) migration.up(hand);
      hand.run("INSERT INTO schema_migrations (version) VALUES (8)");
      const now = "2024-05-06T07:08:09.000Z";
      hand.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot_v8", "Bot", "Be kind.", "mock", "m", now, now],
      );
      hand.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat_v8", "bot_v8", "Old chat", now, now],
      );
      hand.run(
        "INSERT INTO turns (id, chat_id, status, provider, model, started_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["turn_v8", "chat_v8", "completed", "mock", "m", now, now],
      );
      hand.run(
        `INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ["msg_v8", "chat_v8", "turn_v8", 1, "assistant", "visible", "complete", now, now],
      );
      hand.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
        "msg_v8",
        0,
        "approval",
        JSON.stringify({ approvalId: "a_old", title: "Old", state: "pending" }),
      ]);
      hand.run(
        "INSERT INTO tasks (id, bot_id, chat_id, title, prompt, status, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        ["task_v8", "bot_v8", "chat_v8", "Task", "Do it.", "queued", now, now],
      );
      hand.run("INSERT INTO task_events (task_id, type, message, created_at) VALUES (?, ?, ?, ?)", [
        "task_v8",
        "created",
        "",
        now,
      ]);
      hand.run(
        `INSERT INTO mcp_connectors (id, name, transport, url, headers_json, command, args_json, env_json, enabled, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, NULL, NULL, NULL, ?, ?, ?)`,
        ["notes_v8", "Notes", "streamable-http", "https://example.com/mcp", "{}", 1, now, now],
      );
      const before = {
        bots: hand.query("SELECT * FROM bots").all(),
        chats: hand.query("SELECT * FROM chats").all(),
        turns: hand.query("SELECT * FROM turns").all(),
        messages: hand.query("SELECT * FROM messages").all(),
        blocks: hand.query("SELECT * FROM message_blocks").all(),
        tasks: hand.query(`SELECT ${TASK_COLUMNS_BEFORE_V10} FROM tasks`).all(),
        taskEvents: hand.query("SELECT * FROM task_events").all(),
        connectors: hand.query("SELECT id, name, transport, url, headers_json, command, args_json, env_json, enabled, created_at, updated_at FROM mcp_connectors").all(),
      };
      hand.close();

      const db = openDatabase(path);
      expect(schemaVersion(db)).toBe(13);
      expect(migrationRows(db)).toEqual([8, 13]);
      expect({
        bots: db.query("SELECT * FROM bots").all(),
        chats: db.query("SELECT * FROM chats").all(),
        turns: db.query("SELECT * FROM turns").all(),
        messages: db.query("SELECT * FROM messages").all(),
        blocks: db.query("SELECT * FROM message_blocks").all(),
        tasks: db.query(`SELECT ${TASK_COLUMNS_BEFORE_V10} FROM tasks`).all(),
        taskEvents: db.query("SELECT * FROM task_events").all(),
        connectors: db.query("SELECT id, name, transport, url, headers_json, command, args_json, env_json, enabled, created_at, updated_at FROM mcp_connectors").all(),
      }).toEqual(before);
      expect(db.query("SELECT approval FROM mcp_connectors WHERE id = 'notes_v8'").get()).toEqual({
        approval: "changes",
      });
      expect(tableExists(db, "config_connector_settings")).toBe(true);
      expect(tableExists(db, "approvals")).toBe(true);
      expect(tableExists(db, "task_checkpoints")).toBe(true);

      expect(() => db.run("UPDATE mcp_connectors SET approval = 'sometimes' WHERE id = 'notes_v8'")).toThrow();
      db.run("UPDATE mcp_connectors SET approval = 'never' WHERE id = 'notes_v8'");
      expect(db.query("SELECT approval FROM mcp_connectors WHERE id = 'notes_v8'").get()).toEqual({
        approval: "never",
      });
      db.run("INSERT INTO config_connector_settings (connector_id, approval, updated_at) VALUES (?, ?, ?)", [
        "cfg",
        "always",
        now,
      ]);
      expect(() =>
        db.run("INSERT INTO config_connector_settings (connector_id, approval, updated_at) VALUES (?, ?, ?)", [
          "cfg2",
          "sometimes",
          now,
        ]),
      ).toThrow();

      const insertApproval = (id: string, kind: string, connector: string | null): void => {
        db.run(
          `INSERT INTO approvals (
            id, bot_id, chat_id, task_id, turn_id, origin, kind, title, detail,
            facts_json, facts_cut, options_json, recommended_option_id, selected_option_id, action_label, risk,
            connector_id, connector_name, tool_name, arguments_json, connection_hash,
            call_id, call_name, call_arguments, status, execution, created_at, expires_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          [
            id,
            "bot_v8",
            "chat_v8",
            null,
            null,
            "chat",
            kind,
            "Title?",
            "",
            "[]",
            0,
            "[]",
            null,
            null,
            "Do it",
            "normal",
            connector,
            connector === null ? null : "Conn",
            connector === null ? null : "tool",
            connector === null ? null : "{}",
            connector === null ? null : "hash",
            "call_1",
            "mcp__x__tool",
            "{}",
            "pending",
            "none",
            now,
            "2024-05-07T07:08:09.000Z",
          ],
        );
      };
      insertApproval("a_choice", "choice", null);
      insertApproval("a_action", "action", "notes_v8");
      expect(() => insertApproval("a_bad", "action", null)).toThrow();
      expect(() =>
        db.run(
          `INSERT INTO task_checkpoints (task_id, approval_id, state_json, updated_at) VALUES (?, ?, ?, ?)`,
          ["task_v8", "a_choice", "[]", now],
        ),
      ).toThrow();
      db.run("INSERT INTO task_checkpoints (task_id, approval_id, state_json, updated_at) VALUES (?, ?, ?, ?)", [
        "task_v8",
        "a_choice",
        "{}",
        now,
      ]);
      db.run("DELETE FROM tasks WHERE id = 'task_v8'");
      expect(db.query("SELECT * FROM task_checkpoints").all()).toEqual([]);
      expect(db.query("SELECT task_id FROM approvals WHERE id = 'a_choice'").get()).toEqual({ task_id: null });
      db.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("migration version 10", () => {
  test("upgrades a version 9 file preserving data and enforcing routine constraints and cascades", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true, strict: true });
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      for (const migration of MIGRATIONS.filter((item) => item.version <= 9)) migration.up(hand);
      hand.run("INSERT INTO schema_migrations (version) VALUES (9)");

      const now = "2025-03-04T05:06:07.000Z";
      hand.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot_v9", "Bot", "Be kind.", "mock", "m", now, now],
      );
      hand.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat_v9", "bot_v9", "Old chat", now, now],
      );
      hand.run(
        "INSERT INTO turns (id, chat_id, status, provider, model, started_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["turn_v9", "chat_v9", "completed", "mock", "m", now, now],
      );
      hand.run(
        `INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ["msg_v9", "chat_v9", "turn_v9", 1, "assistant", "visible", "complete", now, now],
      );
      hand.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
        "msg_v9",
        0,
        "text",
        JSON.stringify({ text: "hello" }),
      ]);
      hand.run(
        `INSERT INTO tasks (id, bot_id, chat_id, title, prompt, status, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
        ["task_v9", "bot_v9", "chat_v9", "Task", "Do it.", "queued", now, now],
      );
      hand.run("INSERT INTO task_events (task_id, type, message, created_at) VALUES (?, ?, ?, ?)", [
        "task_v9",
        "created",
        "",
        now,
      ]);
      hand.run(
        `INSERT INTO pages (id, bot_id, chat_id, title, summary, content_type, content, version, created_at, updated_at)
         VALUES ('page_v9', 'bot_v9', 'chat_v9', 'Page', '', 'markdown', 'body', 1, ?, ?)`,
        [now, now],
      );
      hand.run(
        `INSERT INTO page_revisions (page_id, version, title, summary, content_type, content, author, created_at)
         VALUES ('page_v9', 1, 'Page', '', 'markdown', 'body', 'user', ?)`,
        [now],
      );
      hand.run(
        `INSERT INTO mcp_connectors (id, name, transport, url, headers_json, command, args_json, env_json, enabled, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, NULL, NULL, NULL, ?, ?, ?)`,
        ["notes_v9", "Notes", "streamable-http", "https://example.com/mcp", "{}", 1, now, now],
      );
      hand.run(
        `INSERT INTO approvals (
          id, bot_id, chat_id, task_id, turn_id, origin, kind, title, detail,
          facts_json, facts_cut, options_json, recommended_option_id, selected_option_id, action_label, risk,
          connector_id, connector_name, tool_name, arguments_json, connection_hash,
          call_id, call_name, call_arguments, status, execution, created_at, expires_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        [
          "approval_v9",
          "bot_v9",
          "chat_v9",
          "task_v9",
          null,
          "task",
          "choice",
          "Which?",
          "",
          "[]",
          0,
          "[]",
          null,
          null,
          "Choose",
          "normal",
          null,
          null,
          null,
          null,
          null,
          "call_1",
          "ask_choice",
          "{}",
          "pending",
          "none",
          now,
          "2025-03-05T05:06:07.000Z",
        ],
      );
      hand.run("INSERT INTO task_checkpoints (task_id, approval_id, state_json, updated_at) VALUES (?, ?, ?, ?)", [
        "task_v9",
        "approval_v9",
        "{}",
        now,
      ]);
      const before = {
        bots: hand.query("SELECT * FROM bots ORDER BY id").all(),
        chats: hand.query("SELECT * FROM chats ORDER BY id").all(),
        turns: hand.query("SELECT * FROM turns ORDER BY id").all(),
        messages: hand.query("SELECT * FROM messages ORDER BY id").all(),
        blocks: hand.query("SELECT * FROM message_blocks ORDER BY position").all(),
        tasks: hand.query(`SELECT ${TASK_COLUMNS_BEFORE_V10} FROM tasks ORDER BY id`).all(),
        taskEvents: hand.query("SELECT * FROM task_events ORDER BY id").all(),
        pages: hand.query("SELECT * FROM pages ORDER BY id").all(),
        revisions: hand.query("SELECT * FROM page_revisions ORDER BY page_id, version").all(),
        connectors: hand.query("SELECT id, name, transport, url, headers_json, command, args_json, env_json, enabled, created_at, updated_at FROM mcp_connectors ORDER BY id").all(),
        approvals: hand.query("SELECT * FROM approvals ORDER BY id").all(),
        checkpoints: hand.query("SELECT * FROM task_checkpoints ORDER BY task_id").all(),
      };
      hand.close();

      const db = openDatabase(path);
      try {
        expect(schemaVersion(db)).toBe(13);
        expect(migrationRows(db)).toEqual([9, 13]);
        expect({
          bots: db.query("SELECT * FROM bots ORDER BY id").all(),
          chats: db.query("SELECT * FROM chats ORDER BY id").all(),
          turns: db.query("SELECT * FROM turns ORDER BY id").all(),
          messages: db.query("SELECT * FROM messages ORDER BY id").all(),
          blocks: db.query("SELECT * FROM message_blocks ORDER BY position").all(),
          tasks: db.query(`SELECT ${TASK_COLUMNS_BEFORE_V10} FROM tasks ORDER BY id`).all(),
          taskEvents: db.query("SELECT * FROM task_events ORDER BY id").all(),
          pages: db.query("SELECT * FROM pages ORDER BY id").all(),
          revisions: db.query("SELECT * FROM page_revisions ORDER BY page_id, version").all(),
          connectors: db.query("SELECT id, name, transport, url, headers_json, command, args_json, env_json, enabled, created_at, updated_at FROM mcp_connectors ORDER BY id").all(),
          approvals: db.query("SELECT * FROM approvals ORDER BY id").all(),
          checkpoints: db.query("SELECT * FROM task_checkpoints ORDER BY task_id").all(),
        }).toEqual(before);
        expect(db.query("SELECT routine_id FROM tasks WHERE id = 'task_v9'").get()).toEqual({ routine_id: null });
        expect(tableExists(db, "routines")).toBe(true);
        expect(tableExists(db, "routine_runs")).toBe(true);
        const indexNames = db
          .query<{ name: string }, []>("SELECT name FROM sqlite_master WHERE type = 'index'")
          .all()
          .map((row) => row.name);
        for (const index of [
          "routines_bot_created",
          "routines_enabled_next",
          "tasks_routine_created",
          "routine_runs_routine_started",
          "routine_runs_task",
          "routine_runs_unique_slot",
        ]) {
          expect(indexNames, index).toContain(index);
        }

        const insertRoutine = (
          id: string,
          botId: string,
          scheduleType: string,
          cron: string | null,
          interval: number | null,
          enabled: number,
        ): void => {
          db.run(
            `INSERT INTO routines
               (id, bot_id, title, prompt, schedule_type, cron_expression, interval_minutes, time_zone, enabled, next_run_at, created_at, updated_at)
             VALUES (?, ?, 'Title', 'Prompt', ?, ?, ?, 'UTC', ?, NULL, ?, ?)`,
            [id, botId, scheduleType, cron, interval, enabled, now, now],
          );
        };
        insertRoutine("r_cron", "bot_v9", "cron", "0 9 * * *", null, 1);
        insertRoutine("r_interval", "bot_v9", "interval", null, 15, 0);
        expect(db.query("SELECT id, schedule_type, cron_expression, interval_minutes FROM routines ORDER BY id").all()).toEqual([
          { id: "r_cron", schedule_type: "cron", cron_expression: "0 9 * * *", interval_minutes: null },
          { id: "r_interval", schedule_type: "interval", cron_expression: null, interval_minutes: 15 },
        ]);

        expect(() => insertRoutine("bad_type", "bot_v9", "once", null, 15, 1)).toThrow();
        expect(() => insertRoutine("bad_cron_missing", "bot_v9", "cron", null, null, 1)).toThrow();
        expect(() => insertRoutine("bad_cron_extra", "bot_v9", "cron", "0 9 * * *", 15, 1)).toThrow();
        expect(() => insertRoutine("bad_interval_missing", "bot_v9", "interval", null, null, 1)).toThrow();
        expect(() => insertRoutine("bad_interval_extra", "bot_v9", "interval", "0 9 * * *", 15, 1)).toThrow();
        expect(() => insertRoutine("bad_interval_small", "bot_v9", "interval", null, 14, 1)).toThrow();
        expect(() => insertRoutine("bad_enabled", "bot_v9", "interval", null, 15, 2)).toThrow();
        expect(() => insertRoutine("bad_bot", "bot_missing", "interval", null, 15, 1)).toThrow();

        db.run(
          `INSERT INTO tasks (id, bot_id, chat_id, routine_id, title, prompt, status, created_at, updated_at)
           VALUES ('task_linked', 'bot_v9', NULL, 'r_cron', 'Linked', 'Prompt', 'queued', ?, ?)`,
          [now, now],
        );
        const insertRun = (
          id: string,
          routineId: string,
          taskId: string | null,
          trigger: string,
          status: string,
          scheduledFor: string | null,
          skipReason: string | null,
          extra?: { startedAt?: string; completedAt?: string | null },
        ): void => {
          db.run(
            `INSERT INTO routine_runs
               (id, routine_id, task_id, trigger, status, scheduled_for, skip_reason, summary, error_message, started_at, completed_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, NULL, NULL, ?, ?)`,
            [
              id,
              routineId,
              taskId,
              trigger,
              status,
              scheduledFor,
              skipReason,
              extra?.startedAt ?? now,
              extra?.completedAt ?? now,
            ],
          );
        };
        insertRun("run_skipped", "r_cron", null, "scheduled", "skipped", "2025-03-05T09:00:00.000Z", "server_offline");
        insertRun("run_queued", "r_cron", "task_linked", "scheduled", "queued", "2025-03-06T09:00:00.000Z", null, {
          completedAt: null,
        });
        insertRun("run_manual_1", "r_cron", null, "manual", "queued", null, null, { completedAt: null });
        insertRun("run_manual_2", "r_cron", null, "manual", "queued", null, null, { completedAt: null });

        expect(() =>
          insertRun("run_duplicate", "r_cron", null, "scheduled", "skipped", "2025-03-05T09:00:00.000Z", "still_running"),
        ).toThrow();
        expect(() => insertRun("bad_trigger", "r_cron", null, "later", "queued", null, null)).toThrow();
        expect(() => insertRun("bad_status", "r_cron", null, "manual", "paused", null, null)).toThrow();
        expect(() => insertRun("bad_reason", "r_cron", null, "scheduled", "skipped", "2025-03-07T09:00:00.000Z", "other")).toThrow();
        expect(() => insertRun("skip_no_reason", "r_cron", null, "scheduled", "skipped", "2025-03-08T09:00:00.000Z", null)).toThrow();
        expect(() => insertRun("reason_not_skipped", "r_cron", null, "scheduled", "queued", "2025-03-09T09:00:00.000Z", "still_running")).toThrow();
        expect(() => insertRun("skip_with_task", "r_cron", "task_linked", "scheduled", "skipped", "2025-03-10T09:00:00.000Z", "still_running")).toThrow();
        expect(() => insertRun("bad_task", "r_cron", "task_missing", "manual", "queued", null, null)).toThrow();
        expect(() => insertRun("bad_routine", "routine_missing", null, "manual", "queued", null, null)).toThrow();

        db.run("DELETE FROM tasks WHERE id = 'task_linked'");
        expect(db.query("SELECT task_id FROM routine_runs WHERE id = 'run_queued'").get()).toEqual({ task_id: null });
        db.run("DELETE FROM routines WHERE id = 'r_cron'");
        expect(
          db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM routine_runs WHERE routine_id = 'r_cron'").get()?.n,
        ).toBe(0);

        db.run(
          `INSERT INTO tasks (id, bot_id, chat_id, routine_id, title, prompt, status, created_at, updated_at)
           VALUES ('task_linked_2', 'bot_v9', NULL, 'r_interval', 'Linked', 'Prompt', 'completed', ?, ?)`,
          [now, now],
        );
        insertRun("run_interval", "r_interval", "task_linked_2", "manual", "completed", null, null);
        db.run("DELETE FROM routines WHERE id = 'r_interval'");
        expect(db.query("SELECT routine_id FROM tasks WHERE id = 'task_linked_2'").get()).toEqual({ routine_id: null });
        expect(db.query("SELECT * FROM routine_runs WHERE id = 'run_interval'").all()).toEqual([]);

        insertRoutine("r_bot", "bot_v9", "interval", null, 30, 1);
        insertRun("run_bot", "r_bot", null, "manual", "completed", null, null);
        db.run("DELETE FROM bots WHERE id = 'bot_v9'");
        expect(db.query("SELECT * FROM routines").all()).toEqual([]);
        expect(db.query("SELECT * FROM routine_runs").all()).toEqual([]);
        expect(db.query<{ ok: number }, []>("PRAGMA foreign_key_check").all()).toEqual([]);
      } finally {
        db.close();
      }
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("migration version 11", () => {
  test("fresh database creates schema v11 tables, memory columns and indexes", () => {
    const db = openDatabase(":memory:");
    expect(schemaVersion(db)).toBe(13);
    expect(migrationRows(db)).toEqual([13]);
    expect(tableExists(db, "memory_settings")).toBe(true);
    expect(tableExists(db, "memory_processed_messages")).toBe(true);
    expect(tableExists(db, "memory_forgotten")).toBe(true);
    const columns = db
      .query<{ name: string }, []>("PRAGMA table_info(memory_nodes)")
      .all()
      .map((row) => row.name);
    for (const column of [
      "status",
      "confidence",
      "origin",
      "source_chat_id",
      "source_message_id",
      "source_quote",
      "expires_at",
      "archived_at",
      "archive_reason",
      "superseded_by",
    ]) {
      expect(columns, column).toContain(column);
    }
    const settingsColumns = db
      .query<{ name: string }, []>("PRAGMA table_info(memory_settings)")
      .all()
      .map((row) => row.name);
    expect(settingsColumns).toContain("forget_generation");
    const indexes = db
      .query<{ name: string }, []>("SELECT name FROM sqlite_master WHERE type = 'index'")
      .all()
      .map((row) => row.name);
    for (const index of [
      "memory_nodes_bot_status_updated",
      "memory_nodes_status_expires",
      "memory_nodes_superseded_by",
      "memory_processed_bot_status",
      "memory_forgotten_scope",
    ]) {
      expect(indexes, index).toContain(index);
    }
    db.close();
  });

  test("upgrades a version 10 file preserving rows and FTS, with memory constraints and cascades", async () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true, strict: true });
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      for (const migration of MIGRATIONS.filter((item) => item.version <= 10)) migration.up(hand);
      hand.run("INSERT INTO schema_migrations (version) VALUES (10)");
      const now = "2025-06-01T00:00:00.000Z";
      hand.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot_v10", "Bot", "Be kind.", "mock", "m", now, now],
      );
      hand.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat_v10", "bot_v10", "Chat", now, now],
      );
      hand.run(
        "INSERT INTO turns (id, chat_id, status, provider, model, started_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["turn_v10", "chat_v10", "completed", "mock", "m", now, now],
      );
      hand.run(
        `INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ["msg_v10", "chat_v10", "turn_v10", 1, "user", "visible", "complete", now, now],
      );
      hand.run(
        "INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)",
        ["msg_v10", 0, "text", JSON.stringify({ text: "hello" })],
      );
      hand.run(
        "INSERT INTO memory_nodes (id, bot_id, path, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["mem_v10", "bot_v10", "rules", "Old rule", "keep legacy words", now, now],
      );
      hand.run(
        "INSERT INTO memory_nodes (id, bot_id, path, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["mem_shared_v10", null, "notes", "Shared old", "shared legacy words", now, now],
      );
      hand.close();

      const db = openDatabase(path);
      expect(schemaVersion(db)).toBe(13);
      expect(migrationRows(db)).toEqual([10, 13]);
      expect(
        db
          .query<{ message_id: string; bot_id: string; chat_id: string; status: string; attempts: number }, []>(
            "SELECT message_id, bot_id, chat_id, status, attempts FROM memory_processed_messages WHERE message_id = 'msg_v10'",
          )
          .get(),
      ).toEqual({
        message_id: "msg_v10",
        bot_id: "bot_v10",
        chat_id: "chat_v10",
        status: "skipped",
        attempts: 1,
      });
      const upgradeDriver = new MockDriver(
        [
          {
            events: textThenFinish(
              JSON.stringify({
                ops: [
                  {
                    op: "add",
                    path: "profile",
                    title: "Pottery",
                    body: "The user started pottery after the upgrade.",
                    sourceQuote: "I started pottery.",
                  },
                ],
              }),
            ),
          },
        ],
        "mock",
      );
      const upgradeLearning = new MemoryLearningService({
        db,
        providers: new ProviderRegistry([upgradeDriver]),
        now: () => now,
      });
      const postUpgradeMessage = insertMessage(db, {
        chatId: "chat_v10",
        turnId: "turn_v10",
        role: "user",
        visibility: "visible",
        status: "complete",
        blocks: [{ type: "text", text: "After upgrade I started pottery." }],
      });
      expect(await upgradeLearning.sweep()).toEqual({ processed: 1, applied: 1 });
      expect(upgradeDriver.requests).toHaveLength(1);
      expect(upgradeDriver.requests[0]?.messages[0]).toMatchObject({
        role: "user",
        text: expect.stringContaining("After upgrade I started pottery."),
      });
      expect(upgradeDriver.requests[0]?.messages[0]).not.toMatchObject({
        text: expect.stringContaining('"hello"'),
      });
      expect(
        db
          .query<{ status: string }, [string]>("SELECT status FROM memory_processed_messages WHERE message_id = ?")
          .get(postUpgradeMessage.id),
      ).toEqual({ status: "processed" });
      expect(
        db
          .query<{ status: string }, []>("SELECT status FROM memory_processed_messages WHERE message_id = 'msg_v10'")
          .get(),
      ).toEqual({ status: "skipped" });
      await upgradeLearning.stop();
      expect(
        db
          .query(
            `SELECT id, bot_id, path, title, body, status, confidence, origin,
                    source_chat_id, source_message_id, source_quote, expires_at,
                    archived_at, archive_reason, superseded_by, created_at, updated_at
             FROM memory_nodes WHERE id IN ('mem_v10', 'mem_shared_v10') ORDER BY id`,
          )
          .all(),
      ).toEqual([
        {
          id: "mem_shared_v10",
          bot_id: null,
          path: "notes",
          title: "Shared old",
          body: "shared legacy words",
          status: "active",
          confidence: "confirmed",
          origin: "user",
          source_chat_id: null,
          source_message_id: null,
          source_quote: null,
          expires_at: null,
          archived_at: null,
          archive_reason: null,
          superseded_by: null,
          created_at: now,
          updated_at: now,
        },
        {
          id: "mem_v10",
          bot_id: "bot_v10",
          path: "rules",
          title: "Old rule",
          body: "keep legacy words",
          status: "active",
          confidence: "confirmed",
          origin: "user",
          source_chat_id: null,
          source_message_id: null,
          source_quote: null,
          expires_at: null,
          archived_at: null,
          archive_reason: null,
          superseded_by: null,
          created_at: now,
          updated_at: now,
        },
      ]);
      const ftsIds = (query: string): string[] =>
        db
          .query<{ id: string }, [string]>(
            "SELECT n.id FROM memory_nodes_fts JOIN memory_nodes n ON n.num = memory_nodes_fts.rowid WHERE memory_nodes_fts MATCH ? ORDER BY n.id",
          )
          .all(query)
          .map((row) => row.id);
      expect(ftsIds('"legacy"')).toEqual(["mem_shared_v10", "mem_v10"]);
      expect(ftsIds('"rule"')).toEqual(["mem_v10"]);
      expect(ftsIds('"notes"')).toEqual(["mem_shared_v10"]);
      expect(() => db.run("INSERT INTO memory_nodes_fts (memory_nodes_fts) VALUES ('integrity-check')")).not.toThrow();

      expect(() => db.run("UPDATE memory_nodes SET status = 'bogus' WHERE id = 'mem_v10'")).toThrow();
      expect(() => db.run("UPDATE memory_nodes SET confidence = 'maybe' WHERE id = 'mem_v10'")).toThrow();
      expect(() => db.run("UPDATE memory_nodes SET origin = 'robot' WHERE id = 'mem_v10'")).toThrow();
      expect(() => db.run("UPDATE memory_nodes SET archive_reason = 'unknown' WHERE id = 'mem_v10'")).toThrow();
      db.run(
        "UPDATE memory_nodes SET status = 'archived', confidence = 'inferred', origin = 'auto', archived_at = ?, archive_reason = 'manual' WHERE id = ?",
        [now, "mem_v10"],
      );
      expect(
        db
          .query<{ status: string; confidence: string; origin: string; archive_reason: string }, []>(
            "SELECT status, confidence, origin, archive_reason FROM memory_nodes WHERE id = 'mem_v10'",
          )
          .get(),
      ).toEqual({ status: "archived", confidence: "inferred", origin: "auto", archive_reason: "manual" });

      const insertSettings = (
        scopeKey: string,
        botId: string | null,
        learningPaused: number | null,
        allowSensitive: number | null,
        provider: string | null,
        model: string | null,
        generation = 0,
      ): void => {
        db.run(
          `INSERT INTO memory_settings
             (scope_key, bot_id, learning_paused, allow_sensitive, memory_provider, memory_model,
              learning_watermark, generation, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, NULL, ?, ?)`,
          [scopeKey, botId, learningPaused, allowSensitive, provider, model, generation, now],
        );
      };
      insertSettings("global", null, 1, 0, null, null);
      insertSettings("bot_v10", "bot_v10", 0, 1, "mock", "m", 2);
      expect(
        db
          .query<{ scope_key: string; learning_paused: number; allow_sensitive: number; generation: number }, []>(
            "SELECT scope_key, learning_paused, allow_sensitive, generation FROM memory_settings ORDER BY scope_key",
          )
          .all(),
      ).toEqual([
        { scope_key: "bot_v10", learning_paused: 0, allow_sensitive: 1, generation: 2 },
        { scope_key: "global", learning_paused: 1, allow_sensitive: 0, generation: 0 },
      ]);
      expect(() => insertSettings("bot_v10", "bot_v10", null, null, null, null)).toThrow();
      expect(() => insertSettings("global2", null, null, null, null, null)).toThrow();
      expect(() => insertSettings("global3", "bot_v10", null, null, null, null)).toThrow();
      expect(() => db.run("UPDATE memory_settings SET memory_provider = 'mock', memory_model = NULL WHERE scope_key = 'global'")).toThrow();
      expect(() => db.run("UPDATE memory_settings SET learning_paused = 2 WHERE scope_key = 'global'")).toThrow();
      expect(() => db.run("UPDATE memory_settings SET allow_sensitive = 2 WHERE scope_key = 'global'")).toThrow();
      expect(() => db.run("UPDATE memory_settings SET generation = -1 WHERE scope_key = 'global'")).toThrow();
      expect(() => db.run("UPDATE memory_settings SET forget_generation = -1 WHERE scope_key = 'global'")).toThrow();
      expect(() =>
        db.run(
          "INSERT INTO memory_settings (scope_key, bot_id, updated_at) VALUES ('ghost', 'ghost', ?)",
          [now],
        ),
      ).toThrow();
      db.run("UPDATE memory_settings SET memory_provider = 'mock', memory_model = 'm' WHERE scope_key = 'global'");
      expect(
        db
          .query<{ memory_provider: string; memory_model: string }, []>(
            "SELECT memory_provider, memory_model FROM memory_settings WHERE scope_key = 'global'",
          )
          .get(),
      ).toEqual({ memory_provider: "mock", memory_model: "m" });

      expect(() =>
        db.run(
          "INSERT INTO memory_processed_messages (message_id, bot_id, chat_id, status, attempts, processed_at) VALUES ('bad_msg', 'bot_v10', 'chat_v10', 'done', 1, ?)",
          [now],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          "INSERT INTO memory_processed_messages (message_id, bot_id, chat_id, status, attempts, processed_at) VALUES ('bad_attempts', 'bot_v10', 'chat_v10', 'processed', 0, ?)",
          [now],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          "INSERT INTO memory_processed_messages (message_id, bot_id, chat_id, status, attempts, processed_at) VALUES ('missing_msg', 'bot_v10', 'chat_v10', 'processed', 1, ?)",
          [now],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          "INSERT INTO memory_forgotten (bot_id, scope_key, fingerprint, forgotten_at) VALUES (NULL, 'global', 'fp_global', ?)",
          [now],
        ),
      ).not.toThrow();
      expect(() =>
        db.run(
          "INSERT INTO memory_forgotten (bot_id, scope_key, fingerprint, forgotten_at) VALUES ('bot_v10', 'bot_v10', 'fp_bot', ?)",
          [now],
        ),
      ).not.toThrow();
      expect(() =>
        db.run(
          "INSERT INTO memory_forgotten (bot_id, scope_key, fingerprint, forgotten_at) VALUES (NULL, 'global', 'fp_global', ?)",
          [now],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          "INSERT INTO memory_forgotten (bot_id, scope_key, fingerprint, forgotten_at) VALUES ('bot_v10', 'global', 'fp_bad', ?)",
          [now],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          "INSERT INTO memory_forgotten (bot_id, scope_key, fingerprint, forgotten_at) VALUES (NULL, 'bot_v10', 'fp_bad', ?)",
          [now],
        ),
      ).toThrow();
      expect(() =>
        db.run(
          "INSERT INTO memory_forgotten (bot_id, scope_key, fingerprint, forgotten_at) VALUES ('ghost', 'ghost', 'fp_bad', ?)",
          [now],
        ),
      ).toThrow();

      db.run(
        `INSERT INTO memory_nodes
           (id, bot_id, path, title, body, status, confidence, origin, source_chat_id, source_message_id, created_at, updated_at)
         VALUES ('mem_src', 'bot_v10', 'notes', 'Source refs', 'source words', 'active', 'confirmed', 'user', 'chat_v10', 'msg_v10', ?, ?)`,
        [now, now],
      );
      db.run(
        `INSERT INTO memory_nodes
           (id, bot_id, path, title, body, status, confidence, origin, superseded_by, created_at, updated_at)
         VALUES ('mem_parent', 'bot_v10', 'notes', 'Parent', 'parent words', 'active', 'confirmed', 'user', NULL, ?, ?)`,
        [now, now],
      );
      db.run(
        `INSERT INTO memory_nodes
           (id, bot_id, path, title, body, status, confidence, origin, archived_at, archive_reason, superseded_by, created_at, updated_at)
         VALUES ('mem_child', 'bot_v10', 'notes', 'Child', 'child words', 'archived', 'inferred', 'auto', ?, 'superseded', 'mem_parent', ?, ?)`,
        [now, now, now],
      );
      db.run("DELETE FROM messages WHERE id = 'msg_v10'");
      expect(
        db
          .query<{ n: number }, []>("SELECT COUNT(*) AS n FROM memory_processed_messages WHERE message_id = 'msg_v10'")
          .get()?.n,
      ).toBe(0);
      expect(
        db
          .query<{ source_chat_id: string | null; source_message_id: string | null }, []>(
            "SELECT source_chat_id, source_message_id FROM memory_nodes WHERE id = 'mem_src'",
          )
          .get(),
      ).toEqual({ source_chat_id: "chat_v10", source_message_id: null });
      db.run("DELETE FROM chats WHERE id = 'chat_v10'");
      expect(
        db
          .query<{ source_chat_id: string | null }, []>("SELECT source_chat_id FROM memory_nodes WHERE id = 'mem_src'")
          .get(),
      ).toEqual({ source_chat_id: null });
      db.run("DELETE FROM memory_nodes WHERE id = 'mem_parent'");
      expect(
        db
          .query<{ superseded_by: string | null; status: string }, []>(
            "SELECT superseded_by, status FROM memory_nodes WHERE id = 'mem_child'",
          )
          .get(),
      ).toEqual({ superseded_by: null, status: "archived" });

      db.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot_v11", "Second", "", "mock", "m", now, now],
      );
      db.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat_v11", "bot_v11", "Second chat", now, now],
      );
      db.run(
        "INSERT INTO turns (id, chat_id, status, provider, model, started_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["turn_v11", "chat_v11", "completed", "mock", "m", now, now],
      );
      db.run(
        `INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ["msg_v11", "chat_v11", "turn_v11", 1, "user", "visible", "complete", now, now],
      );
      db.run(
        "INSERT INTO memory_nodes (id, bot_id, path, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["mem_v11", "bot_v11", "notes", "Cascade", "cascadeword", now, now],
      );
      insertSettings("bot_v11", "bot_v11", 0, 1, null, null);
      db.run(
        "INSERT INTO memory_processed_messages (message_id, bot_id, chat_id, status, attempts, processed_at) VALUES (?, ?, ?, ?, ?, ?)",
        ["msg_v11", "bot_v11", "chat_v11", "processed", 1, now],
      );
      db.run(
        "INSERT INTO memory_forgotten (bot_id, scope_key, fingerprint, forgotten_at) VALUES ('bot_v11', 'bot_v11', 'fp_v11', ?)",
        [now],
      );
      db.run("DELETE FROM bots WHERE id = 'bot_v11'");
      expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM memory_nodes WHERE bot_id = 'bot_v11'").get()?.n).toBe(0);
      expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM memory_settings WHERE bot_id = 'bot_v11'").get()?.n).toBe(0);
      expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM memory_processed_messages WHERE bot_id = 'bot_v11'").get()?.n).toBe(0);
      expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM memory_forgotten WHERE bot_id = 'bot_v11'").get()?.n).toBe(0);
      expect(ftsIds('"cascadeword"')).toEqual([]);
      expect(db.query<{ ok: number }, []>("PRAGMA foreign_key_check").all()).toEqual([]);
      expect(() => db.run("INSERT INTO memory_nodes_fts (memory_nodes_fts) VALUES ('integrity-check')")).not.toThrow();
      db.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("migration version 12", () => {
  const FTS_TABLES = [
    "chats_fts",
    "pages_fts",
    "tasks_fts",
    "message_blocks_fts",
    "memory_nodes_fts",
  ] as const;

  function expectSecureDeletesAndIntegrity(db: Database): void {
    for (const table of FTS_TABLES) {
      expect(tableExists(db, table), table).toBe(true);
      const config = db
        .query<{ v: number }, []>(`SELECT v FROM ${table}_config WHERE k = 'secure-delete'`)
        .get();
      expect(config, table).toEqual({ v: 1 });
      expect(() => db.run(`INSERT INTO ${table} (${table}) VALUES ('integrity-check')`), table).not.toThrow();
    }
  }

  test("fresh database creates all search indexes with secure-delete and passes integrity checks", () => {
    const db = openDatabase(":memory:");
    expect(schemaVersion(db)).toBe(13);
    expect(migrationRows(db)).toEqual([13]);
    expectSecureDeletesAndIntegrity(db);
    db.close();
  });

  test("upgrades a version 11 file preserving every row and backfilling only searchable content", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true, strict: true });
      hand.run("PRAGMA foreign_keys = ON");
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      for (const migration of MIGRATIONS.filter((item) => item.version <= 11)) migration.up(hand);
      hand.run("INSERT INTO schema_migrations (version) VALUES (11)");
      const now = "2025-07-01T00:00:00.000Z";
      hand.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot_v11", "Bot", "Be kind.", "mock", "m", now, now],
      );
      hand.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat_v11", "bot_v11", "Quarterly planning chat", now, now],
      );
      hand.run(
        "INSERT INTO turns (id, chat_id, status, provider, model, started_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["turn_v11", "chat_v11", "completed", "mock", "m", now, now],
      );
      hand.run(
        `INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ["msg_visible_v11", "chat_v11", "turn_v11", 1, "user", "visible", "complete", now, now],
      );
      hand.run(
        `INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ["msg_internal_v11", "chat_v11", "turn_v11", 2, "assistant", "internal", "complete", now, now],
      );
      hand.run(
        `INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ["msg_tool_v11", "chat_v11", "turn_v11", 3, "assistant", "visible", "complete", now, now],
      );
      hand.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
        "msg_visible_v11",
        0,
        "text",
        JSON.stringify({ text: "visiblebackfill alpha" }),
      ]);
      hand.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
        "msg_visible_v11",
        1,
        "tool_call",
        JSON.stringify({ callId: "c1", name: "send_message", arguments: { text: "toolcallbackfill gamma" } }),
      ]);
      hand.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
        "msg_internal_v11",
        0,
        "text",
        JSON.stringify({ text: "internalbackfill beta" }),
      ]);
      hand.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
        "msg_tool_v11",
        0,
        "tool_result",
        JSON.stringify({ callId: "c2", name: "tool", ok: true, output: "toolresultbackfill delta" }),
      ]);
      hand.run(
        `INSERT INTO pages (id, bot_id, chat_id, title, summary, content_type, content, version, created_at, updated_at)
         VALUES ('page_v11', 'bot_v11', 'chat_v11', 'Pagebackfill title', 'pagesummary epsilon', 'markdown', 'pagecontent zeta', 1, ?, ?)`,
        [now, now],
      );
      hand.run(
        `INSERT INTO page_revisions (page_id, version, title, summary, content_type, content, author, created_at)
         VALUES ('page_v11', 1, 'Pagebackfill title', 'pagesummary epsilon', 'markdown', 'pagecontent zeta', 'user', ?)`,
        [now],
      );
      hand.run(
        `INSERT INTO tasks (id, bot_id, chat_id, title, prompt, status, summary, result, created_at, updated_at)
         VALUES ('task_v11', 'bot_v11', 'chat_v11', 'Taskbackfill title', 'taskprompt eta', 'completed', 'tasksummary theta', 'taskresult iota', ?, ?)`,
        [now, now],
      );
      hand.run("INSERT INTO task_events (task_id, type, message, created_at) VALUES (?, ?, ?, ?)", [
        "task_v11",
        "created",
        "",
        now,
      ]);
      hand.run(
        `INSERT INTO memory_nodes
           (id, bot_id, path, title, body, status, confidence, origin, archived_at, archive_reason, created_at, updated_at)
         VALUES ('mem_active_v11', 'bot_v11', 'notes', 'Memorybackfill title', 'memoryactive kappa', 'active', 'confirmed', 'user', NULL, NULL, ?, ?)`,
        [now, now],
      );
      hand.run(
        `INSERT INTO memory_nodes
           (id, bot_id, path, title, body, status, confidence, origin, archived_at, archive_reason, created_at, updated_at)
         VALUES ('mem_archived_v11', 'bot_v11', 'notes', 'Archivedbackfill title', 'memoryarchived lambda', 'archived', 'confirmed', 'user', ?, 'manual', ?, ?)`,
        [now, now, now],
      );
      hand.run(
        "INSERT INTO vault_items (id, name, ciphertext, nonce, key_id, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["vault_v11", "Vaultbackfill mu", new Uint8Array([1, 2, 3]), new Uint8Array([4, 5, 6]), "key1", now, now],
      );
      const tables = [
        "bots",
        "chats",
        "turns",
        "messages",
        "message_blocks",
        "tasks",
        "task_events",
        "pages",
        "page_revisions",
        "memory_nodes",
        "memory_settings",
        "memory_processed_messages",
        "memory_forgotten",
        "vault_items",
        "attachments",
        "approvals",
        "task_checkpoints",
        "mcp_connectors",
        "managed_providers",
        "config_connector_settings",
      ];
      const snapshot = (db: Database): Record<string, unknown[]> =>
        Object.fromEntries(
          tables.map((table) => [
            table,
            table === "vault_items"
              ? db
                  .query(
                    "SELECT id, name, hex(ciphertext) AS ciphertext, hex(nonce) AS nonce, key_id, created_at, updated_at FROM vault_items ORDER BY id",
                  )
                  .all()
              : db.query(`SELECT * FROM ${table} ORDER BY rowid`).all(),
          ]),
        );
      const before = snapshot(hand);
      hand.close();

      const db = openDatabase(path);
      try {
        expect(schemaVersion(db)).toBe(13);
        expect(migrationRows(db)).toEqual([11, 13]);
        expect(snapshot(db)).toEqual(before);
        expectSecureDeletesAndIntegrity(db);

        const found = (query: string, types?: readonly ("chats" | "messages" | "pages" | "tasks" | "memories")[]) =>
          globalSearch(db, query, { types, limit: 50, now });
        expect(found("Quarterly").map((item) => [item.type, item.id])).toEqual([["chat", "chat_v11"]]);
        expect(found("visiblebackfill").map((item) => [item.type, item.id])).toEqual([
          ["message", "msg_visible_v11"],
        ]);
        expect(found("internalbackfill")).toEqual([]);
        expect(found("toolcallbackfill")).toEqual([]);
        expect(found("toolresultbackfill")).toEqual([]);
        expect(found("Pagebackfill")).toEqual([expect.objectContaining({ type: "page", id: "page_v11" })]);
        expect(found("pagesummary")).toEqual([expect.objectContaining({ type: "page", id: "page_v11" })]);
        expect(found("pagecontent")).toEqual([expect.objectContaining({ type: "page", id: "page_v11" })]);
        expect(found("Taskbackfill")).toEqual([expect.objectContaining({ type: "task", id: "task_v11" })]);
        expect(found("taskprompt")).toEqual([expect.objectContaining({ type: "task", id: "task_v11" })]);
        expect(found("tasksummary")).toEqual([expect.objectContaining({ type: "task", id: "task_v11" })]);
        expect(found("taskresult")).toEqual([expect.objectContaining({ type: "task", id: "task_v11" })]);
        expect(found("memoryactive")).toEqual([expect.objectContaining({ type: "memory", id: "mem_active_v11" })]);
        expect(found("memoryarchived")).toEqual([]);
        expect(found("Vaultbackfill")).toEqual([]);
        expect(db.query("SELECT * FROM vault_items").all()).toHaveLength(1);
        expect(db.query("SELECT * FROM message_blocks").all()).toHaveLength(4);
      } finally {
        db.close();
      }
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("migration version 13", () => {
  const FTS_TABLES = [
    "chats_fts",
    "pages_fts",
    "tasks_fts",
    "message_blocks_fts",
    "memory_nodes_fts",
  ] as const;

  function expectFtsIntegrity(db: Database): void {
    for (const table of FTS_TABLES) {
      expect(tableExists(db, table), table).toBe(true);
      expect(() => db.run(`INSERT INTO ${table} (${table}) VALUES ('integrity-check')`), table).not.toThrow();
    }
  }

  test("fresh database stores openai-responses providers and singleton web settings with checks", () => {
    const db = openDatabase(":memory:");
    try {
      expect(schemaVersion(db)).toBe(13);
      expect(migrationRows(db)).toEqual([13]);
      const now = "2025-09-01T00:00:00.000Z";
      const insertProvider = (
        id: string,
        kind: string,
        baseUrl: string | null,
        apiKey: string | null,
        reasoningEffort: string | null,
      ): void => {
        db.run(
          `INSERT INTO managed_providers
             (id, kind, name, base_url, api_key, default_model, reasoning_effort, enabled, created_at, updated_at)
           VALUES (?, ?, ?, ?, ?, NULL, ?, 1, ?, ?)`,
          [id, kind, id, baseUrl, apiKey, reasoningEffort, now, now],
        );
      };
      insertProvider("responses-min", "openai-responses", "https://api.example.com/v1", "key", "minimal");
      insertProvider("responses-low", "openai-responses", "https://api.example.com/v1", null, "low");
      insertProvider("responses-medium", "openai-responses", "https://api.example.com/v1", "key", "medium");
      insertProvider("responses-high", "openai-responses", "https://api.example.com/v1", "key", "high");
      insertProvider("responses-default", "openai-responses", "https://api.example.com/v1", null, null);
      insertProvider("chat", "chat-completions", "https://api.example.com/v1", "key", null);
      insertProvider("codex", "codex-cli", null, null, null);

      expect(() =>
        insertProvider("bad-effort", "openai-responses", "https://api.example.com/v1", null, "extreme"),
      ).toThrow();
      expect(() =>
        insertProvider("chat-effort", "chat-completions", "https://api.example.com/v1", null, "low"),
      ).toThrow();
      expect(() => insertProvider("codex-effort", "codex-cli", null, null, "low")).toThrow();
      expect(() => insertProvider("responses-no-url", "openai-responses", null, null, null)).toThrow();
      expect(() => insertProvider("chat-no-url", "chat-completions", null, null, null)).toThrow();
      expect(() => insertProvider("codex-key", "codex-cli", null, "key", null)).toThrow();
      expect(() => insertProvider("unknown-kind", "other", "https://api.example.com/v1", null, null)).toThrow();

      db.run(
        `INSERT INTO web_search_settings (id, provider, brave_api_key, tavily_api_key, searxng_url, updated_at)
         VALUES (1, 'auto', NULL, NULL, NULL, ?)`,
        [now],
      );
      expect(() =>
        db.run(
          `INSERT INTO web_search_settings (id, provider, updated_at) VALUES (2, 'brave', ?)`,
          [now],
        ),
      ).toThrow();
      expect(() => db.run("UPDATE web_search_settings SET provider = 'google' WHERE id = 1")).toThrow();
      for (const provider of ["auto", "duckduckgo", "brave", "tavily", "searxng", null]) {
        db.run("UPDATE web_search_settings SET provider = ? WHERE id = 1", [provider]);
        expect(db.query<{ provider: string | null }, []>("SELECT provider FROM web_search_settings").get()).toEqual({
          provider,
        });
      }
    } finally {
      db.close();
    }
  });

  test("upgrades a version 12 file preserving every row, keeping providers and adding empty web settings", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-migrate-"));
    try {
      const path = join(dir, "taps.sqlite");
      const hand = new Database(path, { create: true, strict: true });
      hand.run("PRAGMA foreign_keys = ON");
      hand.run(`CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY,
        applied_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
      )`);
      for (const migration of MIGRATIONS.filter((item) => item.version <= 12)) migration.up(hand);
      hand.run("INSERT INTO schema_migrations (version) VALUES (12)");
      const now = "2025-10-11T12:13:14.000Z";
      hand.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["bot_v12", "Bot", "Be kind.", "mock", "m", now, now],
      );
      hand.run(
        "INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        ["chat_v12", "bot_v12", "Old chat", now, now],
      );
      hand.run(
        "INSERT INTO turns (id, chat_id, status, provider, model, started_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["turn_v12", "chat_v12", "completed", "mock", "m", now, now],
      );
      hand.run(
        `INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        ["msg_v12", "chat_v12", "turn_v12", 1, "user", "visible", "complete", now, now],
      );
      hand.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
        "msg_v12",
        0,
        "text",
        JSON.stringify({ text: "hello v12" }),
      ]);
      hand.run(
        `INSERT INTO pages (id, bot_id, chat_id, title, summary, content_type, content, version, created_at, updated_at)
         VALUES ('page_v12', 'bot_v12', 'chat_v12', 'Page', '', 'markdown', 'body', 1, ?, ?)`,
        [now, now],
      );
      hand.run(
        `INSERT INTO page_revisions (page_id, version, title, summary, content_type, content, author, created_at)
         VALUES ('page_v12', 1, 'Page', '', 'markdown', 'body', 'user', ?)`,
        [now],
      );
      hand.run(
        `INSERT INTO tasks (id, bot_id, chat_id, title, prompt, status, created_at, updated_at)
         VALUES ('task_v12', 'bot_v12', 'chat_v12', 'Task', 'Do it.', 'queued', ?, ?)`,
        [now, now],
      );
      hand.run("INSERT INTO task_events (task_id, type, message, created_at) VALUES (?, ?, ?, ?)", [
        "task_v12",
        "created",
        "Kept.",
        now,
      ]);
      hand.run(
        `INSERT INTO routines
           (id, bot_id, title, prompt, schedule_type, interval_minutes, time_zone, enabled, next_run_at, created_at, updated_at)
         VALUES ('routine_v12', 'bot_v12', 'Routine', 'Do it.', 'interval', 30, 'UTC', 1, ?, ?, ?)`,
        [now, now, now],
      );
      hand.run(
        `INSERT INTO routine_runs
           (id, routine_id, task_id, trigger, status, scheduled_for, summary, started_at, completed_at)
         VALUES ('run_v12', 'routine_v12', 'task_v12', 'scheduled', 'completed', ?, 'Done.', ?, ?)`,
        [now, now, now],
      );
      hand.run(
        `INSERT INTO memory_nodes (id, bot_id, path, title, body, created_at, updated_at)
         VALUES ('mem_v12', 'bot_v12', 'notes', 'Memory', 'Kept fact.', ?, ?)`,
        [now, now],
      );
      hand.run("INSERT INTO memory_settings (scope_key, updated_at) VALUES ('global', ?)", [now]);
      hand.run(
        `INSERT INTO memory_processed_messages (message_id, bot_id, chat_id, status, attempts, processed_at)
         VALUES ('msg_v12', 'bot_v12', 'chat_v12', 'processed', 1, ?)`,
        [now],
      );
      hand.run(
        `INSERT INTO memory_forgotten (bot_id, scope_key, fingerprint, forgotten_at)
         VALUES (NULL, 'global', 'fp_v12', ?)`,
        [now],
      );
      hand.run(
        "INSERT INTO vault_items (id, name, ciphertext, nonce, key_id, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        ["vault_v12", "Vault", new Uint8Array([1, 2, 3]), new Uint8Array([4, 5, 6]), "key1", now, now],
      );
      hand.run(
        `INSERT INTO attachments
           (id, chat_id, message_id, filename, mime_type, size_bytes, sha256, storage_path, created_at)
         VALUES ('att_v12', 'chat_v12', 'msg_v12', 'notes.txt', 'text/plain', 5, 'abc', 'storage-v12', ?)`,
        [now],
      );
      hand.run(
        `INSERT INTO approvals (
          id, bot_id, chat_id, task_id, turn_id, origin, kind, title, detail,
          facts_json, facts_cut, options_json, recommended_option_id, selected_option_id, action_label, risk,
          connector_id, connector_name, tool_name, arguments_json, connection_hash,
          call_id, call_name, call_arguments, status, execution, created_at, expires_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        [
          "approval_v12",
          "bot_v12",
          "chat_v12",
          "task_v12",
          null,
          "task",
          "choice",
          "Which?",
          "",
          "[]",
          0,
          "[]",
          null,
          null,
          "Choose",
          "normal",
          null,
          null,
          null,
          null,
          null,
          "call_v12",
          "tool",
          "{}",
          "pending",
          "none",
          now,
          "2025-10-12T12:13:14.000Z",
        ],
      );
      hand.run(
        "INSERT INTO task_checkpoints (task_id, approval_id, state_json, updated_at) VALUES (?, ?, ?, ?)",
        ["task_v12", "approval_v12", "{}", now],
      );
      hand.run(
        `INSERT INTO mcp_connectors
           (id, name, transport, url, headers_json, enabled, approval, created_at, updated_at)
         VALUES ('conn_v12', 'Connector', 'streamable-http', 'https://example.com/mcp', '{}', 1, 'always', ?, ?)`,
        [now, now],
      );
      hand.run(
        "INSERT INTO config_connector_settings (connector_id, approval, updated_at) VALUES (?, ?, ?)",
        ["conn_v12", "never", now],
      );
      hand.run(
        `INSERT INTO managed_providers
           (id, kind, name, base_url, api_key, default_model, enabled, created_at, updated_at)
         VALUES ('api_v12', 'chat-completions', 'API', 'https://example.com/v1', 'placeholder', 'm', 1, ?, ?)`,
        [now, now],
      );
      hand.run(
        `INSERT INTO managed_providers
           (id, kind, name, base_url, api_key, default_model, enabled, created_at, updated_at)
         VALUES ('cli_v12', 'codex-cli', 'CLI', NULL, NULL, NULL, 0, ?, ?)`,
        [now, now],
      );
      const providerQuery =
        "SELECT id, kind, name, base_url, api_key, default_model, enabled, created_at, updated_at FROM managed_providers ORDER BY id";
      const tables = [
        "bots",
        "chats",
        "turns",
        "messages",
        "message_blocks",
        "pages",
        "page_revisions",
        "tasks",
        "task_events",
        "routines",
        "routine_runs",
        "memory_nodes",
        "memory_settings",
        "memory_processed_messages",
        "memory_forgotten",
        "vault_items",
        "attachments",
        "approvals",
        "task_checkpoints",
        "mcp_connectors",
        "config_connector_settings",
      ];
      const snapshot = (db: Database): Record<string, unknown[]> =>
        Object.fromEntries(
          tables.map((table) => [
            table,
            table === "vault_items"
              ? db
                  .query(
                    "SELECT id, name, hex(ciphertext) AS ciphertext, hex(nonce) AS nonce, key_id, created_at, updated_at FROM vault_items ORDER BY id",
                  )
                  .all()
              : db.query(`SELECT * FROM ${table} ORDER BY rowid`).all(),
          ]),
        );
      const before = snapshot(hand);
      const providersBefore = hand.query(providerQuery).all();
      hand.close();

      const db = openDatabase(path);
      try {
        expect(schemaVersion(db)).toBe(13);
        expect(migrationRows(db)).toEqual([12, 13]);
        expect(snapshot(db)).toEqual(before);
        expect(db.query(providerQuery).all()).toEqual(providersBefore);
        expect(
          db.query<{ id: string; reasoning_effort: string | null }, []>(
            "SELECT id, reasoning_effort FROM managed_providers ORDER BY id",
          ).all(),
        ).toEqual([
          { id: "api_v12", reasoning_effort: null },
          { id: "cli_v12", reasoning_effort: null },
        ]);
        expect(tableExists(db, "web_search_settings")).toBe(true);
        expect(db.query("SELECT * FROM web_search_settings").all()).toEqual([]);
        expectFtsIntegrity(db);
        expect(db.query("PRAGMA foreign_key_check").all()).toEqual([]);
      } finally {
        db.close();
      }
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
