import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createApp, type App } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import { MemoryCleanupService } from "../src/memory/cleanup.ts";
import type { Bot } from "../src/domain/types.ts";
import type { ProviderDriver } from "../src/providers/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import {
  getMemoryNode,
  insertMemoryNode,
  isFactForgotten,
  listMemoryNodes,
} from "../src/store/memory.ts";
import { insertMessage } from "../src/store/messages.ts";
import { insertTurn } from "../src/store/turns.ts";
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
      title: "likes TEA!",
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
      path: "profile",
      title: "Different profile title",
      body: "Distinct body text.",
    });
    const distinctPatch = await sendJson(h.base, "PATCH", `/v1/memory/${otherActive.id}`, {
      body: "drinks green tea DAILY!",
    });
    expect(distinctPatch.status).toBe(200);
    expect(((await distinctPatch.json()) as { memory: MemoryV2 }).memory.id).toBe(otherActive.id);
    const another = await createMemory(h.base, {
      botId: h.bot.id,
      path: "notes",
      title: "Another note",
      body: "Another distinct body.",
    });
    const patchDuplicate = await sendJson(h.base, "PATCH", `/v1/memory/${another.id}`, {
      path: "profile",
      title: "Likes green tea",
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
      title: "Conflict old",
      body: "conflict FACT!",
    });
    const conflict = await fetch(`${h.base}/v1/memory/${archivedConflict.id}/restore`, { method: "POST" });
    expect(conflict.status).toBe(409);
    expect(await conflict.json()).toMatchObject({ error: "duplicate_memory" });
    expect(getMemoryNode(h.db, archivedConflict.id)?.status).toBe("archived");

    // A snapshot that differs in title is restored as a distinct confirmed note.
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
      title: "Restorable title",
      status: "active",
      confidence: "confirmed",
    });
    expect(getMemoryNode(h.db, replaced.id)).toMatchObject({
      status: "active",
      title: "Restorable newer title",
    });

    // Restoring an exact superseded duplicate archives the active node it replaces.
    const supersededActive = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "notes",
      title: "Exact loop",
      body: "Exact loop body.",
    });
    const supersededSnapshot = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "notes",
      title: "Exact loop",
      body: "Exact loop body.",
      status: "archived",
      archivedAt: "2026-01-01T00:00:00.000Z",
      archiveReason: "superseded",
      supersededBy: supersededActive.id,
    });
    const restoredExact = await fetch(`${h.base}/v1/memory/${supersededSnapshot.id}/restore`, { method: "POST" });
    expect(restoredExact.status).toBe(200);
    expect(getMemoryNode(h.db, supersededSnapshot.id)).toMatchObject({ status: "active", confidence: "confirmed" });
    expect(getMemoryNode(h.db, supersededActive.id)).toMatchObject({
      status: "archived",
      archiveReason: "superseded",
      supersededBy: supersededSnapshot.id,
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
  test("preserves distinct confirmed notes that differ in path or title across create, patch, restore and cleanup", async () => {
    const h = harness();
    const alpha = await createMemory(h.base, {
      botId: h.bot.id,
      path: "workstreams/alpha",
      title: "Alpha",
      body: "In progress",
    });
    const beta = await createMemory(h.base, {
      botId: h.bot.id,
      path: "workstreams/beta",
      title: "Beta",
      body: "In progress",
    });
    const ruleA = await createMemory(h.base, { botId: h.bot.id, path: "rules", title: "Rule A", body: "Be brief" });
    const ruleB = await createMemory(h.base, { botId: h.bot.id, path: "rules", title: "Rule B", body: "Be brief" });

    const duplicateCreate = await sendJson(h.base, "POST", "/v1/memory", {
      botId: h.bot.id,
      path: "workstreams/alpha",
      title: "alpha!",
      body: "IN PROGRESS!",
    });
    expect(duplicateCreate.status).toBe(409);
    expect(await duplicateCreate.json()).toMatchObject({ error: "duplicate_memory" });

    const duplicatePatch = await sendJson(h.base, "PATCH", `/v1/memory/${beta.id}`, {
      path: "workstreams/alpha",
      title: "Alpha",
      body: "In progress",
    });
    expect(duplicatePatch.status).toBe(409);
    expect(await duplicatePatch.json()).toMatchObject({ error: "duplicate_memory" });
    expect(getMemoryNode(h.db, beta.id)?.path).toBe("workstreams/beta");

    const archivedDistinct = await createMemory(h.base, {
      botId: h.bot.id,
      path: "notes",
      title: "Archived workstream",
      body: "Shared body",
    });
    await fetch(`${h.base}/v1/memory/${archivedDistinct.id}/archive`, { method: "POST" });
    const activeDistinct = await createMemory(h.base, {
      botId: h.bot.id,
      path: "notes",
      title: "Active workstream",
      body: "Shared body",
    });
    const restoredDistinct = await fetch(`${h.base}/v1/memory/${archivedDistinct.id}/restore`, { method: "POST" });
    expect(restoredDistinct.status).toBe(200);

    const redundant = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "workstreams/alpha",
      title: "Alpha auto",
      body: "in progress",
      confidence: "inferred",
      origin: "auto",
    });
    const cleanup = new MemoryCleanupService({ db: h.db, now: () => "2030-01-01T00:00:00.000Z" });
    const result = cleanup.runOnce("2030-01-01T00:00:00.000Z");
    expect(result.duplicatesArchived).toBe(1);
    for (const keep of [alpha, beta, ruleA, ruleB, archivedDistinct, activeDistinct]) {
      expect(getMemoryNode(h.db, keep.id)?.status, keep.title).toBe("active");
    }
    expect(getMemoryNode(h.db, redundant.id)).toMatchObject({
      status: "archived",
      archiveReason: "duplicate",
      supersededBy: alpha.id,
    });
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
  test("exports with strict bot isolation", async () => {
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
  });

  test("imports simple format with exact dedupe, inferred protection, validation and zero-write rejection", async () => {
    const h = harness();
    const target = insertBot(h.db, { name: "C", instructions: "", provider: "mock", model: "m" });
    const base = "/v1/memory/import";
    const count = (): number => listMemoryNodes(h.db, { status: "all", limit: 1000 }).length;

    const imported = await sendJson(h.base, "POST", base, {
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

    const duplicateAndDistinct = await sendJson(h.base, "POST", base, {
      botId: target.id,
      memories: [
        { path: "profile", title: "imported ONE!", body: "imported FACT one!" },
        { path: "notes", title: "Different title", body: "Imported fact two." },
      ],
    });
    expect(duplicateAndDistinct.status).toBe(200);
    expect(((await duplicateAndDistinct.json()) as { imported: unknown }).imported).toEqual({
      added: 1,
      confirmed: 0,
      existing: 1,
    });
    expect(count()).toBe(3);
    expect(
      listMemoryNodes(h.db, { botId: target.id, botScope: "bot_only", status: "active", limit: 20 }).some(
        (node) => node.title === "Different title",
      ),
    ).toBe(true);

    const inferredAgainstConfirmed = await sendJson(h.base, "POST", base, {
      botId: target.id,
      memories: [
        {
          path: "notes",
          title: "Inferred duplicate",
          body: "imported FACT two!",
          status: "active",
          confidence: "inferred",
          provenance: { origin: "auto" },
        },
      ],
    });
    expect(inferredAgainstConfirmed.status).toBe(200);
    expect(((await inferredAgainstConfirmed.json()) as { imported: unknown }).imported).toEqual({
      added: 0,
      confirmed: 0,
      existing: 1,
    });
    expect(count()).toBe(3);

    const inferred = insertMemoryNode(h.db, {
      botId: target.id,
      path: "profile",
      title: "Auto learned",
      body: "Likes imported tea.",
      confidence: "inferred",
      origin: "auto",
    });
    const inferredAgainstInferred = await sendJson(h.base, "POST", base, {
      botId: target.id,
      memories: [
        {
          path: "profile",
          title: "Another inferred title",
          body: "likes IMPORTED tea!",
          confidence: "inferred",
          provenance: { origin: "auto" },
        },
      ],
    });
    expect(inferredAgainstInferred.status).toBe(200);
    expect(((await inferredAgainstInferred.json()) as { imported: unknown }).imported).toEqual({
      added: 0,
      confirmed: 0,
      existing: 1,
    });
    expect(getMemoryNode(h.db, inferred.id)).toMatchObject({ confidence: "inferred", title: "Auto learned" });
    expect(count()).toBe(4);

    const upgrade = await sendJson(h.base, "POST", base, {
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
    expect(count()).toBe(4);

    const neverDowngrade = await sendJson(h.base, "POST", base, {
      botId: target.id,
      memories: [
        {
          path: "profile",
          title: "Downgrade attempt",
          body: "likes IMPORTED tea!",
          confidence: "inferred",
          provenance: { origin: "auto" },
        },
      ],
    });
    expect(neverDowngrade.status).toBe(200);
    expect(((await neverDowngrade.json()) as { imported: unknown }).imported).toEqual({
      added: 0,
      confirmed: 0,
      existing: 1,
    });
    expect(getMemoryNode(h.db, inferred.id)).toMatchObject({ confidence: "confirmed", origin: "auto" });
    expect(count()).toBe(4);

    const beforeReject = count();
    const rejectedSecret = await sendJson(h.base, "POST", base, {
      botId: target.id,
      memories: [
        { path: "notes", title: "Valid first", body: "Should not be saved at all." },
        { path: "notes", title: "Secret", body: "password=hunter2" },
      ],
    });
    expect(rejectedSecret.status).toBe(400);
    expect(count()).toBe(beforeReject);
    const rejectedQuoteSecret = await sendJson(h.base, "POST", base, {
      botId: target.id,
      memories: [
        { path: "notes", title: "Valid second", body: "Should not be saved." },
        {
          path: "notes",
          title: "Secret quote",
          body: "Clean body.",
          provenance: { sourceQuote: "password=hunter2" },
        },
      ],
    });
    expect(rejectedQuoteSecret.status).toBe(400);
    expect(count()).toBe(beforeReject);
    const rejectedInvalid = await sendJson(h.base, "POST", base, {
      botId: target.id,
      memories: [
        { path: "notes", title: "Valid third", body: "Should not be saved either." },
        { path: "Bad Path", title: "Bad", body: "Bad item." },
      ],
    });
    expect(rejectedInvalid.status).toBe(400);
    expect(count()).toBe(beforeReject);

    const invalidBodies: unknown[] = [
      { botId: target.id, memories: [], extra: true },
      { botId: target.id, memories: [], version: 3 },
      { botId: target.id, memories: [], version: "2" },
      { botId: target.id, memories: [], exportedAt: "" },
      { botId: target.id, memories: [], exportedAt: "   " },
      { botId: target.id, memories: [], exportedAt: 5 },
      { botId: target.id, memories: [], settings: [] },
      { botId: target.id, memories: [], settings: "x" },
      { botId: target.id, memories: "nope" },
      { botId: target.id, memories: Array.from({ length: 501 }, (_, i) => ({ path: "notes", title: `T${i}`, body: `B${i}` })) },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", extra: 1 }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", provenance: [] }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", provenance: null }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", provenance: { bad: 1 } }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", provenance: { origin: "robot" } }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", provenance: { sourceQuote: "\u0000bad" } }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", provenance: { sourceQuote: "a".repeat(401) } }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", provenance: { sourceChatId: "" } }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", provenance: { sourceMessageId: 5 } }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", status: "bogus" }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", confidence: "maybe" }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", archivedAt: "2026-01-01T00:00:00.000Z" }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", archiveReason: "manual" }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", archivedAt: 5 }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", status: "archived", archivedAt: "not-a-date" }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", status: "archived", archiveReason: "bogus" }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", createdAt: "2026-01-01" }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", updatedAt: "nope" }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", id: "" }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", id: 5 }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", supersededBy: "" }] },
      { botId: target.id, memories: [{ path: "notes", title: "x", body: "y", supersededBy: 5 }] },
      { botId: target.id, memories: [{ botId: null, path: "notes", title: "x", body: "y" }] },
      { memories: [{ path: "notes", title: "x", body: "y" }] },
    ];
    for (const body of invalidBodies) {
      const response = await sendJson(h.base, "POST", base, body);
      expect(response.status, JSON.stringify(body)).toBe(400);
      expect(count()).toBe(beforeReject);
    }
    expect((await sendJson(h.base, "POST", base, { botId: "missing", memories: [] })).status).toBe(404);
    expect(
      (
        await sendJson(h.base, "POST", base, {
          memories: [{ botId: "missing", path: "notes", title: "x", body: "y" }],
        })
      ).status,
    ).toBe(404);
    expect(
      (
        await sendJson(h.base, "POST", base, {
          botId: null,
          memories: [{ botId: target.id, path: "notes", title: "x", body: "y" }],
        })
      ).status,
    ).toBe(400);
    expect(
      (
        await sendJson(h.base, "POST", base, {
          botId: null,
          version: 2,
          memories: [{ botId: "missing", path: "notes", title: "x", body: "y" }],
        })
      ).status,
    ).toBe(404);

    const mixed = await sendJson(h.base, "POST", base, {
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
    const sharedFull = await sendJson(h.base, "POST", base, {
      botId: null,
      version: 2,
      memories: [{ path: "notes", title: "Omitted shared", body: "Omitted shared fact." }],
    });
    expect(sharedFull.status).toBe(200);
    expect(getMemoryNode(h.db, ((await sharedFull.json()) as { memories: MemoryV2[] }).memories[0]?.id ?? "")?.botId).toBeNull();

    const forgotten = await createMemory(h.base, {
      botId: target.id,
      path: "notes",
      title: "Forget import",
      body: "Forgotten import fact.",
    });
    await fetch(`${h.base}/v1/memory/${forgotten.id}`, { method: "DELETE" });
    expect(isFactForgotten(h.db, target.id, "Forget import", "Forgotten import fact.")).toBe(true);
    const reimport = await sendJson(h.base, "POST", base, {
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

  test("import resolves provenance foreign keys safely", async () => {
    const h = harness();
    const target = insertBot(h.db, { name: "C", instructions: "", provider: "mock", model: "m" });
    const chat = insertChat(h.db, { botId: target.id, title: "target chat" });
    const turn = insertTurn(h.db, { chatId: chat.id, provider: "mock", model: "m" });
    const message = insertMessage(h.db, {
      chatId: chat.id,
      turnId: turn.id,
      role: "user",
      visibility: "visible",
      status: "complete",
      blocks: [{ type: "text", text: "source" }],
    });
    const otherChat = insertChat(h.db, { botId: h.other.id, title: "other chat" });
    const otherTurn = insertTurn(h.db, { chatId: otherChat.id, provider: "mock", model: "m" });
    const otherMessage = insertMessage(h.db, {
      chatId: otherChat.id,
      turnId: otherTurn.id,
      role: "user",
      visibility: "visible",
      status: "complete",
      blocks: [{ type: "text", text: "other" }],
    });

    const response = await sendJson(h.base, "POST", "/v1/memory/import", {
      botId: target.id,
      memories: [
        {
          path: "notes",
          title: "Valid refs",
          body: "Valid refs body.",
          provenance: {
            origin: "tool",
            sourceChatId: chat.id,
            sourceMessageId: message.id,
            sourceQuote: "source quote",
          },
        },
        {
          path: "notes",
          title: "Wrong bot chat",
          body: "Wrong bot chat body.",
          provenance: {
            origin: "auto",
            sourceChatId: otherChat.id,
            sourceMessageId: otherMessage.id,
            sourceQuote: "other quote",
          },
        },
        {
          path: "notes",
          title: "Wrong message chat",
          body: "Wrong message chat body.",
          provenance: {
            origin: "auto",
            sourceChatId: chat.id,
            sourceMessageId: otherMessage.id,
          },
        },
      ],
    });
    expect(response.status).toBe(200);
    const body = (await response.json()) as { memories: MemoryV2[] };
    expect(body.memories[0]?.provenance).toEqual({
      origin: "tool",
      sourceChatId: chat.id,
      sourceMessageId: message.id,
      sourceQuote: "source quote",
    });
    expect(body.memories[1]?.provenance).toEqual({
      origin: "auto",
      sourceChatId: null,
      sourceMessageId: null,
      sourceQuote: "other quote",
    });
    expect(body.memories[2]?.provenance).toEqual({
      origin: "auto",
      sourceChatId: chat.id,
      sourceMessageId: null,
      sourceQuote: null,
    });

    const shared = await sendJson(h.base, "POST", "/v1/memory/import", {
      botId: null,
      memories: [
        {
          path: "notes",
          title: "Shared refs",
          body: "Shared refs body.",
          provenance: {
            origin: "user",
            sourceChatId: otherChat.id,
            sourceMessageId: otherMessage.id,
          },
        },
      ],
    });
    expect(shared.status).toBe(200);
    const sharedBody = (await shared.json()) as { memories: MemoryV2[] };
    expect(sharedBody.memories[0]?.botId).toBeNull();
    expect(sharedBody.memories[0]?.provenance).toMatchObject({
      sourceChatId: otherChat.id,
      sourceMessageId: otherMessage.id,
    });
  });

  test("round-trips an exact export body preserving metadata, remapping supersededBy and dropping stale foreign keys", async () => {
    const source = harness();
    const sourceChat = insertChat(source.db, { botId: source.bot.id, title: "source chat" });
    const sourceTurn = insertTurn(source.db, { chatId: sourceChat.id, provider: "mock", model: "m" });
    const sourceMessage = insertMessage(source.db, {
      chatId: sourceChat.id,
      turnId: sourceTurn.id,
      role: "user",
      visibility: "visible",
      status: "complete",
      blocks: [{ type: "text", text: "I drink tea." }],
    });

    const initial = await createMemory(source.base, {
      botId: source.bot.id,
      path: "profile",
      title: "Roundtrip active",
      body: "Active roundtrip body.",
      expiresAt: "2032-03-04",
    });
    const edited = await sendJson(source.base, "PATCH", `/v1/memory/${initial.id}`, {
      title: "Roundtrip active new",
      body: "New active roundtrip body.",
    });
    expect(edited.status).toBe(200);

    const manual = await createMemory(source.base, {
      botId: source.bot.id,
      path: "workstreams/alpha",
      title: "Manual archived",
      body: "Manual archive body.",
    });
    await fetch(`${source.base}/v1/memory/${manual.id}/archive`, { method: "POST" });

    const inferredActive = insertMemoryNode(source.db, {
      botId: source.bot.id,
      path: "notes",
      title: "Auto inferred",
      body: "Auto inferred body.",
      confidence: "inferred",
      origin: "auto",
      sourceChatId: sourceChat.id,
      sourceMessageId: sourceMessage.id,
      sourceQuote: "Auto source quote.",
      expiresAt: "2033-01-01T00:00:00.000Z",
      now: "2026-02-03T04:05:06.000Z",
    });
    const inferredArchived = insertMemoryNode(source.db, {
      botId: source.bot.id,
      path: "notes",
      title: "Archived inferred",
      body: "Archived inferred body.",
      status: "archived",
      confidence: "inferred",
      origin: "auto",
      sourceQuote: "Archived auto quote.",
      archivedAt: "2026-02-04T05:06:07.000Z",
      archiveReason: "obsolete",
      now: "2026-02-03T04:05:06.000Z",
    });
    const shared = await createMemory(source.base, {
      botId: null,
      path: "rules",
      title: "Shared export",
      body: "Shared export body.",
    });
    const other = await createMemory(source.base, {
      botId: source.other.id,
      path: "profile",
      title: "Other source",
      body: "Other source body.",
    });

    const exportedResponse = await fetch(`${source.base}/v1/memory/export`);
    expect(exportedResponse.status).toBe(200);
    const exported = (await exportedResponse.json()) as {
      version: number;
      exportedAt: string;
      botId: string | null;
      settings: Record<string, unknown>;
      memories: MemoryV2[];
    };
    expect(exported.version).toBe(2);
    expect(exported.botId).toBeNull();
    expect(exported.memories).toHaveLength(7);
    const exportedActive = exported.memories.find((item) => item.title === "Roundtrip active new");
    const exportedSnapshot = exported.memories.find((item) => item.title === "Roundtrip active");
    const exportedManual = exported.memories.find((item) => item.title === "Manual archived");
    expect(exportedActive).toBeDefined();
    expect(exportedSnapshot).toBeDefined();
    expect(exportedManual).toBeDefined();

    const target = harness();
    for (const bot of [source.bot, source.other]) {
      target.db.run(
        "INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
        [bot.id, bot.name, bot.instructions, bot.provider, bot.model, bot.createdAt, bot.updatedAt],
      );
    }
    const importedResponse = await sendJson(target.base, "POST", "/v1/memory/import", exported);
    expect(importedResponse.status).toBe(200);
    const imported = (await importedResponse.json()) as {
      imported: { added: number; confirmed: number; existing: number };
      memories: MemoryV2[];
    };
    expect(imported.imported).toEqual({ added: 7, confirmed: 0, existing: 0 });
    expect(imported.memories).toHaveLength(7);

    const targetMemories = await listMemories(target.base, {
      botId: source.bot.id,
      status: "all",
      includeExpired: "true",
      limit: "200",
    });
    const targetActive = targetMemories.find((item) => item.title === "Roundtrip active new");
    const targetSnapshot = targetMemories.find((item) => item.title === "Roundtrip active");
    const targetManual = targetMemories.find((item) => item.title === "Manual archived");
    const targetInferred = targetMemories.find((item) => item.title === "Auto inferred");
    const targetInferredArchived = targetMemories.find((item) => item.title === "Archived inferred");
    expect(targetActive).toMatchObject({
      botId: source.bot.id,
      path: "profile",
      title: "Roundtrip active new",
      body: "New active roundtrip body.",
      status: "active",
      confidence: "confirmed",
      expiresAt: "2032-03-04T23:59:59.999Z",
      archivedAt: null,
      archiveReason: null,
      supersededBy: null,
      provenance: { origin: "user", sourceChatId: null, sourceMessageId: null, sourceQuote: null },
      createdAt: exportedActive?.createdAt,
      updatedAt: exportedActive?.updatedAt,
    });
    expect(targetActive?.id).not.toBe(exportedActive?.id);
    expect(targetSnapshot).toMatchObject({
      status: "archived",
      confidence: "confirmed",
      archiveReason: "superseded",
      supersededBy: targetActive?.id,
      provenance: { origin: "user" },
    });
    expect(targetSnapshot?.id).not.toBe(exportedSnapshot?.id);
    expect(targetSnapshot?.archivedAt).toBe(exportedSnapshot?.archivedAt);
    expect(targetManual).toMatchObject({
      status: "archived",
      archiveReason: "manual",
      archivedAt: exportedManual?.archivedAt,
    });
    expect(targetInferred).toMatchObject({
      path: "notes",
      title: "Auto inferred",
      body: "Auto inferred body.",
      status: "active",
      confidence: "inferred",
      expiresAt: "2033-01-01T00:00:00.000Z",
      provenance: {
        origin: "auto",
        sourceChatId: null,
        sourceMessageId: null,
        sourceQuote: "Auto source quote.",
      },
      createdAt: "2026-02-03T04:05:06.000Z",
      updatedAt: "2026-02-03T04:05:06.000Z",
    });
    expect(targetInferred?.id).not.toBe(inferredActive.id);
    expect(targetInferredArchived).toMatchObject({
      status: "archived",
      confidence: "inferred",
      archiveReason: "obsolete",
      archivedAt: "2026-02-04T05:06:07.000Z",
      provenance: { origin: "auto", sourceQuote: "Archived auto quote." },
    });
    expect(targetInferredArchived?.id).not.toBe(inferredArchived.id);
    expect(
      await listMemories(target.base, { botId: source.other.id, scope: "bot", status: "all", includeExpired: "true" }),
    ).toEqual([expect.objectContaining({ id: expect.any(String), title: "Other source", botId: source.other.id })]);
    const targetShared = await listMemories(target.base, { botId: source.other.id, scope: "shared", status: "all" });
    expect(targetShared).toEqual([
      expect.objectContaining({ title: "Shared export", botId: null }),
    ]);
    expect(other.id).toBeString();
    expect(shared.id).toBeString();

    const secondResponse = await sendJson(target.base, "POST", "/v1/memory/import", exported);
    expect(secondResponse.status).toBe(200);
    expect(((await secondResponse.json()) as { imported: unknown }).imported).toEqual({
      added: 0,
      confirmed: 0,
      existing: 7,
    });
    expect(
      target.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM memory_nodes").get()?.n,
    ).toBe(7);

    const scopedExport = (await (
      await fetch(`${source.base}/v1/memory/export?botId=${source.bot.id}`)
    ).json()) as { botId: string | null; memories: MemoryV2[] };
    expect(scopedExport.botId).toBe(source.bot.id);
    const scopedImport = await sendJson(target.base, "POST", "/v1/memory/import", scopedExport);
    expect(scopedImport.status).toBe(200);
    expect(((await scopedImport.json()) as { imported: unknown }).imported).toEqual({
      added: 0,
      confirmed: 0,
      existing: 5,
    });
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
