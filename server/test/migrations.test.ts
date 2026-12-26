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

describe("migration version 4", () => {
  test("copies every old block row, adds image and file, keeps cascades and SET NULL", () => {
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
      hand.close();

      const db = openDatabase(path);
      expect(schemaVersion(db)).toBe(4);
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
