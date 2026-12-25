import { describe, expect, test } from "bun:test";
import { openDatabase } from "../src/db/database.ts";
import { insertBot } from "../src/store/bots.ts";
import {
  getMemoryNode,
  insertMemoryNode,
  removeMemoryNode,
  searchMemoryNodes,
  updateMemoryNode,
} from "../src/store/memory.ts";

function setup() {
  const db = openDatabase(":memory:");
  const botA = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
  const botB = insertBot(db, { name: "B", instructions: "", provider: "mock", model: "m" });
  return { db, botA, botB };
}

describe("memory store", () => {
  test("create, get, update, remove", () => {
    const { db, botA } = setup();
    const node = insertMemoryNode(db, { botId: botA.id, title: "title", body: "body" });
    expect(getMemoryNode(db, node.id)).toEqual(node);
    const updated = updateMemoryNode(db, node.id, { body: "new body" });
    expect(updated?.body).toBe("new body");
    expect(updated?.title).toBe("title");
    expect(removeMemoryNode(db, node.id)).toBe(true);
    expect(getMemoryNode(db, node.id)).toBeNull();
    expect(removeMemoryNode(db, node.id)).toBe(false);
    db.close();
  });

  test("search handles quotes and FTS syntax without raising", () => {
    const { db, botA } = setup();
    const node = insertMemoryNode(db, { botId: botA.id, title: "greeting", body: 'she said "hello" and waved' });

    expect(searchMemoryNodes(db, "hello", { botId: botA.id }).map((n) => n.id)).toEqual([node.id]);
    expect(searchMemoryNodes(db, 'said "hello"', { botId: botA.id }).map((n) => n.id)).toEqual([node.id]);
    expect(searchMemoryNodes(db, "AND", { botId: botA.id }).map((n) => n.id)).toEqual([node.id]);
    expect(searchMemoryNodes(db, "hello AND waved", { botId: botA.id }).map((n) => n.id)).toEqual([node.id]);
    expect(searchMemoryNodes(db, "hello missing", { botId: botA.id })).toEqual([]);
    // No letter or digit: matches nothing, never raises.
    expect(searchMemoryNodes(db, "*", { botId: botA.id })).toEqual([]);
    expect(searchMemoryNodes(db, "-", { botId: botA.id })).toEqual([]);
    expect(searchMemoryNodes(db, "", { botId: botA.id })).toEqual([]);
    expect(searchMemoryNodes(db, "   ", { botId: botA.id })).toEqual([]);
    for (const query of ["hello *", "hello -", "hello \0 waved"]) {
      expect(searchMemoryNodes(db, query, { botId: botA.id }).map((n) => n.id)).toEqual([node.id]);
    }
    expect(() => searchMemoryNodes(db, '"unclosed', { botId: botA.id })).not.toThrow();
    db.close();
  });

  test("search is scoped to the bot plus shared nodes", () => {
    const { db, botA, botB } = setup();
    const alpha = insertMemoryNode(db, { botId: botA.id, title: "alpha", body: "only for a" });
    const beta = insertMemoryNode(db, { botId: botB.id, title: "beta", body: "only for b" });
    const shared = insertMemoryNode(db, { botId: null, title: "gamma", body: "shared knowledge" });

    expect(searchMemoryNodes(db, "alpha", { botId: botA.id }).map((n) => n.id)).toEqual([alpha.id]);
    expect(searchMemoryNodes(db, "beta", { botId: botA.id })).toEqual([]);
    expect(searchMemoryNodes(db, "beta", { botId: botB.id }).map((n) => n.id)).toEqual([beta.id]);
    expect(searchMemoryNodes(db, "gamma", { botId: botA.id }).map((n) => n.id)).toEqual([shared.id]);
    expect(searchMemoryNodes(db, "gamma", { botId: botB.id }).map((n) => n.id)).toEqual([shared.id]);
    expect(searchMemoryNodes(db, "knowledge", { botId: botA.id, limit: 1 })).toHaveLength(1);
    db.close();
  });
});
