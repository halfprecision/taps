import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createApp, type App } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Bot } from "../src/domain/types.ts";
import type { ProviderDriver } from "../src/providers/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { insertBot } from "../src/store/bots.ts";
import {
  getMemoryNode,
  insertMemoryNode,
  isFactForgotten,
  listMemoryNodes,
} from "../src/store/memory.ts";
import { MockDriver } from "./support/mock-driver.ts";

interface Harness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly bot: Bot;
  readonly other: Bot;
  readonly token: string | undefined;
}

const running: Harness[] = [];

const offDriver: ProviderDriver = {
  id: "off",
  describe: () => ({
    name: "Off",
    kind: "chat-completions",
    available: false,
    capabilities: { toolCalls: "prompt", streaming: false },
  }),
  async *stream() {
    yield { type: "finish" as const, reason: "stop" as const };
  },
};

function harness(token?: string): Harness {
  const db = openDatabase(":memory:");
  const bot = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
  const other = insertBot(db, { name: "B", instructions: "", provider: "mock", model: "m" });
  const driver = new MockDriver([], "mock");
  const providers = new ProviderRegistry([driver, offDriver]);
  const app = createApp({
    db,
    providers,
    ...(token === undefined ? {} : { providerManagement: { adminToken: token } }),
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const base = `http://127.0.0.1:${server.port}`;
  const h: Harness = { db, app, server, base, bot, other, token };
  running.push(h);
  return h;
}

afterEach(async () => {
  while (running.length > 0) {
    const h = running.pop();
    if (h === undefined) break;
    await h.app.shutdown().catch(() => {});
    await h.server.stop(true);
    h.db.close();
  }
});

function sendJson(
  base: string,
  method: string,
  path: string,
  body: unknown,
  headers: Record<string, string> = {},
): Promise<Response> {
  return fetch(`${base}${path}`, {
    method,
    headers: { "Content-Type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

function auth(token: string): Record<string, string> {
  return { Authorization: `Bearer ${token}` };
}

interface MemoryV2 {
  readonly id: string;
  readonly botId: string | null;
  readonly path: string;
  readonly title: string;
  readonly body: string;
  readonly status: string;
  readonly confidence: string;
  readonly provenance: {
    readonly origin: string;
    readonly sourceChatId: string | null;
    readonly sourceMessageId: string | null;
    readonly sourceQuote: string | null;
  };
  readonly expiresAt: string | null;
  readonly archivedAt: string | null;
  readonly archiveReason: string | null;
  readonly supersededBy: string | null;
  readonly createdAt: string;
  readonly updatedAt: string;
}

function expectV2Shape(memory: MemoryV2): void {
  expect(Object.keys(memory).sort()).toEqual([
    "archiveReason",
    "archivedAt",
    "body",
    "botId",
    "confidence",
    "createdAt",
    "expiresAt",
    "id",
    "path",
    "provenance",
    "status",
    "supersededBy",
    "title",
    "updatedAt",
  ]);
  expect(Object.keys(memory.provenance).sort()).toEqual([
    "origin",
    "sourceChatId",
    "sourceMessageId",
    "sourceQuote",
  ]);
}

async function createMemory(
  base: string,
  input: { botId: string | null; path: string; title: string; body: string; expiresAt?: string | null },
): Promise<MemoryV2> {
  const response = await sendJson(base, "POST", "/v1/memory", input);
  expect(response.status).toBe(201);
  return ((await response.json()) as { memory: MemoryV2 }).memory;
}

async function listMemories(base: string, params: Record<string, string> = {}): Promise<MemoryV2[]> {
  const response = await fetch(`${base}/v1/memory?${new URLSearchParams(params).toString()}`);
  expect(response.status).toBe(200);
  return ((await response.json()) as { memories: MemoryV2[] }).memories;
}

describe("v2 memory API authentication", () => {
  test("requires a valid admin token for every /v1/memory request and accepts both header shapes", async () => {
    const h = harness("top-secret");
    const unauth = await fetch(`${h.base}/v1/memory`);
    expect(unauth.status).toBe(401);
    expect(await unauth.json()).toMatchObject({ error: "admin_token_required" });
    expect(unauth.headers.get("www-authenticate")).toBe("Bearer");
    const wrong = await fetch(`${h.base}/v1/memory`, { headers: auth("wrong") });
    expect(wrong.status).toBe(401);
    expect(await wrong.json()).toMatchObject({ error: "admin_token_invalid" });
    expect(wrong.headers.get("www-authenticate")).toBe("Bearer");
    const badPost = await sendJson(h.base, "POST", "/v1/memory/settings", { learningPaused: true });
    expect(badPost.status).toBe(401);
    const unknown = await fetch(`${h.base}/v1/memory/unknown/path`);
    expect(unknown.status).toBe(401);

    const bearer = await fetch(`${h.base}/v1/memory`, { headers: auth("top-secret") });
    expect(bearer.status).toBe(200);
    const header = await fetch(`${h.base}/v1/memory`, { headers: { "X-Taps-Admin-Token": "top-secret" } });
    expect(header.status).toBe(200);
    const settings = await sendJson(
      h.base,
      "PATCH",
      "/v1/memory/settings",
      { learningPaused: true },
      { "X-Taps-Admin-Token": "top-secret" },
    );
    expect(settings.status).toBe(200);

    const v1 = await fetch(`${h.base}/v1/memories`);
    expect(v1.status).toBe(200);
  });

  test("allows requests without an admin token when none is configured", async () => {
    const h = harness();
    const response = await fetch(`${h.base}/v1/memory`);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ memories: [] });
  });
});

describe("v2 memory CRUD and history", () => {
  test("create, read, edit with superseded snapshot, confirm, archive, restore and permanent forget", async () => {
    const h = harness();
    const memory = await createMemory(h.base, {
      botId: h.bot.id,
      path: "profile",
      title: "  Likes tea  ",
      body: "  Prefers green tea.  ",
      expiresAt: "2030-01-01",
    });
    expectV2Shape(memory);
    expect(memory).toMatchObject({
      botId: h.bot.id,
      path: "profile",
      title: "Likes tea",
      body: "Prefers green tea.",
      status: "active",
      confidence: "confirmed",
      provenance: { origin: "user", sourceChatId: null, sourceMessageId: null, sourceQuote: null },
      expiresAt: "2030-01-01T23:59:59.999Z",
      archivedAt: null,
      archiveReason: null,
      supersededBy: null,
    });
    expect(memory.createdAt).toBe(memory.updatedAt);

    const got = await fetch(`${h.base}/v1/memory/${memory.id}`);
    expect(got.status).toBe(200);
    expect(((await got.json()) as { memory: MemoryV2 }).memory).toEqual(memory);

    const duplicate = await sendJson(h.base, "POST", "/v1/memory", {
      botId: h.bot.id,
      path: "profile",
      title: "Duplicate",
      body: "prefers green TEA!",
    });
    expect(duplicate.status).toBe(409);
    expect(await duplicate.json()).toMatchObject({ error: "duplicate_memory" });
    const secret = await sendJson(h.base, "POST", "/v1/memory", {
      botId: h.bot.id,
      path: "profile",
      title: "Secret",
      body: "password=hunter2",
    });
    expect(secret.status).toBe(400);
    expect(await secret.json()).toMatchObject({ error: "invalid_request" });
    expect(
      (await sendJson(h.base, "POST", "/v1/memory", { botId: "missing", path: "notes", title: "t", body: "b" }))
        .status,
    ).toBe(404);
    expect(
      (await sendJson(h.base, "POST", "/v1/memory", { botId: h.bot.id, path: "notes", title: "t", body: "b", extra: 1 }))
        .status,
    ).toBe(400);

    const oldUpdatedAt = memory.updatedAt;
    const patched = await sendJson(h.base, "PATCH", `/v1/memory/${memory.id}`, {
      title: "Likes green tea",
      body: "Drinks green tea daily.",
    });
    expect(patched.status).toBe(200);
    const active = ((await patched.json()) as { memory: MemoryV2 }).memory;
    expect(active).toMatchObject({
      id: memory.id,
      title: "Likes green tea",
      body: "Drinks green tea daily.",
      status: "active",
      confidence: "confirmed",
    });
    expect(active.updatedAt >= oldUpdatedAt).toBe(true);

    const all = await listMemories(h.base, { botId: h.bot.id, status: "all" });
    const snapshot = all.find((item) => item.id !== memory.id);
    expect(snapshot).toBeDefined();
    expect(snapshot).toMatchObject({
      title: "Likes tea",
      body: "Prefers green tea.",
      status: "archived",
      confidence: "confirmed",
      archiveReason: "superseded",
      supersededBy: memory.id,
      provenance: { origin: "user" },
    });
    expect(snapshot?.archivedAt).not.toBeNull();
    expect(snapshot && snapshot.id).toBeString();

    const patchArchived = await sendJson(h.base, "PATCH", `/v1/memory/${snapshot?.id}`, { title: "Nope" });
    expect(patchArchived.status).toBe(409);
    expect(await patchArchived.json()).toMatchObject({ error: "invalid_state" });

    const otherActive = await createMemory(h.base, {
      botId: h.bot.id,
      path: "notes",
      title: "Separate note",
      body: "Distinct body text.",
    });
    const patchDuplicate = await sendJson(h.base, "PATCH", `/v1/memory/${otherActive.id}`, {
      body: "drinks green tea DAILY!",
    });
    expect(patchDuplicate.status).toBe(409);
    expect(await patchDuplicate.json()).toMatchObject({ error: "duplicate_memory" });

    const inferred = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "notes",
      title: "Inferred",
      body: "Some inferred fact.",
      confidence: "inferred",
      origin: "auto",
    });
    const pathOnly = await sendJson(h.base, "PATCH", `/v1/memory/${inferred.id}`, {
      path: "notes/sub",
      expiresAt: null,
    });
    expect(pathOnly.status).toBe(200);
    expect(((await pathOnly.json()) as { memory: MemoryV2 }).memory).toMatchObject({
      path: "notes/sub",
      confidence: "confirmed",
      expiresAt: null,
    });
    const inferred2 = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "notes",
      title: "Inferred 2",
      body: "Other inferred fact.",
      confidence: "inferred",
      origin: "auto",
    });
    const confirmed = await fetch(`${h.base}/v1/memory/${inferred2.id}/confirm`, { method: "POST" });
    expect(confirmed.status).toBe(200);
    expect(((await confirmed.json()) as { memory: MemoryV2 }).memory.confidence).toBe("confirmed");
    expect((await fetch(`${h.base}/v1/memory/${snapshot?.id}/confirm`, { method: "POST" })).status).toBe(409);
    expect((await fetch(`${h.base}/v1/memory/missing/confirm`, { method: "POST" })).status).toBe(404);

    const archived = await fetch(`${h.base}/v1/memory/${inferred.id}/archive`, { method: "POST" });
    expect(archived.status).toBe(200);
    const archivedBody = ((await archived.json()) as { memory: MemoryV2 }).memory;
    expect(archivedBody).toMatchObject({ status: "archived", archiveReason: "manual" });
    expect(archivedBody.archivedAt).not.toBeNull();
    expect((await fetch(`${h.base}/v1/memory/${inferred.id}/archive`, { method: "POST" })).status).toBe(409);
    expect((await fetch(`${h.base}/v1/memory/${inferred.id}/restore`, { method: "POST" })).status).toBe(200);

    // Restore conflict with an unrelated active duplicate.
    const archivedConflict = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "notes",
      title: "Conflict old",
      body: "Conflict fact.",
      status: "archived",
      archivedAt: "2026-01-01T00:00:00.000Z",
      archiveReason: "manual",
    });
    insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "notes",
      title: "Conflict active",
      body: "conflict FACT!",
    });
    const conflict = await fetch(`${h.base}/v1/memory/${archivedConflict.id}/restore`, { method: "POST" });
    expect(conflict.status).toBe(409);
    expect(await conflict.json()).toMatchObject({ error: "duplicate_memory" });
    expect(getMemoryNode(h.db, archivedConflict.id)?.status).toBe("archived");

    // Restoring a superseded snapshot archives the active node that replaced it.
    const replaced = await createMemory(h.base, {
      botId: h.bot.id,
      path: "notes",
      title: "Restorable title",
      body: "Restorable same body.",
    });
    const titleOnly = await sendJson(h.base, "PATCH", `/v1/memory/${replaced.id}`, {
      title: "Restorable newer title",
    });
    expect(titleOnly.status).toBe(200);
    const restoredSnapshot = (await listMemories(h.base, { botId: h.bot.id, status: "archived" })).find(
      (item) => item.supersededBy === replaced.id && item.title === "Restorable title",
    );
    expect(restoredSnapshot).toBeDefined();
    const restored = await fetch(`${h.base}/v1/memory/${restoredSnapshot?.id}/restore`, { method: "POST" });
    expect(restored.status).toBe(200);
    expect(((await restored.json()) as { memory: MemoryV2 }).memory).toMatchObject({
      id: restoredSnapshot?.id,
      status: "active",
      confidence: "confirmed",
    });
    expect(getMemoryNode(h.db, replaced.id)).toMatchObject({
      status: "archived",
      archiveReason: "superseded",
      supersededBy: restoredSnapshot?.id,
    });

    // Permanent forget removes active and archived versions and blocks re-learning.
    const forgotten = await createMemory(h.base, {
      botId: h.bot.id,
      path: "notes",
      title: "Forget me",
      body: "uniqueforgottenword first body",
    });
    await sendJson(h.base, "PATCH", `/v1/memory/${forgotten.id}`, { body: "uniqueforgottenword second body" });
    await sendJson(h.base, "PATCH", `/v1/memory/${forgotten.id}`, { body: "uniqueforgottenword third body" });
    const beforeDelete = h.db
      .query<{ id: string }, []>("SELECT id FROM memory_nodes WHERE body LIKE '%uniqueforgottenword%'")
      .all();
    expect(beforeDelete.length).toBeGreaterThanOrEqual(3);
    const deleted = await fetch(`${h.base}/v1/memory/${forgotten.id}`, { method: "DELETE" });
    expect(deleted.status).toBe(204);
    expect(await deleted.text()).toBe("");
    expect((await fetch(`${h.base}/v1/memory/${forgotten.id}`)).status).toBe(404);
    expect((await listMemories(h.base, { botId: h.bot.id, status: "all" })).some((item) => item.id === forgotten.id)).toBe(
      false,
    );
    expect(
      h.db
        .query<{ n: number }, []>("SELECT COUNT(*) AS n FROM memory_nodes WHERE body LIKE '%uniqueforgottenword%'")
        .get()?.n,
    ).toBe(0);
    expect(await listMemories(h.base, { botId: h.bot.id, q: "uniqueforgottenword" })).toEqual([]);
    expect(isFactForgotten(h.db, h.bot.id, "Forget me", "uniqueforgottenword third body")).toBe(true);
    const tombstones = h.db.query<{ fingerprint: string; scope_key: string }, []>("SELECT fingerprint, scope_key FROM memory_forgotten").all();
    expect(tombstones.length).toBeGreaterThan(0);
    for (const row of tombstones) {
      expect(row.fingerprint).toMatch(/^[0-9a-f]{64}$/);
      expect(JSON.stringify(row)).not.toContain("uniqueforgottenword");
    }
  });

  test("validation errors report 400 and missing ids 404", async () => {
    const h = harness();
    const memory = await createMemory(h.base, {
      botId: h.bot.id,
      path: "notes",
      title: "Title",
      body: "Body text.",
    });
    const badCreates: [unknown, string?][] = [
      [{ path: "notes", title: "t", body: "b" }, "botId"],
      [{ botId: 5, path: "notes", title: "t", body: "b" }, "botId"],
      [{ botId: "", path: "notes", title: "t", body: "b" }, "botId"],
      [{ botId: h.bot.id, title: "t", body: "b" }, "path"],
      [{ botId: h.bot.id, path: "Bad Path", title: "t", body: "b" }, "path"],
      [{ botId: h.bot.id, path: "notes", body: "b" }, "title"],
      [{ botId: h.bot.id, path: "notes", title: "t" }, "body"],
      [{ botId: h.bot.id, path: "notes", title: "t", body: "b", expiresAt: "2026-02-31" }, "expiresAt"],
      [{ botId: h.bot.id, path: "notes", title: "t", body: "b", expiresAt: 5 }, "expiresAt"],
    ];
    for (const [body, fragment] of badCreates) {
      const response = await sendJson(h.base, "POST", "/v1/memory", body);
      expect(response.status, JSON.stringify(body)).toBe(400);
      const error = (await response.json()) as { error: string; message: string };
      expect(error.error).toBe("invalid_request");
      if (fragment !== undefined) expect(error.message).toContain(fragment);
    }
    const badPatches: unknown[] = [
      {},
      { path: "Bad Path" },
      { title: "" },
      { body: "b".repeat(4001) },
      { expiresAt: "nope" },
      { botId: h.bot.id },
      { title: "ok", extra: 1 },
      { title: "password=hunter2" },
    ];
    for (const body of badPatches) {
      const response = await sendJson(h.base, "PATCH", `/v1/memory/${memory.id}`, body);
      expect(response.status, JSON.stringify(body)).toBe(400);
    }
    expect((await sendJson(h.base, "PATCH", "/v1/memory/missing", { title: "x" })).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memory/missing`)).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memory/missing`, { method: "DELETE" })).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memory/missing/archive`, { method: "POST" })).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memory/missing/restore`, { method: "POST" })).status).toBe(404);
    const wrongType = await fetch(`${h.base}/v1/memory`, {
      method: "POST",
      headers: { "Content-Type": "text/plain" },
      body: "hello",
    });
    expect(wrongType.status).toBe(415);
    const badJson = await sendJson(h.base, "POST", "/v1/memory", "{nope");
    expect(badJson.status).toBe(400);
    expect(await badJson.json()).toMatchObject({ error: "invalid_json" });
  });
});

describe("v2 memory list filters and bot isolation", () => {
  test("filters by scope, status, confidence, path, query, expiry and limit", async () => {
    const h = harness();
    const own = await createMemory(h.base, {
      botId: h.bot.id,
      path: "profile",
      title: "Profile A",
      body: "alpha sharedword",
    });
    const rule = await createMemory(h.base, {
      botId: h.bot.id,
      path: "rules",
      title: "Rule A",
      body: "alpha beta uniquerule",
    });
    const sub = await createMemory(h.base, {
      botId: h.bot.id,
      path: "rules/sub",
      title: "Sub rule",
      body: "alpha subword",
    });
    const archived = await createMemory(h.base, {
      botId: h.bot.id,
      path: "rules",
      title: "Archived A",
      body: "alpha archivedword",
    });
    await fetch(`${h.base}/v1/memory/${archived.id}/archive`, { method: "POST" });
    const expired = await createMemory(h.base, {
      botId: h.bot.id,
      path: "rules",
      title: "Expired A",
      body: "alpha expiredword",
      expiresAt: "2020-01-01",
    });
    const shared = await createMemory(h.base, {
      botId: null,
      path: "rules",
      title: "Shared",
      body: "alpha sharedword shared",
    });
    const other = await createMemory(h.base, {
      botId: h.other.id,
      path: "profile",
      title: "Other B",
      body: "alpha beta otherbotword",
    });
    const inferred = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "notes",
      title: "Inferred A",
      body: "alpha inferredword",
      confidence: "inferred",
      origin: "auto",
    });

    const ids = (memories: MemoryV2[]): string[] => memories.map((item) => item.id).sort();
    const defaultActive = await listMemories(h.base);
    expect(ids(defaultActive)).toEqual([own.id, rule.id, sub.id, shared.id, other.id, inferred.id].sort());
    expect(ids(await listMemories(h.base, { botId: h.bot.id }))).toEqual(
      [own.id, rule.id, sub.id, shared.id, inferred.id].sort(),
    );
    expect(ids(await listMemories(h.base, { botId: h.bot.id, scope: "bot" }))).toEqual(
      [own.id, rule.id, sub.id, inferred.id].sort(),
    );
    expect(ids(await listMemories(h.base, { botId: h.bot.id, scope: "shared" }))).toEqual([shared.id]);
    expect(ids(await listMemories(h.base, { botId: h.bot.id, scope: "all" }))).toEqual(
      [own.id, rule.id, sub.id, shared.id, other.id, inferred.id].sort(),
    );
    const expiredResponse = await fetch(`${h.base}/v1/memory?botId=${h.bot.id}&scope=bot`);
    expect(expiredResponse.status).toBe(200);
    expect(ids(((await expiredResponse.json()) as { memories: MemoryV2[] }).memories)).not.toContain(expired.id);
    expect(ids(await listMemories(h.base, { botId: h.bot.id, scope: "bot", includeExpired: "true" }))).toContain(
      expired.id,
    );
    expect(ids(await listMemories(h.base, { botId: h.bot.id, scope: "bot", status: "archived" }))).toEqual([
      archived.id,
    ]);
    expect(ids(await listMemories(h.base, { botId: h.bot.id, scope: "bot", status: "all" }))).toEqual(
      [own.id, rule.id, sub.id, archived.id, expired.id, inferred.id].sort(),
    );
    expect(ids(await listMemories(h.base, { botId: h.bot.id, scope: "bot", status: "all", includeExpired: "false" }))).toEqual(
      [own.id, rule.id, sub.id, archived.id, inferred.id].sort(),
    );
    expect(ids(await listMemories(h.base, { botId: h.bot.id, scope: "bot", confidence: "inferred" }))).toEqual([
      inferred.id,
    ]);
    expect(ids(await listMemories(h.base, { botId: h.bot.id, confidence: "confirmed", limit: "200" }))).not.toContain(
      inferred.id,
    );
    expect(ids(await listMemories(h.base, { botId: h.bot.id, path: "rules" }))).toEqual(
      [rule.id, shared.id].sort(),
    );
    expect(ids(await listMemories(h.base, { botId: h.bot.id, path: "rules/" }))).toEqual([sub.id]);
    expect(ids(await listMemories(h.base, { botId: h.bot.id, q: "alpha beta" }))).toEqual([rule.id]);
    expect(ids(await listMemories(h.base, { q: "alpha beta" }))).toEqual([rule.id, other.id].sort());
    expect(ids(await listMemories(h.base, { botId: h.bot.id, q: "uniquerule" }))).toEqual([rule.id]);
    expect((await listMemories(h.base, { botId: h.bot.id, limit: "1" }))).toHaveLength(1);

    const badQueries = [
      "status=bogus",
      "confidence=maybe",
      "scope=weird",
      "scope=bot",
      "includeExpired=yes",
      `q=${"a".repeat(501)}`,
      "q=%20%20",
      "path=Bad",
      "limit=0",
      "limit=abc",
      "limit=201",
    ];
    for (const query of badQueries) {
      const response = await fetch(`${h.base}/v1/memory?${query}`);
      expect(response.status, query).toBe(400);
      expect(await response.json()).toMatchObject({ error: "invalid_request" });
    }
    expect(ids(await listMemories(h.base, { botId: h.other.id, path: "profile" }))).toEqual([other.id]);
  });

  test("enforces bot isolation on read, edit, lifecycle, export and import", async () => {
    const h = harness();
    const own = await createMemory(h.base, {
      botId: h.bot.id,
      path: "profile",
      title: "Own",
      body: "Own bot memory.",
    });
    const shared = await createMemory(h.base, {
      botId: null,
      path: "rules",
      title: "Shared",
      body: "Shared memory.",
    });
    expect((await fetch(`${h.base}/v1/memory/${own.id}?botId=${h.bot.id}`)).status).toBe(200);
    expect((await fetch(`${h.base}/v1/memory/${own.id}?botId=${h.other.id}`)).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memory/${shared.id}?botId=${h.other.id}`)).status).toBe(200);
    expect(
      (await sendJson(h.base, "PATCH", `/v1/memory/${own.id}?botId=${h.other.id}`, { title: "Stolen" })).status,
    ).toBe(404);
    expect(
      (await sendJson(h.base, "PATCH", `/v1/memory/${own.id}?botId=${h.bot.id}`, { title: "Mine" })).status,
    ).toBe(200);
    expect((await fetch(`${h.base}/v1/memory/${own.id}/confirm?botId=${h.other.id}`, { method: "POST" })).status).toBe(
      404,
    );
    expect((await fetch(`${h.base}/v1/memory/${own.id}/archive?botId=${h.other.id}`, { method: "POST" })).status).toBe(
      404,
    );
    expect((await fetch(`${h.base}/v1/memory/${own.id}/restore?botId=${h.other.id}`, { method: "POST" })).status).toBe(
      404,
    );
    expect((await fetch(`${h.base}/v1/memory/${own.id}?botId=${h.other.id}`, { method: "DELETE" })).status).toBe(404);
    expect(getMemoryNode(h.db, own.id)).not.toBeNull();

    const exportedOther = (await (await fetch(`${h.base}/v1/memory/export?botId=${h.other.id}`)).json()) as {
      memories: MemoryV2[];
    };
    expect(exportedOther.memories).toEqual([]);
    const mismatch = await sendJson(h.base, "POST", "/v1/memory/import", {
      botId: h.bot.id,
      memories: [{ botId: h.other.id, path: "notes", title: "x", body: "y" }],
    });
    expect(mismatch.status).toBe(400);
    expect(getMemoryNode(h.db, shared.id)).not.toBeNull();
  });
});

describe("v2 memory settings", () => {
  test("reads, patches and inherits global and per-bot settings", async () => {
    const h = harness();
    const globalInitial = await fetch(`${h.base}/v1/memory/settings`);
    expect(globalInitial.status).toBe(200);
    const globalView = ((await globalInitial.json()) as { settings: Record<string, unknown> }).settings;
    expect(globalView).toMatchObject({
      scopeKey: "global",
      botId: null,
      learningPaused: false,
      allowSensitive: false,
      memoryProvider: null,
      memoryModel: null,
      learningWatermark: null,
      generation: 0,
    });
    const botInitial = await fetch(`${h.base}/v1/memory/settings?botId=${h.bot.id}`);
    expect(botInitial.status).toBe(200);
    expect(((await botInitial.json()) as { settings: Record<string, unknown> }).settings).toMatchObject({
      scopeKey: h.bot.id,
      botId: h.bot.id,
      learningPaused: false,
      allowSensitive: false,
      generation: 0,
    });
    expect((await fetch(`${h.base}/v1/memory/settings?botId=missing`)).status).toBe(404);

    const patch = async (
      body: Record<string, unknown>,
      query = "",
    ): Promise<Record<string, unknown>> => {
      const response = await sendJson(h.base, "PATCH", `/v1/memory/settings${query}`, body);
      expect(response.status, JSON.stringify(body)).toBe(200);
      return ((await response.json()) as { settings: Record<string, unknown> }).settings;
    };
    const paused = await patch({ memoryProvider: null, memoryModel: null });
    expect(paused).toBeDefined();
  });

  test("settings patch validation, generations, watermarks, inheritance and provider overrides", async () => {
    const h = harness();
    const patch = async (
      body: Record<string, unknown>,
      query = "",
    ): Promise<{ status: number; body: Record<string, unknown> }> => {
      const response = await sendJson(h.base, "PATCH", `/v1/memory/settings${query}`, body);
      const parsed = (await response.json()) as { settings?: Record<string, unknown>; error?: string };
      return { status: response.status, body: parsed.settings ?? parsed };
    };
    let res = await patch({ learningPaused: true });
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ learningPaused: true, generation: 1, learningWatermark: null });
    const botSeesGlobal = await fetch(`${h.base}/v1/memory/settings?botId=${h.bot.id}`);
    expect(((await botSeesGlobal.json()) as { settings: Record<string, unknown> }).settings).toMatchObject({
      learningPaused: true,
      generation: 0,
    });
    res = await patch({ learningPaused: false });
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ learningPaused: false, generation: 2 });
    expect(res.body.learningWatermark).toBeString();

    res = await patch({ learningPaused: true }, `?botId=${h.bot.id}`);
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ botId: h.bot.id, learningPaused: true, generation: 1 });
    res = await patch({ allowSensitive: true }, `?botId=${h.bot.id}`);
    expect(res.body).toMatchObject({ allowSensitive: true, generation: 2, learningPaused: true });
    res = await patch({ allowSensitive: true });
    expect(res.status).toBe(200);
    res = await patch({ allowSensitive: false }, `?botId=${h.bot.id}`);
    expect(res.body).toMatchObject({ allowSensitive: false, generation: 3 });
    res = await patch({ allowSensitive: null }, `?botId=${h.bot.id}`);
    expect(res.body).toMatchObject({ allowSensitive: true, generation: 4 });

    expect((await patch({})).status).toBe(400);
    expect((await patch({ botId: h.bot.id })).status).toBe(400);
    expect((await patch({ learningPaused: "yes" })).status).toBe(400);
    expect((await patch({ learningPaused: true, extra: 1 })).status).toBe(400);
    expect((await patch({ learningPaused: true }, "?botId=missing")).status).toBe(404);
    expect((await patch({ botId: h.other.id, learningPaused: true }, `?botId=${h.bot.id}`)).status).toBe(400);
    res = await patch({ botId: h.other.id, learningPaused: false }, `?botId=${h.other.id}`);
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ botId: h.other.id });

    expect((await patch({ memoryProvider: "mock" }, `?botId=${h.bot.id}`)).status).toBe(400);
    expect((await patch({ memoryModel: "m" }, `?botId=${h.bot.id}`)).status).toBe(400);
    expect(
      (await patch({ memoryProvider: "missing", memoryModel: "m" }, `?botId=${h.bot.id}`)).status,
    ).toBe(400);
    expect((await patch({ memoryProvider: "off", memoryModel: "m" }, `?botId=${h.bot.id}`)).status).toBe(400);
    expect((await patch({ memoryProvider: "", memoryModel: "m" }, `?botId=${h.bot.id}`)).status).toBe(400);
    expect(
      (await patch({ memoryProvider: "mock", memoryModel: null }, `?botId=${h.bot.id}`)).status,
    ).toBe(400);
    res = await patch({ memoryProvider: "mock", memoryModel: "bot-model" }, `?botId=${h.bot.id}`);
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ memoryProvider: "mock", memoryModel: "bot-model" });
    const globalStill = (await (await fetch(`${h.base}/v1/memory/settings`)).json()) as {
      settings: Record<string, unknown>;
    };
    expect(globalStill.settings).toMatchObject({ memoryProvider: null, memoryModel: null });
    res = await patch({ memoryProvider: "mock", memoryModel: "global-model" });
    expect(res.status).toBe(200);
    const botOverride = (await (await fetch(`${h.base}/v1/memory/settings?botId=${h.bot.id}`)).json()) as {
      settings: Record<string, unknown>;
    };
    expect(botOverride.settings).toMatchObject({ memoryProvider: "mock", memoryModel: "bot-model" });
    const otherInherits = (await (await fetch(`${h.base}/v1/memory/settings?botId=${h.other.id}`)).json()) as {
      settings: Record<string, unknown>;
    };
    expect(otherInherits.settings).toMatchObject({ memoryProvider: "mock", memoryModel: "global-model" });
    res = await patch({ memoryProvider: null, memoryModel: null }, `?botId=${h.bot.id}`);
    expect(res.status).toBe(200);
    const inherited = (await (await fetch(`${h.base}/v1/memory/settings?botId=${h.bot.id}`)).json()) as {
      settings: Record<string, unknown>;
    };
    expect(inherited.settings).toMatchObject({ memoryProvider: "mock", memoryModel: "global-model" });
    res = await patch({ memoryProvider: null, memoryModel: null });
    expect(res.status).toBe(200);
    const cleared = (await (await fetch(`${h.base}/v1/memory/settings?botId=${h.bot.id}`)).json()) as {
      settings: Record<string, unknown>;
    };
    expect(cleared.settings).toMatchObject({ memoryProvider: null, memoryModel: null });
  });
});

describe("v2 memory export and import", () => {
  test("exports with strict bot isolation and imports transactionally with dedupe and upgrades", async () => {
    const h = harness();
    const own = await createMemory(h.base, {
      botId: h.bot.id,
      path: "profile",
      title: "Own active",
      body: "Own active fact.",
      expiresAt: "2030-05-06T07:08:09.000Z",
    });
    const archived = await createMemory(h.base, {
      botId: h.bot.id,
      path: "notes",
      title: "Own archived",
      body: "Own archived fact.",
    });
    await fetch(`${h.base}/v1/memory/${archived.id}/archive`, { method: "POST" });
    const shared = await createMemory(h.base, {
      botId: null,
      path: "rules",
      title: "Shared",
      body: "Shared fact.",
    });
    const other = await createMemory(h.base, {
      botId: h.other.id,
      path: "profile",
      title: "Other active",
      body: "Other active fact.",
    });

    const allResponse = await fetch(`${h.base}/v1/memory/export`);
    expect(allResponse.status).toBe(200);
    const allExport = (await allResponse.json()) as {
      version: number;
      exportedAt: string;
      botId: string | null;
      settings: Record<string, unknown>;
      memories: MemoryV2[];
    };
    expect(allExport.version).toBe(2);
    expect(Number.isFinite(Date.parse(allExport.exportedAt))).toBe(true);
    expect(allExport.botId).toBeNull();
    expect(allExport.settings.scopeKey).toBe("global");
    expect(allExport.memories.map((item) => item.id).sort()).toEqual(
      [own.id, archived.id, shared.id, other.id].sort(),
    );

    const botResponse = await fetch(`${h.base}/v1/memory/export?botId=${h.bot.id}`);
    expect(botResponse.status).toBe(200);
    const botExport = (await botResponse.json()) as { botId: string | null; memories: MemoryV2[] };
    expect(botExport.botId).toBe(h.bot.id);
    expect(botExport.memories.map((item) => item.id).sort()).toEqual([own.id, archived.id].sort());
    const activeOnly = (await (
      await fetch(`${h.base}/v1/memory/export?botId=${h.bot.id}&includeArchived=false`)
    ).json()) as { memories: MemoryV2[] };
    expect(activeOnly.memories.map((item) => item.id)).toEqual([own.id]);
    const withShared = (await (
      await fetch(`${h.base}/v1/memory/export?botId=${h.bot.id}&includeShared=true`)
    ).json()) as { memories: MemoryV2[] };
    expect(withShared.memories.map((item) => item.id).sort()).toEqual([own.id, archived.id, shared.id].sort());
    expect((await fetch(`${h.base}/v1/memory/export?botId=missing`)).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memory/export?includeArchived=maybe`)).status).toBe(400);

    const target = insertBot(h.db, { name: "C", instructions: "", provider: "mock", model: "m" });
    const imported = await sendJson(h.base, "POST", "/v1/memory/import", {
      botId: target.id,
      memories: [
        { path: "profile", title: "Imported one", body: "Imported fact one.", expiresAt: "2031-01-02" },
        { path: "notes", title: "Imported two", body: "Imported fact two." },
      ],
    });
    expect(imported.status).toBe(200);
    const importedBody = (await imported.json()) as {
      imported: { added: number; confirmed: number; existing: number };
      memories: MemoryV2[];
    };
    expect(importedBody.imported).toEqual({ added: 2, confirmed: 0, existing: 0 });
    expect(importedBody.memories).toHaveLength(2);
    for (const memory of importedBody.memories) {
      expectV2Shape(memory);
      expect(memory).toMatchObject({
        botId: target.id,
        status: "active",
        confidence: "confirmed",
        provenance: { origin: "import" },
      });
    }
    expect(importedBody.memories[0]?.expiresAt).toBe("2031-01-02T23:59:59.999Z");

    const duplicateImport = await sendJson(h.base, "POST", "/v1/memory/import", {
      botId: target.id,
      memories: [
        { path: "profile", title: "Different title", body: "imported FACT one!" },
        { path: "notes", title: "Imported two", body: "Imported fact two." },
      ],
    });
    expect(duplicateImport.status).toBe(200);
    expect(((await duplicateImport.json()) as { imported: unknown }).imported).toEqual({
      added: 0,
      confirmed: 0,
      existing: 2,
    });
    expect(listMemoryNodes(h.db, { botId: target.id, botScope: "bot_only", status: "all", limit: 20 })).toHaveLength(2);

    const inferred = insertMemoryNode(h.db, {
      botId: target.id,
      path: "profile",
      title: "Auto learned",
      body: "Likes imported tea.",
      confidence: "inferred",
      origin: "auto",
    });
    const upgrade = await sendJson(h.base, "POST", "/v1/memory/import", {
      botId: target.id,
      memories: [{ path: "profile", title: "Tea", body: "likes IMPORTED tea!" }],
    });
    expect(upgrade.status).toBe(200);
    expect(((await upgrade.json()) as { imported: unknown }).imported).toEqual({
      added: 0,
      confirmed: 1,
      existing: 0,
    });
    expect(getMemoryNode(h.db, inferred.id)).toMatchObject({ confidence: "confirmed", origin: "auto" });
    expect(listMemoryNodes(h.db, { botId: target.id, botScope: "bot_only", status: "all", limit: 20 })).toHaveLength(3);

    const beforeReject = listMemoryNodes(h.db, { status: "all", limit: 100 }).length;
    const rejectedSecret = await sendJson(h.base, "POST", "/v1/memory/import", {
      botId: target.id,
      memories: [
        { path: "notes", title: "Valid first", body: "Should not be saved at all." },
        { path: "notes", title: "Secret", body: "password=hunter2" },
      ],
    });
    expect(rejectedSecret.status).toBe(400);
    expect(listMemoryNodes(h.db, { status: "all", limit: 100 })).toHaveLength(beforeReject);
    const rejectedInvalid = await sendJson(h.base, "POST", "/v1/memory/import", {
      botId: target.id,
      memories: [
        { path: "notes", title: "Valid first", body: "Should not be saved either." },
        { path: "Bad Path", title: "Bad", body: "Bad item." },
      ],
    });
    expect(rejectedInvalid.status).toBe(400);
    expect(listMemoryNodes(h.db, { status: "all", limit: 100 })).toHaveLength(beforeReject);
    expect(
      (await sendJson(h.base, "POST", "/v1/memory/import", { botId: "missing", memories: [] })).status,
    ).toBe(404);
    expect(
      (
        await sendJson(h.base, "POST", "/v1/memory/import", {
          memories: [{ botId: "missing", path: "notes", title: "x", body: "y" }],
        })
      ).status,
    ).toBe(404);
    expect(
      (
        await sendJson(h.base, "POST", "/v1/memory/import", {
          memories: [{ path: "notes", title: "x", body: "y" }],
        })
      ).status,
    ).toBe(400);
    expect(
      (
        await sendJson(h.base, "POST", "/v1/memory/import", {
          botId: target.id,
          memories: [{ botId: null, path: "notes", title: "x", body: "y" }],
        })
      ).status,
    ).toBe(400);
    expect((await sendJson(h.base, "POST", "/v1/memory/import", { botId: target.id, memories: "nope" })).status).toBe(
      400,
    );
    expect(
      (
        await sendJson(h.base, "POST", "/v1/memory/import", {
          botId: target.id,
          memories: [{ path: "notes", title: "x", body: "y", extra: 1 }],
        })
      ).status,
    ).toBe(400);
    expect(
      (
        await sendJson(h.base, "POST", "/v1/memory/import", {
          botId: target.id,
          memories: [{ path: "notes", title: "x", body: "y", expiresAt: "nope" }],
        })
      ).status,
    ).toBe(400);
    expect(
      (
        await sendJson(h.base, "POST", "/v1/memory/import", {
          botId: target.id,
          memories: Array.from({ length: 501 }, (_, index) => ({
            path: "notes",
            title: `Item ${index}`,
            body: `Body ${index}`,
          })),
        })
      ).status,
    ).toBe(400);

    // Import with mixed item bot ids when no top-level botId is set.
    const mixed = await sendJson(h.base, "POST", "/v1/memory/import", {
      memories: [
        { botId: target.id, path: "notes", title: "Mixed bot", body: "Mixed bot fact." },
        { botId: null, path: "notes", title: "Mixed shared", body: "Mixed shared fact." },
      ],
    });
    expect(mixed.status).toBe(200);
    expect(((await mixed.json()) as { imported: unknown }).imported).toEqual({
      added: 2,
      confirmed: 0,
      existing: 0,
    });

    // Import clears a forgotten tombstone and recreates the fact.
    const forgotten = await createMemory(h.base, {
      botId: target.id,
      path: "notes",
      title: "Forget import",
      body: "Forgotten import fact.",
    });
    await fetch(`${h.base}/v1/memory/${forgotten.id}`, { method: "DELETE" });
    expect(isFactForgotten(h.db, target.id, "Forget import", "Forgotten import fact.")).toBe(true);
    const reimport = await sendJson(h.base, "POST", "/v1/memory/import", {
      botId: target.id,
      memories: [{ path: "notes", title: "Forget import", body: "Forgotten import fact." }],
    });
    expect(reimport.status).toBe(200);
    expect(((await reimport.json()) as { imported: unknown }).imported).toEqual({
      added: 1,
      confirmed: 0,
      existing: 0,
    });
    expect(isFactForgotten(h.db, target.id, "Forget import", "Forgotten import fact.")).toBe(false);
  });
});

describe("v2 memory routing errors", () => {
  test("wrong methods return 405 with Allow and unknown routes return 404", async () => {
    const h = harness();
    const memory = await createMemory(h.base, {
      botId: h.bot.id,
      path: "notes",
      title: "Title",
      body: "Body.",
    });
    const cases: [string, string, string][] = [
      ["DELETE", "/v1/memory", "GET, POST"],
      ["PATCH", "/v1/memory", "GET, POST"],
      ["POST", "/v1/memory/settings", "GET, PATCH"],
      ["DELETE", "/v1/memory/settings", "GET, PATCH"],
      ["POST", "/v1/memory/export", "GET"],
      ["GET", "/v1/memory/import", "POST"],
      ["POST", `/v1/memory/${memory.id}`, "GET, PATCH, DELETE"],
      ["GET", `/v1/memory/${memory.id}/confirm`, "POST"],
      ["GET", `/v1/memory/${memory.id}/archive`, "POST"],
      ["PUT", `/v1/memory/${memory.id}/restore`, "POST"],
    ];
    for (const [method, path, allow] of cases) {
      const response = await fetch(`${h.base}${path}`, { method });
      expect(response.status, `${method} ${path}`).toBe(405);
      expect(response.headers.get("allow"), `${method} ${path}`).toBe(allow);
      expect(await response.json()).toMatchObject({ error: "method_not_allowed" });
    }
    expect((await fetch(`${h.base}/v1/memory/${memory.id}/extra`)).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memory/${memory.id}/extra`, { method: "POST" })).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memory/settings/extra`)).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memory/export/extra`)).status).toBe(404);
  });
});
