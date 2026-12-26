import { describe, expect, test } from "bun:test";
import { openDatabase } from "../src/db/database.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { insertMemoryNode, searchMemoryNodes } from "../src/store/memory.ts";
import { insertMessage } from "../src/store/messages.ts";
import { insertTurn } from "../src/store/turns.ts";

function setup() {
  const db = openDatabase(":memory:");
  const bot = insertBot(db, { name: "Bot", instructions: "", provider: "mock", model: "m" });
  const chat = insertChat(db, { botId: bot.id, title: "" });
  return { db, bot, chat };
}

describe("schema", () => {
  test("the FTS index follows insert, update, delete and cascade delete", () => {
    const { db, bot } = setup();
    const node = insertMemoryNode(db, { botId: bot.id, title: "hello world", body: "first body" });
    expect(searchMemoryNodes(db, "hello", { botId: bot.id }).map((n) => n.id)).toEqual([node.id]);

    db.run("UPDATE memory_nodes SET title = 'goodbye' WHERE id = ?", [node.id]);
    expect(searchMemoryNodes(db, "hello", { botId: bot.id })).toEqual([]);
    expect(searchMemoryNodes(db, "goodbye", { botId: bot.id }).map((n) => n.id)).toEqual([node.id]);

    db.run("DELETE FROM memory_nodes WHERE id = ?", [node.id]);
    expect(searchMemoryNodes(db, "goodbye", { botId: bot.id })).toEqual([]);

    const cascaded = insertMemoryNode(db, { botId: bot.id, title: "cascade me", body: "body" });
    expect(searchMemoryNodes(db, "cascade", { botId: bot.id }).map((n) => n.id)).toEqual([cascaded.id]);
    db.run("DELETE FROM bots WHERE id = ?", [bot.id]);
    expect(searchMemoryNodes(db, "cascade", { botId: bot.id })).toEqual([]);
    expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM memory_nodes").get()?.n).toBe(0);
    db.close();
  });

  test("memory paths may repeat and their index follows updates", () => {
    const { db, bot } = setup();
    const first = insertMemoryNode(db, { botId: bot.id, path: "world/paris", title: "first", body: "one" });
    const second = insertMemoryNode(db, { botId: bot.id, path: "world/paris", title: "second", body: "two" });
    expect(searchMemoryNodes(db, "paris", { botId: bot.id }).map((n) => n.id).sort()).toEqual(
      [first.id, second.id].sort(),
    );
    db.run("UPDATE memory_nodes SET path = 'world/rome' WHERE id = ?", [first.id]);
    expect(searchMemoryNodes(db, "paris", { botId: bot.id }).map((n) => n.id)).toEqual([second.id]);
    expect(searchMemoryNodes(db, "rome", { botId: bot.id }).map((n) => n.id)).toEqual([first.id]);
    db.close();
  });

  test("CHECK constraints reject bad types and non-object JSON", () => {
    const { db, chat } = setup();
    const turn = insertTurn(db, { chatId: chat.id, provider: "mock", model: "m" });
    const message = insertMessage(db, {
      chatId: chat.id,
      turnId: turn.id,
      role: "user",
      visibility: "visible",
      status: "complete",
      blocks: [{ type: "text", text: "hi" }],
    });

    expect(() =>
      db.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, 5, 'bogus', '{}')", [message.id]),
    ).toThrow();
    expect(() =>
      db.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, 5, 'text', 'not json')", [message.id]),
    ).toThrow();
    expect(() =>
      db.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, 5, 'text', '\"str\"')", [message.id]),
    ).toThrow();
    expect(() =>
      db.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, 5, 'text', '[1]')", [message.id]),
    ).toThrow();
    expect(() =>
      db.run(
        "INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at) VALUES ('x', ?, ?, 99, 'bot', 'visible', 'complete', '')",
        [chat.id, turn.id],
      ),
    ).toThrow();
    expect(() =>
      db.run(
        "INSERT INTO turns (id, chat_id, status, provider, model, started_at) VALUES ('y', ?, 'bogus', 'p', 'm', '')",
        [chat.id],
      ),
    ).toThrow();
    db.close();
  });

  test("audit_log refuses updates and deletes", () => {
    const db = openDatabase(":memory:");
    db.run("INSERT INTO audit_log (at, actor, action) VALUES ('now', 'test', 'probe')");
    expect(() => db.run("UPDATE audit_log SET action = 'changed'")).toThrow(/append-only/);
    expect(() => db.run("DELETE FROM audit_log")).toThrow(/append-only/);
    expect(db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM audit_log").get()?.n).toBe(1);
    db.close();
  });

  test("a second running turn per chat is refused", () => {
    const { db, chat } = setup();
    insertTurn(db, { chatId: chat.id, provider: "mock", model: "m" });
    expect(() => insertTurn(db, { chatId: chat.id, provider: "mock", model: "m" })).toThrow(/UNIQUE/);
    db.close();
  });
});
