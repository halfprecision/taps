import { describe, expect, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { openDatabase } from "../src/db/database.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { insertMemoryNode, updateMemoryNode } from "../src/store/memory.ts";
import { insertMessage } from "../src/store/messages.ts";
import { insertPage, removePage, updatePage } from "../src/store/pages.ts";
import { globalSearch, buildFtsQuery, SEARCH_TYPES } from "../src/store/search.ts";
import { insertTask, removeTask } from "../src/store/tasks.ts";
import { insertTurn } from "../src/store/turns.ts";

function setup() {
  const db = openDatabase(":memory:");
  const bot = insertBot(db, { name: "Bot", instructions: "", provider: "mock", model: "m" });
  const chat = insertChat(db, { botId: bot.id, title: "Main chat" });
  const turn = insertTurn(db, { chatId: chat.id, provider: "mock", model: "m" });
  const addMessage = (
    blocks: Parameters<typeof insertMessage>[1]["blocks"],
    visibility: "visible" | "internal" = "visible",
  ) =>
    insertMessage(db, {
      chatId: chat.id,
      turnId: turn.id,
      role: "assistant",
      visibility,
      status: "complete",
      blocks,
    });
  return { db, bot, chat, turn, addMessage };
}

const FTS_TABLES = [
  "chats_fts",
  "pages_fts",
  "tasks_fts",
  "message_blocks_fts",
  "memory_nodes_fts",
] as const;

function expectIntegrity(db: Database): void {
  for (const table of FTS_TABLES) {
    expect(() => db.run(`INSERT INTO ${table} (${table}) VALUES ('integrity-check')`), table).not.toThrow();
  }
}

function rawIndexContains(db: Database, table: string, token: string): boolean {
  return db
    .query<{ block: Uint8Array }, []>(`SELECT block FROM ${table}_data`)
    .all()
    .some((row) => Buffer.from(row.block).toString("latin1").includes(token));
}

describe("search query sanitization", () => {
  test("buildFtsQuery quotes terms, doubles quotes, prefixes and ANDs", () => {
    expect(buildFtsQuery("")).toBeNull();
    expect(buildFtsQuery("   ")).toBeNull();
    expect(buildFtsQuery("\0\0")).toBeNull();
    expect(buildFtsQuery("--- *** ???")).toBeNull();
    expect(buildFtsQuery("hello")).toBe('"hello"*');
    expect(buildFtsQuery('  say "hi"  ')).toBe('"say"* AND """hi"""*');
    expect(buildFtsQuery("foo-bar baz")).toBe('"foo-bar"* AND "baz"*');
    expect(buildFtsQuery("AND OR NOT NEAR")).toBe('"AND"* AND "OR"* AND "NOT"* AND "NEAR"*');
    expect(buildFtsQuery("café 東京")).toBe('"café"* AND "東京"*');
  });

  test("arbitrary punctuation, operators, NUL bytes and Unicode never throw", () => {
    const { db, addMessage, bot } = setup();
    addMessage([{ type: "text", text: 'hello "quoted" café 東京 🚀' }]);
    insertPage(db, {
      botId: bot.id,
      title: "Parens (and) colons: title",
      summary: "AND OR NEAR",
      contentType: "markdown",
      content: "content-stuff *stars*",
      author: "user",
    });
    const queries = [
      "",
      "   ",
      '"',
      '"""',
      "-foo",
      "*",
      "foo*",
      "AND",
      "OR",
      "NOT",
      "NEAR",
      "hello AND",
      "(hello)",
      "title:hello",
      "a\0b",
      "hello\0world",
      "--- *** ???",
      "🚀🎉",
      "é",
      "café",
      "東京",
      "hello\"quote",
      "(((",
      "\\",
      "%_",
      "^hello",
      "-hello",
      "hello:world",
    ];
    for (const query of queries) {
      expect(() => globalSearch(db, query), JSON.stringify(query)).not.toThrow();
      expect(() => globalSearch(db, query, { types: [...SEARCH_TYPES], limit: 50 })).not.toThrow();
    }
    expect(globalSearch(db, "café").map((item) => item.type)).toContain("message");
    expect(globalSearch(db, "東京").map((item) => item.type)).toContain("message");
    expect(globalSearch(db, "--- *** ???")).toEqual([]);
    expect(globalSearch(db, "")).toEqual([]);
    db.close();
  });
});

describe("global search ranking, outputs and filtering", () => {
  test("returns typed results with target ids, snippets and ordering for all five types", () => {
    const { db, bot, chat, addMessage } = setup();
    db.run("UPDATE chats SET title = ?, updated_at = ? WHERE id = ?", [
      "Launch planning chat",
      "2025-01-01T00:00:00.000Z",
      chat.id,
    ]);
    const message = addMessage([{ type: "text", text: "Plan the launch party carefully" }]);
    const page = insertPage(db, {
      botId: bot.id,
      chatId: chat.id,
      title: "Launch plan",
      summary: "Short summary",
      contentType: "markdown",
      content: "Detailed launch content",
      author: "assistant",
    });
    const task = insertTask(db, { botId: bot.id, chatId: chat.id, title: "Prepare launch", prompt: "Do launch prep" });
    db.run(
      "UPDATE tasks SET summary = ?, result = ?, updated_at = ? WHERE id = ?",
      ["Launch summary", "Launch result", "2025-02-01T00:00:00.000Z", task.id],
    );
    const memory = insertMemoryNode(db, {
      botId: bot.id,
      title: "Launch memory",
      body: "Remember launch details",
      sourceChatId: chat.id,
      sourceMessageId: message.id,
      now: "2025-03-01T00:00:00.000Z",
    });

    const results = globalSearch(db, "launch", { limit: 50, now: "2025-06-01T00:00:00.000Z" });
    const byType = new Map(results.map((item) => [item.type, item]));
    expect(byType.get("chat")).toMatchObject({
      type: "chat",
      id: chat.id,
      title: "Launch planning chat",
      updatedAt: "2025-01-01T00:00:00.000Z",
      chatId: chat.id,
      messageId: null,
      pageId: null,
      taskId: null,
      memoryId: null,
    });
    expect(byType.get("message")).toMatchObject({
      type: "message",
      id: message.id,
      title: "Launch planning chat",
      chatId: chat.id,
      messageId: message.id,
      pageId: null,
      taskId: null,
      memoryId: null,
    });
    expect(byType.get("message")?.updatedAt).toBeTruthy();
    expect(byType.get("page")).toMatchObject({
      type: "page",
      id: page.id,
      title: "Launch plan",
      chatId: chat.id,
      pageId: page.id,
      messageId: null,
      taskId: null,
      memoryId: null,
    });
    expect(byType.get("task")).toMatchObject({
      type: "task",
      id: task.id,
      title: "Prepare launch",
      updatedAt: "2025-02-01T00:00:00.000Z",
      chatId: chat.id,
      taskId: task.id,
      pageId: null,
      messageId: null,
      memoryId: null,
    });
    expect(byType.get("memory")).toMatchObject({
      type: "memory",
      id: memory.id,
      title: "Launch memory",
      updatedAt: "2025-03-01T00:00:00.000Z",
      chatId: chat.id,
      messageId: message.id,
      memoryId: memory.id,
      pageId: null,
      taskId: null,
    });
    for (const item of results) {
      expect(item.snippet).not.toMatch(/<[^>]+>/);
      expect(item.snippet.length).toBeLessThanOrEqual(201);
      expect(item.snippet).not.toMatch(/\s{2,}/);
    }
    expect(byType.get("message")?.snippet?.toLowerCase()).toContain("plan the launch");
    expect(byType.get("page")?.snippet?.toLowerCase()).toContain("launch");
    expect(byType.get("memory")?.snippet?.toLowerCase()).toContain("launch");

    // Single type returns only that type.
    expect(globalSearch(db, "launch", { types: ["pages"], limit: 50, now: "2025-06-01T00:00:00.000Z" })).toEqual([
      expect.objectContaining({ type: "page", id: page.id }),
    ]);
    db.close();
  });

  test("ranks titles above body text and confirmed memories before inferred ties", () => {
    const { db, bot } = setup();
    const contentPage = insertPage(db, {
      botId: bot.id,
      title: "Unrelated",
      contentType: "markdown",
      content: "zephyr appears only in content",
      author: "user",
    });
    const titlePage = insertPage(db, {
      botId: bot.id,
      title: "Zephyr title",
      contentType: "markdown",
      content: "nothing here",
      author: "user",
    });
    const pageResults = globalSearch(db, "zephyr", { types: ["pages"], now: "2025-06-01T00:00:00.000Z" });
    expect(pageResults.map((item) => item.id)).toEqual([titlePage.id, contentPage.id]);

    const salesTask = insertTask(db, {
      botId: bot.id,
      title: "Zephyr task",
      prompt: "do zephyr things",
    });
    db.run("UPDATE tasks SET summary = 'summary zephyr' WHERE id = ?", [salesTask.id]);
    const idleTask = insertTask(db, { botId: bot.id, title: "Other task", prompt: "do other things" });
    db.run("UPDATE tasks SET result = 'some zephyr result' WHERE id = ?", [idleTask.id]);
    const taskResults = globalSearch(db, "zephyr", { types: ["tasks"], now: "2025-06-01T00:00:00.000Z" });
    expect(taskResults.map((item) => item.id)).toEqual([salesTask.id, idleTask.id]);

    const inferred = insertMemoryNode(db, {
      botId: bot.id,
      title: "Zephyr remembered",
      body: "zephyr body",
      confidence: "inferred",
      now: "2025-05-01T00:00:00.000Z",
    });
    const confirmed = insertMemoryNode(db, {
      botId: bot.id,
      title: "Zephyr remembered",
      body: "zephyr body",
      confidence: "confirmed",
      now: "2025-01-01T00:00:00.000Z",
    });
    const memoryResults = globalSearch(db, "zephyr", { types: ["memories"], now: "2025-06-01T00:00:00.000Z" });
    expect(memoryResults.map((item) => item.id)).toEqual([confirmed.id, inferred.id]);
    db.close();
  });

  test("denies duplicate message ids for multiple matching blocks and keeps the best block snippet", () => {
    const { db, addMessage } = setup();
    const message = addMessage([
      { type: "text", text: "needle first block with extras" },
      { type: "text", text: "needle" },
    ]);
    const results = globalSearch(db, "needle", { types: ["messages"] });
    expect(results).toHaveLength(1);
    expect(results[0]?.id).toBe(message.id);
    expect(results[0]?.snippet).toContain("needle");
    db.close();
  });

  test("interleaves fairly so a high-volume type does not crowd out others", () => {
    const { db, bot, chat, addMessage } = setup();
    db.run("UPDATE chats SET title = ? WHERE id = ?", ["needle chat", chat.id]);
    for (let index = 0; index < 25; index += 1) {
      addMessage([{ type: "text", text: `needle message ${index}` }]);
    }
    const page = insertPage(db, {
      botId: bot.id,
      title: "needle page",
      contentType: "markdown",
      content: "body",
      author: "user",
    });
    const task = insertTask(db, { botId: bot.id, title: "needle task", prompt: "prompt" });
    const memory = insertMemoryNode(db, { botId: bot.id, title: "needle memory", body: "body" });
    const results = globalSearch(db, "needle", { limit: 8, now: "2025-06-01T00:00:00.000Z" });
    expect(results).toHaveLength(8);
    expect(results.map((item) => item.type)).toContain("chat");
    expect(results.map((item) => item.type)).toContain("message");
    expect(results.map((item) => item.type)).toContain("page");
    expect(results.map((item) => item.type)).toContain("task");
    expect(results.map((item) => item.type)).toContain("memory");
    expect(results.filter((item) => item.type === "message").length).toBeLessThan(8);
    expect(results.map((item) => item.id)).toContain(page.id);
    expect(results.map((item) => item.id)).toContain(task.id);
    expect(results.map((item) => item.id)).toContain(memory.id);

    // Single requested type is returned directly up to limit.
    const messages = globalSearch(db, "needle", { types: ["messages"], limit: 5 });
    expect(messages).toHaveLength(5);
    expect(messages.every((item) => item.type === "message")).toBe(true);
    db.close();
  });

  test("excludes internal messages, non-text blocks, archived/expired/secret memories and vault items", () => {
    const { db, bot, chat, addMessage } = setup();
    const visible = addMessage([{ type: "text", text: "publictoken visible" }]);
    const internal = addMessage([{ type: "text", text: "internalonlytoken secret" }], "internal");
    addMessage([
      { type: "text", text: "ordinary visible text" },
      {
        type: "tool_call",
        callId: "c1",
        name: "tool",
        arguments: { hidden: "toolcalltoken" },
      },
      {
        type: "tool_result",
        callId: "c1",
        name: "tool",
        ok: true,
        output: "toolresulttoken",
      },
      { type: "status", state: "working", text: "statustoken" },
      { type: "approval", approvalId: "a1", title: "approvaltoken", state: "pending" },
      {
        type: "image",
        attachmentId: "att1",
        mimeType: "image/png",
        filename: "imagetoken.png",
        sizeBytes: 1,
      },
      {
        type: "file",
        attachmentId: "att2",
        mimeType: "text/plain",
        filename: "filetoken.txt",
        sizeBytes: 1,
      },
    ]);
    insertMemoryNode(db, {
      botId: bot.id,
      title: "archivedtoken memory",
      body: "archivedtoken body",
      status: "archived",
      archivedAt: "2025-01-01T00:00:00.000Z",
      archiveReason: "manual",
    });
    insertMemoryNode(db, {
      botId: bot.id,
      title: "expiredtoken memory",
      body: "expiredtoken body",
      expiresAt: "2025-01-01T00:00:00.000Z",
    });
    insertMemoryNode(db, {
      botId: bot.id,
      title: "secretbearing token",
      body: ["secretbearing", ["sk", "abcdefghijklmnop"].join("-")].join(" "),
    });
    db.run(
      "INSERT INTO vault_items (id, name, ciphertext, nonce, key_id, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
      [
        "vault1",
        "vaulttoken item",
        new TextEncoder().encode("vaulttoken ciphertext"),
        new Uint8Array([1, 2]),
        "key",
        "2025-01-01T00:00:00.000Z",
        "2025-01-01T00:00:00.000Z",
      ],
    );

    const now = "2025-06-01T00:00:00.000Z";
    expect(globalSearch(db, "publictoken", { now }).map((item) => item.id)).toEqual([visible.id]);
    expect(globalSearch(db, "internalonlytoken", { now })).toEqual([]);
    for (const token of [
      "toolcalltoken",
      "toolresulttoken",
      "statustoken",
      "approvaltoken",
      "imagetoken",
      "filetoken",
      "archivedtoken",
      "expiredtoken",
      "secretbearing",
      "vaulttoken",
    ]) {
      expect(globalSearch(db, token, { now }), token).toEqual([]);
    }
    // The same expiring memory is visible before its expiry.
    expect(globalSearch(db, "expiredtoken", { now: "2024-01-01T00:00:00.000Z" })).toEqual([
      expect.objectContaining({ type: "memory", title: "expiredtoken memory" }),
    ]);
    // Internal messages are not exposed when toggled back to visible, then are indexed.
    db.run("UPDATE messages SET visibility = 'visible' WHERE id = ?", [internal.id]);
    expect(globalSearch(db, "internalonlytoken", { now }).map((item) => item.id)).toEqual([internal.id]);
    db.run("UPDATE messages SET visibility = 'internal' WHERE id = ?", [internal.id]);
    expect(globalSearch(db, "internalonlytoken", { now })).toEqual([]);
    expect(db.query("SELECT COUNT(*) AS n FROM chats WHERE id = ?").get(chat.id)).toEqual({ n: 1 });
    db.close();
  });
});

describe("global search index synchronization", () => {
  test("chat, page, task, block and memory inserts, updates and deletes stay in sync and scrub text", () => {
    const { db, bot, chat, addMessage } = setup();

    db.run("UPDATE chats SET title = 'syncchat oldchattoken' WHERE id = ?", [chat.id]);
    expect(globalSearch(db, "oldchattoken", { types: ["chats"] })).toHaveLength(1);
    expect(rawIndexContains(db, "chats_fts", "oldchattoken")).toBe(true);
    db.run("UPDATE chats SET title = 'syncchat newchattoken' WHERE id = ?", [chat.id]);
    expect(globalSearch(db, "oldchattoken", { types: ["chats"] })).toEqual([]);
    expect(globalSearch(db, "newchattoken", { types: ["chats"] }).map((item) => item.id)).toEqual([chat.id]);
    expect(rawIndexContains(db, "chats_fts", "oldchattoken")).toBe(false);

    const message = addMessage([{ type: "text", text: "syncmessage oldblocktoken" }]);
    expect(globalSearch(db, "oldblocktoken", { types: ["messages"] }).map((item) => item.id)).toEqual([
      message.id,
    ]);
    db.run("UPDATE message_blocks SET data = ? WHERE message_id = ? AND position = 0", [
      JSON.stringify({ text: "syncmessage newblocktoken" }),
      message.id,
    ]);
    expect(globalSearch(db, "oldblocktoken", { types: ["messages"] })).toEqual([]);
    expect(globalSearch(db, "newblocktoken", { types: ["messages"] }).map((item) => item.id)).toEqual([
      message.id,
    ]);
    expect(rawIndexContains(db, "message_blocks_fts", "oldblocktoken")).toBe(false);

    const page = insertPage(db, {
      botId: bot.id,
      title: "syncpage oldpagetitle",
      summary: "oldpagesummary",
      contentType: "markdown",
      content: "oldpagecontent",
      author: "user",
    });
    expect(globalSearch(db, "oldpagetitle", { types: ["pages"] })).toHaveLength(1);
    expect(globalSearch(db, "oldpagesummary", { types: ["pages"] })).toHaveLength(1);
    expect(globalSearch(db, "oldpagecontent", { types: ["pages"] })).toHaveLength(1);
    const updatedPage = updatePage(
      db,
      page.id,
      { title: "syncpage newpagetitle", summary: "newpagesummary", content: "newpagecontent" },
      { author: "user" },
    );
    expect(updatedPage.kind).toBe("updated");
    for (const token of ["oldpagetitle", "oldpagesummary", "oldpagecontent"]) {
      expect(globalSearch(db, token, { types: ["pages"] }), token).toEqual([]);
    }
    expect(globalSearch(db, "newpagetitle", { types: ["pages"] })).toHaveLength(1);
    expect(globalSearch(db, "newpagesummary", { types: ["pages"] })).toHaveLength(1);
    expect(globalSearch(db, "newpagecontent", { types: ["pages"] })).toHaveLength(1);
    expect(removePage(db, page.id)).toBe(true);
    expect(globalSearch(db, "newpagetitle", { types: ["pages"] })).toEqual([]);
    expect(rawIndexContains(db, "pages_fts", "newpagetitle")).toBe(false);

    const task = insertTask(db, {
      botId: bot.id,
      title: "synctask oldtasktitle",
      prompt: "oldtaskprompt",
    });
    db.run("UPDATE tasks SET summary = 'oldtasksummary', result = 'oldtaskresult' WHERE id = ?", [task.id]);
    for (const token of ["oldtasktitle", "oldtaskprompt", "oldtasksummary", "oldtaskresult"]) {
      expect(globalSearch(db, token, { types: ["tasks"] }), token).toHaveLength(1);
    }
    db.run(
      "UPDATE tasks SET title = 'synctask newtasktitle', prompt = 'newtaskprompt', summary = 'newtasksummary', result = 'newtaskresult', status = 'completed' WHERE id = ?",
      [task.id],
    );
    for (const token of ["oldtasktitle", "oldtaskprompt", "oldtasksummary", "oldtaskresult"]) {
      expect(globalSearch(db, token, { types: ["tasks"] }), token).toEqual([]);
    }
    for (const token of ["newtasktitle", "newtaskprompt", "newtasksummary", "newtaskresult"]) {
      expect(globalSearch(db, token, { types: ["tasks"] }), token).toHaveLength(1);
    }
    expect(removeTask(db, task.id)).toBe(true);
    expect(globalSearch(db, "newtasktitle", { types: ["tasks"] })).toEqual([]);
    expect(rawIndexContains(db, "tasks_fts", "newtasktitle")).toBe(false);

    const memory = insertMemoryNode(db, {
      botId: bot.id,
      title: "zebratitle",
      body: "quartzbody",
    });
    expect(globalSearch(db, "zebratitle", { types: ["memories"] })).toHaveLength(1);
    expect(rawIndexContains(db, "memory_nodes_fts", "zebratitle")).toBe(true);
    updateMemoryNode(db, memory.id, { title: "novatitle", body: "orionbody" });
    expect(globalSearch(db, "zebratitle", { types: ["memories"] })).toEqual([]);
    expect(globalSearch(db, "novatitle", { types: ["memories"] })).toHaveLength(1);
    expect(rawIndexContains(db, "memory_nodes_fts", "zebratitle")).toBe(false);

    db.run("DELETE FROM message_blocks WHERE message_id = ? AND position = 0", [message.id]);
    expect(globalSearch(db, "newblocktoken", { types: ["messages"] })).toEqual([]);
    expect(rawIndexContains(db, "message_blocks_fts", "newblocktoken")).toBe(false);

    db.run("DELETE FROM memory_nodes WHERE id = ?", [memory.id]);
    expect(globalSearch(db, "novatitle", { types: ["memories"] })).toEqual([]);
    expect(rawIndexContains(db, "memory_nodes_fts", "novatitle")).toBe(false);
    expectIntegrity(db);
    db.close();
  });

  test("cascade deletes from bots and chats scrub all search indexes", () => {
    const { db, bot, chat, addMessage } = setup();
    db.run("UPDATE chats SET title = 'cascadechattoken' WHERE id = ?", [chat.id]);
    const message = addMessage([{ type: "text", text: "cascadeblocktoken" }]);
    insertPage(db, {
      botId: bot.id,
      chatId: chat.id,
      title: "cascadepagetoken",
      contentType: "markdown",
      content: "cascade page content",
      author: "user",
    });
    insertTask(db, { botId: bot.id, chatId: chat.id, title: "cascadetasktoken", prompt: "cascade prompt" });
    insertMemoryNode(db, { botId: bot.id, title: "cascadememorytoken", body: "cascade body" });

    // Deleting a chat cascades messages/blocks and nulls page/task chat ids; pages, tasks and memories remain.
    db.run("DELETE FROM chats WHERE id = ?", [chat.id]);
    expect(globalSearch(db, "cascadechattoken", { types: ["chats"] })).toEqual([]);
    expect(globalSearch(db, "cascadeblocktoken", { types: ["messages"] })).toEqual([]);
    expect(globalSearch(db, "cascadepagetoken", { types: ["pages"] })).toHaveLength(1);
    expect(globalSearch(db, "cascadetasktoken", { types: ["tasks"] })).toHaveLength(1);
    expect(globalSearch(db, "cascadememorytoken", { types: ["memories"] })).toHaveLength(1);
    expect(db.query("SELECT COUNT(*) AS n FROM messages WHERE id = ?").get(message.id)).toEqual({ n: 0 });
    expect(db.query("PRAGMA foreign_key_check").all()).toEqual([]);
    expectIntegrity(db);

    // Deleting the bot cascades pages, tasks and memories and scrubs their index entries.
    db.run("DELETE FROM bots WHERE id = ?", [bot.id]);
    for (const [token, type] of [
      ["cascadepagetoken", "pages"],
      ["cascadetasktoken", "tasks"],
      ["cascadememorytoken", "memories"],
    ] as const) {
      expect(globalSearch(db, token, { types: [type] }), token).toEqual([]);
    }
    for (const table of FTS_TABLES) {
      expect(db.query(`SELECT COUNT(*) AS n FROM ${table}`).get(), table).toEqual({ n: 0 });
    }
    for (const token of [
      "cascadechattoken",
      "cascadeblocktoken",
      "cascadepagetoken",
      "cascadetasktoken",
      "cascadememorytoken",
    ]) {
      const table =
        token === "cascadechattoken"
          ? "chats_fts"
          : token === "cascadeblocktoken"
            ? "message_blocks_fts"
            : token === "cascadepagetoken"
              ? "pages_fts"
              : token === "cascadetasktoken"
                ? "tasks_fts"
                : "memory_nodes_fts";
      expect(rawIndexContains(db, table, token), token).toBe(false);
    }
    expect(db.query("PRAGMA foreign_key_check").all()).toEqual([]);
    expectIntegrity(db);
    db.close();
  });
});
