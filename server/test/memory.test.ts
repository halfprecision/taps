import { describe, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { openDatabase } from "../src/db/database.ts";
import { MIGRATIONS } from "../src/db/migrations.ts";
import { insertBot } from "../src/store/bots.ts";
import {
  countMemoryNodes,
  getMemoryNode,
  insertMemoryNode,
  listMemoryNodes,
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

function ftsContains(db: Database, word: string): { vocab: boolean; match: boolean; raw: boolean } {
  const vocab = db.query<{ term: string }, [string]>("SELECT term FROM vocab WHERE term = ?").get(word) !== null;
  const match =
    db
      .query<{ rowid: number }, [string]>("SELECT rowid FROM memory_nodes_fts WHERE memory_nodes_fts MATCH ?")
      .all(`"${word}"`).length > 0;
  const raw = db
    .query<{ block: Uint8Array }, []>("SELECT block FROM memory_nodes_fts_data")
    .all()
    .some((row) => Buffer.from(row.block).toString("latin1").includes(word));
  return { vocab, match, raw };
}

function vocabSetup(db: Database): void {
  db.run("CREATE VIRTUAL TABLE vocab USING fts5vocab(memory_nodes_fts, row)");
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

  test("update and remove keep old words out of the vocabulary, matches and raw index blocks", () => {
    const { db, botA, botB } = setup();
    vocabSetup(db);
    const node = insertMemoryNode(db, {
      botId: botA.id,
      path: "world/planetoid",
      title: "headline",
      body: "zebraquux here",
    });
    expect(node.path).toBe("world/planetoid");
    expect(ftsContains(db, "zebraquux")).toEqual({ vocab: true, match: true, raw: true });
    expect(ftsContains(db, "planetoid")).toEqual({ vocab: true, match: true, raw: true });

    updateMemoryNode(db, node.id, { body: "quartzflux here" });
    expect(ftsContains(db, "zebraquux")).toEqual({ vocab: false, match: false, raw: false });
    expect(ftsContains(db, "quartzflux")).toEqual({ vocab: true, match: true, raw: true });

    updateMemoryNode(db, node.id, { path: "world/secondpath" });
    expect(ftsContains(db, "planetoid")).toEqual({ vocab: false, match: false, raw: false });
    expect(ftsContains(db, "secondpath")).toEqual({ vocab: true, match: true, raw: true });

    removeMemoryNode(db, node.id);
    expect(ftsContains(db, "quartzflux")).toEqual({ vocab: false, match: false, raw: false });
    expect(ftsContains(db, "secondpath")).toEqual({ vocab: false, match: false, raw: false });

    insertMemoryNode(db, {
      botId: botB.id,
      path: "world/nebula",
      title: "group label",
      body: "quasarflux here",
    });
    expect(ftsContains(db, "quasarflux")).toEqual({ vocab: true, match: true, raw: true });
    expect(ftsContains(db, "nebula")).toEqual({ vocab: true, match: true, raw: true });
    db.run("DELETE FROM bots WHERE id = ?", [botB.id]);
    expect(ftsContains(db, "quasarflux")).toEqual({ vocab: false, match: false, raw: false });
    expect(ftsContains(db, "nebula")).toEqual({ vocab: false, match: false, raw: false });
    db.close();
  });

  test("a row that existed before migration 3 is removed from the index too", () => {
    const dir = mkdtempSync(join(tmpdir(), "taps-memory-"));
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
        ["legacy_bot", "Legacy", "", "mock", "m", "2024-01-01T00:00:00.000Z", "2024-01-01T00:00:00.000Z"],
      );
      hand.run(
        "INSERT INTO memory_nodes (id, bot_id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
        ["legacy_node", "legacy_bot", "old headline", "legacyword remains", "2024-01-01T00:00:00.000Z", "2024-01-01T00:00:00.000Z"],
      );
      hand.close();

      const db = openDatabase(path);
      vocabSetup(db);
      expect(ftsContains(db, "legacyword")).toEqual({ vocab: true, match: true, raw: true });
      updateMemoryNode(db, "legacy_node", { path: "world/zenith", body: "quartzring remains" });
      expect(ftsContains(db, "legacyword")).toEqual({ vocab: false, match: false, raw: false });
      expect(ftsContains(db, "quartzring")).toEqual({ vocab: true, match: true, raw: true });
      expect(ftsContains(db, "zenith")).toEqual({ vocab: true, match: true, raw: true });
      expect(removeMemoryNode(db, "legacy_node")).toBe(true);
      expect(ftsContains(db, "quartzring")).toEqual({ vocab: false, match: false, raw: false });
      expect(ftsContains(db, "zenith")).toEqual({ vocab: false, match: false, raw: false });
      db.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  test("search ranks a title hit above a body hit and finds path words", () => {
    const { db, botA } = setup();
    const titleHit = insertMemoryNode(db, { botId: botA.id, title: "quartz", body: "plain words only" });
    const bodyHit = insertMemoryNode(db, { botId: botA.id, title: "plain title", body: "quartz inside" });
    const pathHit = insertMemoryNode(db, {
      botId: botA.id,
      path: "world/quartz",
      title: "another title",
      body: "different words",
    });
    const found = searchMemoryNodes(db, "quartz", { botId: botA.id });
    expect(found[0]?.id).toBe(titleHit.id);
    expect(found.map((n) => n.id).sort()).toEqual([titleHit.id, bodyHit.id, pathHit.id].sort());
    expect(searchMemoryNodes(db, "paris", { botId: botA.id })).toEqual([]);
    db.close();
  });

  test("edge queries never raise and return the right result in both match modes", () => {
    const { db, botA } = setup();
    const node = insertMemoryNode(db, {
      botId: botA.id,
      title: "edge words",
      body: 'quote unclosed AND OR NOT NEAR(a b) title:x alpha',
    });
    const cases: { query: string; all: number; any: number }[] = [
      { query: '"quote"', all: 1, any: 1 },
      { query: '"unclosed', all: 1, any: 1 },
      { query: "AND OR NOT NEAR", all: 1, any: 1 },
      { query: "NEAR(a b)", all: 1, any: 1 },
      { query: "title:x", all: 1, any: 1 },
      { query: "*", all: 0, any: 0 },
      { query: "-", all: 0, any: 0 },
      { query: "(", all: 0, any: 0 },
      { query: ")", all: 0, any: 0 },
      { query: "^", all: 0, any: 0 },
      { query: "alpha\0missing", all: 0, any: 1 },
      { query: `alpha ${Array(249).fill("missing").join(" ")}`, all: 0, any: 1 },
    ];
    for (const item of cases) {
      expect(searchMemoryNodes(db, item.query, { botId: botA.id, match: "all" }).map((n) => n.id), item.query).toEqual(
        item.all === 1 ? [node.id] : [],
      );
      expect(searchMemoryNodes(db, item.query, { botId: botA.id, match: "any" }).map((n) => n.id), item.query).toEqual(
        item.any === 1 ? [node.id] : [],
      );
    }
    // A long query of only missing terms also never raises.
    const missing = Array(250).fill("missingword").join(" ");
    expect(() => searchMemoryNodes(db, missing, { botId: botA.id, match: "all" })).not.toThrow();
    expect(searchMemoryNodes(db, missing, { botId: botA.id, match: "any" })).toEqual([]);
    db.close();
  });

  test("path filters use exact paths and below ranges, not LIKE wildcards", () => {
    const { db, botA } = setup();
    const paths = ["world", "world/paris", "world/sub/deep", "worldwide/x", "world-x/y", "a_b/c", "axb/c"];
    const idsByPath = new Map<string, string>();
    for (const path of paths) {
      idsByPath.set(path, insertMemoryNode(db, { botId: botA.id, path, title: path, body: "same words" }).id);
    }
    const listedPaths = (filter: Parameters<typeof listMemoryNodes>[1]["path"]): string[] =>
      listMemoryNodes(db, { botId: botA.id, path: filter, limit: 50 }).map((n) => n.path).sort();
    expect(listedPaths({ kind: "exact", path: "world" })).toEqual(["world"]);
    expect(listedPaths({ kind: "below", prefix: "world" })).toEqual(["world/paris", "world/sub/deep"]);
    expect(listedPaths({ kind: "exact", path: "a_b/c" })).toEqual(["a_b/c"]);
    expect(listedPaths({ kind: "below", prefix: "a_b" })).toEqual(["a_b/c"]);
    expect(listedPaths({ kind: "below", prefix: "axb" })).toEqual(["axb/c"]);

    const searchedPaths = (filter: Parameters<typeof searchMemoryNodes>[2]["path"]): string[] =>
      searchMemoryNodes(db, "words", { botId: botA.id, path: filter, match: "all" }).map((n) => n.path).sort();
    expect(searchedPaths({ kind: "below", prefix: "world" })).toEqual(["world/paris", "world/sub/deep"]);
    expect(searchedPaths({ kind: "below", prefix: "a_b" })).toEqual(["a_b/c"]);
    expect(countMemoryNodes(db, { botId: botA.id, path: { kind: "exact", path: "world" } })).toBe(1);
    expect(countMemoryNodes(db, { botId: botA.id, path: { kind: "below", prefix: "world" } })).toBe(2);
    expect(countMemoryNodes(db, { botId: botA.id, path: { kind: "exact", path: "axb/c" } })).toBe(1);
    db.close();
  });

  test("filters apply before the limit, and listing and counting respect bot scoping", () => {
    const { db, botA, botB } = setup();
    const olderWorld = insertMemoryNode(db, { botId: botA.id, path: "world/x", title: "old world", body: "sharedword" });
    const newestOwn = insertMemoryNode(db, { botId: botA.id, path: "notes", title: "new own", body: "sharedword" });
    const newestOther = insertMemoryNode(db, { botId: botB.id, path: "world/x", title: "new other", body: "sharedword" });
    const shared = insertMemoryNode(db, { botId: null, path: "world/y", title: "shared", body: "sharedword" });
    db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-01T00:00:00.000Z", olderWorld.id]);
    db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-02T00:00:00.000Z", newestOwn.id]);
    db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-03T00:00:00.000Z", newestOther.id]);
    db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-04T00:00:00.000Z", shared.id]);

    const limited = listMemoryNodes(db, { botId: botA.id, path: { kind: "exact", path: "world/x" }, limit: 1 });
    expect(limited.map((n) => n.id)).toEqual([olderWorld.id]);
    const searched = searchMemoryNodes(db, "sharedword", {
      botId: botA.id,
      path: { kind: "exact", path: "world/x" },
      limit: 1,
    });
    expect(searched.map((n) => n.id)).toEqual([olderWorld.id]);

    expect(listMemoryNodes(db, { botId: botA.id, limit: 10 }).map((n) => n.id)).toEqual([
      shared.id,
      newestOwn.id,
      olderWorld.id,
    ]);
    expect(countMemoryNodes(db, { botId: botA.id })).toBe(3);
    expect(countMemoryNodes(db, { botId: botB.id })).toBe(2);
    expect(countMemoryNodes(db)).toBe(4);
    expect(listMemoryNodes(db, { limit: 10 }).map((n) => n.id)).toEqual([
      shared.id,
      newestOther.id,
      newestOwn.id,
      olderWorld.id,
    ]);
    expect(searchMemoryNodes(db, "sharedword", {}).map((n) => n.id).sort()).toEqual(
      [olderWorld.id, newestOwn.id, newestOther.id, shared.id].sort(),
    );
    expect(searchMemoryNodes(db, "sharedword", { botId: botB.id }).map((n) => n.id).sort()).toEqual(
      [newestOther.id, shared.id].sort(),
    );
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
