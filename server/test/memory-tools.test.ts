import { describe, expect, test } from "bun:test";
import { openDatabase } from "../src/db/database.ts";
import { insertBot } from "../src/store/bots.ts";
import {
  countMemoryNodes,
  getMemoryNode,
  insertMemoryNode,
  listMemoryNodes,
} from "../src/store/memory.ts";
import {
  MEMORY_TOOLS,
  isMemoryTool,
  runMemoryTool,
  type MemoryToolResult,
} from "../src/turns/memory-tools.ts";

function setup() {
  const db = openDatabase(":memory:");
  const botA = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
  const botB = insertBot(db, { name: "B", instructions: "", provider: "mock", model: "m" });
  return { db, botA, botB };
}

function run(db: ReturnType<typeof openDatabase>, botId: string, name: string, args: unknown): MemoryToolResult {
  const raw = typeof args === "string" ? args : JSON.stringify(args);
  return runMemoryTool(db, botId, name, raw);
}

function expectFailure(result: MemoryToolResult, fragment?: string): void {
  expect(result.ok).toBe(false);
  expect(result.output.startsWith("error: ")).toBe(true);
  if (fragment !== undefined) expect(result.output).toContain(fragment);
}

describe("memory tool definitions", () => {
  test("expose two flat schemas with descriptions on every field", () => {
    expect(MEMORY_TOOLS.map((tool) => tool.name)).toEqual(["recall_memory", "update_memory"]);
    expect(isMemoryTool("recall_memory")).toBe(true);
    expect(isMemoryTool("update_memory")).toBe(true);
    expect(isMemoryTool("send_message")).toBe(false);
    expect(isMemoryTool("other")).toBe(false);
    for (const tool of MEMORY_TOOLS) {
      const schema = tool.parameters;
      expect(schema["type"]).toBe("object");
      expect(schema["additionalProperties"]).toBe(false);
      expect("oneOf" in schema).toBe(false);
      const properties = schema["properties"] as Record<string, Record<string, unknown>>;
      expect(Object.keys(properties).length).toBeGreaterThan(0);
      for (const property of Object.values(properties)) {
        expect(typeof property["description"]).toBe("string");
        expect((property["description"] as string).length).toBeGreaterThan(0);
        expect("oneOf" in property).toBe(false);
      }
      expect(tool.description.length).toBeGreaterThan(0);
    }
    const update = MEMORY_TOOLS[1];
    expect(update?.description).toContain("profile");
    expect(update?.description).toContain("rules");
    expect(update?.description).toContain("world/<entity>");
    expect(update?.description).toContain("workstreams/<name>");
    expect(update?.description).toContain("archive/<name>");
    expect(update?.description).toContain("duplicate");
    expect(update?.description).toContain("permanent");
    expect(update?.description).toContain("passwords or keys");
  });
});

describe("runMemoryTool argument validation", () => {
  test("every invalid shape is rejected as invalid and writes nothing", () => {
    const { db, botA } = setup();
    const invalid: [string, unknown, string?][] = [
      ["recall_memory", "{not json"],
      ["recall_memory", "[]"],
      ["recall_memory", "null"],
      ["recall_memory", '"text"'],
      ["recall_memory", 5],
      ["recall_memory", {}],
      ["recall_memory", { q: "x" }, "q"],
      ["recall_memory", { query: 5 }, "query"],
      ["recall_memory", { query: "" }, "query"],
      ["recall_memory", { query: "   " }, "query"],
      ["recall_memory", { query: "a".repeat(501) }, "query"],
      ["recall_memory", { path: 5 }, "path"],
      ["recall_memory", { path: "World" }, "path"],
      ["recall_memory", { path: "world//" }, "path"],
      ["recall_memory", { path: "world/", limit: "2" }, "limit"],
      ["recall_memory", { path: "world/", limit: 2.5 }, "limit"],
      ["recall_memory", { path: "world/", limit: 0 }, "limit"],
      ["recall_memory", { path: "world/", limit: 21 }, "limit"],
      ["recall_memory", { path: "world/", limit: null }, "limit"],
      ["update_memory", "{bad json"],
      ["update_memory", "[]"],
      ["update_memory", "true"],
      ["update_memory", {}, "action"],
      ["update_memory", { action: 5 }, "action"],
      ["update_memory", { action: "delete" }, "action"],
      ["update_memory", { action: "write", path: "rules", title: "t", body: "b", id: "x" }, "id"],
      ["update_memory", { action: "write", title: "t", body: "b" }, "path"],
      ["update_memory", { action: "write", path: "rules", body: "b" }, "title"],
      ["update_memory", { action: "write", path: "rules", title: "t" }, "body"],
      ["update_memory", { action: "write", path: "Rules", title: "t", body: "b" }, "path"],
      ["update_memory", { action: "write", path: "rules", title: " ", body: "b" }, "title"],
      ["update_memory", { action: "write", path: "rules", title: "t", body: 2 }, "body"],
      ["update_memory", { action: "write", path: "rules", title: "t", body: "b", extra: 1 }, "extra"],
      ["update_memory", { action: "update", title: "t" }, "id"],
      ["update_memory", { action: "update", id: 3, title: "t" }, "id"],
      ["update_memory", { action: "update", id: "  ", title: "t" }, "id"],
      ["update_memory", { action: "update", id: "x" }, "path"],
      ["update_memory", { action: "update", id: "x", title: "t", body: 9 }, "body"],
      ["update_memory", { action: "update", id: "x", path: "bad path" }, "path"],
      ["update_memory", { action: "update", id: "x", body: "b", botId: "y" }, "botId"],
      ["update_memory", { action: "forget" }, "id"],
      ["update_memory", { action: "forget", id: 3 }, "id"],
      ["update_memory", { action: "forget", id: "" }, "id"],
      ["update_memory", { action: "forget", id: "x", title: "t" }, "title"],
      ["other_tool", {}],
    ];
    for (const [name, args, fragment] of invalid) {
      const result = run(db, botA.id, name, args);
      expect(result.valid, `${name} ${JSON.stringify(args)}`).toBe(false);
      expectFailure(result, fragment);
    }
    expect(countMemoryNodes(db)).toBe(0);
    db.close();
  });
});

describe("update_memory actions", () => {
  test("write, update and forget return their exact output shapes", () => {
    const { db, botA } = setup();
    const written = run(db, botA.id, "update_memory", {
      action: "write",
      path: "profile",
      title: "  About Sam  ",
      body: "  Likes tea.  ",
    });
    expect(written).toMatchObject({ valid: true, ok: true });
    const saved = JSON.parse(written.output) as { saved: { id: string; path: string; title: string } };
    expect(Object.keys(saved.saved).sort()).toEqual(["id", "path", "title"]);
    expect(saved.saved.path).toBe("profile");
    expect(saved.saved.title).toBe("About Sam");
    const node = getMemoryNode(db, saved.saved.id);
    expect(node).toMatchObject({
      id: saved.saved.id,
      botId: botA.id,
      path: "profile",
      title: "About Sam",
      body: "Likes tea.",
    });

    const old = "2024-01-01T00:00:00.000Z";
    db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", [old, saved.saved.id]);
    const updated = run(db, botA.id, "update_memory", {
      action: "update",
      id: saved.saved.id,
      path: "world/paris",
      title: "Renamed",
      body: "Whole new body.",
    });
    expect(updated).toMatchObject({ valid: true, ok: true });
    expect(JSON.parse(updated.output)).toEqual({
      saved: { id: saved.saved.id, path: "world/paris", title: "Renamed" },
    });
    const afterUpdate = getMemoryNode(db, saved.saved.id);
    expect(afterUpdate?.body).toBe("Whole new body.");
    expect(afterUpdate?.path).toBe("world/paris");
    expect((afterUpdate?.updatedAt ?? "") > old).toBe(true);

    const bodyOnly = run(db, botA.id, "update_memory", {
      action: "update",
      id: saved.saved.id,
      body: "Replacement body.",
    });
    expect(JSON.parse(bodyOnly.output)).toEqual({
      saved: { id: saved.saved.id, path: "world/paris", title: "Renamed" },
    });
    expect(getMemoryNode(db, saved.saved.id)?.body).toBe("Replacement body.");

    const forgotten = run(db, botA.id, "update_memory", { action: "forget", id: saved.saved.id });
    expect(forgotten).toEqual({ valid: true, ok: true, output: JSON.stringify({ forgotten: saved.saved.id }) });
    expect(getMemoryNode(db, saved.saved.id)).toBeNull();
    db.close();
  });

  test("another bot's node and an unknown id look the same and the node stays", () => {
    const { db, botA, botB } = setup();
    const other = insertMemoryNode(db, { botId: botB.id, path: "rules", title: "B rule", body: "B body" });
    const unknownUpdate = run(db, botA.id, "update_memory", { action: "update", id: "missing", title: "x" });
    const otherUpdate = run(db, botA.id, "update_memory", { action: "update", id: other.id, title: "x" });
    expect(unknownUpdate).toEqual({ valid: true, ok: false, output: "error: No memory has this id." });
    expect(otherUpdate).toEqual(unknownUpdate);
    const unknownForget = run(db, botA.id, "update_memory", { action: "forget", id: "missing" });
    const otherForget = run(db, botA.id, "update_memory", { action: "forget", id: other.id });
    expect(unknownForget).toEqual({ valid: true, ok: false, output: "error: No memory has this id." });
    expect(otherForget).toEqual(unknownForget);
    expect(getMemoryNode(db, other.id)).toEqual(other);
    db.close();
  });

  test("shared nodes can be updated and forgotten", () => {
    const { db, botA, botB } = setup();
    const shared = insertMemoryNode(db, { botId: null, path: "profile", title: "Shared", body: "Old" });
    const updated = run(db, botA.id, "update_memory", { action: "update", id: shared.id, body: "New" });
    expect(updated.ok).toBe(true);
    expect(getMemoryNode(db, shared.id)?.body).toBe("New");
    const forgotten = run(db, botB.id, "update_memory", { action: "forget", id: shared.id });
    expect(forgotten.ok).toBe(true);
    expect(getMemoryNode(db, shared.id)).toBeNull();
    db.close();
  });
});

describe("recall_memory", () => {
  test("returns the JSON shape, flags shared nodes and hides other bots", () => {
    const { db, botA, botB } = setup();
    const own = insertMemoryNode(db, {
      botId: botA.id,
      path: "world/paris",
      title: "Paris",
      body: "The river runs through it.",
    });
    const shared = insertMemoryNode(db, {
      botId: null,
      path: "rules",
      title: "Shared rule",
      body: "The river rule.",
    });
    insertMemoryNode(db, { botId: botB.id, path: "rules", title: "Other", body: "The river secret." });

    const result = run(db, botA.id, "recall_memory", { query: "river" });
    expect(result.valid).toBe(true);
    expect(result.ok).toBe(true);
    const parsed = JSON.parse(result.output) as {
      results: { id: string; path: string; title: string; body: string; updatedAt: string; shared: boolean }[];
      omitted: number;
    };
    expect(parsed.omitted).toBe(0);
    expect(parsed.results.map((item) => item.id).sort()).toEqual([own.id, shared.id].sort());
    for (const item of parsed.results) {
      expect(Object.keys(item).sort()).toEqual(["body", "id", "path", "shared", "title", "updatedAt"]);
      expect(item.shared).toBe(item.id === shared.id);
    }
    db.close();
  });

  test("falls back from all terms to any term only when all finds nothing", () => {
    const { db, botA } = setup();
    const alpha = insertMemoryNode(db, { botId: botA.id, title: "Alpha", body: "alpha only" });
    const beta = insertMemoryNode(db, { botId: botA.id, title: "Beta", body: "beta only" });
    const both = insertMemoryNode(db, { botId: botA.id, title: "Both", body: "alpha and beta" });
    const allResult = JSON.parse(run(db, botA.id, "recall_memory", { query: "alpha beta" }).output) as {
      results: { id: string }[];
    };
    expect(allResult.results.map((item) => item.id)).toEqual([both.id]);
    const anyResult = JSON.parse(run(db, botA.id, "recall_memory", { query: "alpha gamma" }).output) as {
      results: { id: string }[];
    };
    expect(anyResult.results.map((item) => item.id).sort()).toEqual([alpha.id, both.id].sort());
    const splitResult = JSON.parse(run(db, botA.id, "recall_memory", { query: "alpha beta", path: "none/" }).output) as {
      results: { id: string }[];
      omitted: number;
    };
    expect(splitResult).toEqual({ results: [], omitted: 0 });
    expect(beta.id).not.toBe(alpha.id);
    db.close();
  });

  test("path-only recall lists newest first and respects the filter", () => {
    const { db, botA } = setup();
    const exact = insertMemoryNode(db, { botId: botA.id, path: "world", title: "Exact", body: "one" });
    const older = insertMemoryNode(db, { botId: botA.id, path: "world/paris", title: "Older", body: "two" });
    const newer = insertMemoryNode(db, { botId: botA.id, path: "world/rome", title: "Newer", body: "three" });
    db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-01T00:00:00.000Z", exact.id]);
    db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-02T00:00:00.000Z", older.id]);
    db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-03T00:00:00.000Z", newer.id]);
    const below = JSON.parse(run(db, botA.id, "recall_memory", { path: "world/" }).output) as {
      results: { id: string }[];
    };
    expect(below.results.map((item) => item.id)).toEqual([newer.id, older.id]);
    const onlyExact = JSON.parse(run(db, botA.id, "recall_memory", { path: "world" }).output) as {
      results: { id: string }[];
    };
    expect(onlyExact.results.map((item) => item.id)).toEqual([exact.id]);
    const limited = JSON.parse(run(db, botA.id, "recall_memory", { path: "world/", limit: 1 }).output) as {
      results: { id: string }[];
    };
    expect(limited.results.map((item) => item.id)).toEqual([newer.id]);
    db.close();
  });

  test("default limit is 8 and the recall budget drops whole nodes with a true omitted count", () => {
    const { db, botA } = setup();
    for (let i = 0; i < 10; i++) {
      insertMemoryNode(db, {
        botId: botA.id,
        path: "notes",
        title: `Node ${i}`,
        body: `commonword body ${i}`,
      });
    }
    const defaulted = JSON.parse(run(db, botA.id, "recall_memory", { query: "commonword" }).output) as {
      results: { id: string }[];
      omitted: number;
    };
    expect(defaulted.results).toHaveLength(8);
    expect(defaulted.omitted).toBe(0);

    const big = [];
    for (let i = 0; i < 5; i++) {
      big.push(
        insertMemoryNode(db, {
          botId: botA.id,
          path: "notes",
          title: `Big ${i}`,
          body: `budgetword ${"x".repeat(3950)}`,
        }),
      );
    }
    const result = run(db, botA.id, "recall_memory", { query: "budgetword", limit: 20 });
    expect(result.ok).toBe(true);
    expect(result.output.length).toBeLessThanOrEqual(16000);
    const parsed = JSON.parse(result.output) as { results: { id: string }[]; omitted: number };
    expect(parsed.results.length).toBeGreaterThan(0);
    expect(parsed.results.length).toBeLessThan(big.length);
    expect(parsed.omitted).toBe(big.length - parsed.results.length);
    db.close();
  });

  test("the first result is included even when it alone exceeds the budget", () => {
    const { db, botA } = setup();
    insertMemoryNode(db, { botId: botA.id, path: "notes", title: "Small", body: "small note" });
    const huge = insertMemoryNode(db, {
      botId: botA.id,
      path: "notes",
      title: "Huge",
      body: `hugeword ${"z".repeat(20000)}`,
    });
    const result = run(db, botA.id, "recall_memory", { path: "notes", limit: 20 });
    expect(result.ok).toBe(true);
    expect(result.output.length).toBeGreaterThan(16000);
    const parsed = JSON.parse(result.output) as { results: { id: string }[]; omitted: number };
    expect(parsed.results[0]?.id).toBe(huge.id);
    expect(parsed.results).toHaveLength(1);
    expect(parsed.omitted).toBe(1);
    expect(listMemoryNodes(db, { limit: 10 })).toHaveLength(2);
    db.close();
  });

  test("no matches is a successful empty result", () => {
    const { db, botA } = setup();
    insertMemoryNode(db, { botId: botA.id, title: "Something", body: "unrelated words" });
    expect(run(db, botA.id, "recall_memory", { query: "absent" })).toEqual({
      valid: true,
      ok: true,
      output: JSON.stringify({ results: [], omitted: 0 }),
    });
    db.close();
  });
});
