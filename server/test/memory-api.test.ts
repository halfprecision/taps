import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createApp, type App } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Bot } from "../src/domain/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { insertBot } from "../src/store/bots.ts";
import { MockDriver } from "./support/mock-driver.ts";

interface Memory {
  readonly id: string;
  readonly botId: string | null;
  readonly path: string;
  readonly title: string;
  readonly body: string;
  readonly createdAt: string;
  readonly updatedAt: string;
}

interface ApiHarness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly bot: Bot;
  readonly other: Bot;
}

const running: ApiHarness[] = [];

function harness(): ApiHarness {
  const db = openDatabase(":memory:");
  const bot = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
  const other = insertBot(db, { name: "B", instructions: "", provider: "mock", model: "m" });
  const driver = new MockDriver([]);
  const app = createApp({ db, providers: new ProviderRegistry([driver]) });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const base = `http://127.0.0.1:${server.port}`;
  const h: ApiHarness = { db, app, server, base, bot, other };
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

function sendJson(base: string, method: string, path: string, body: unknown): Promise<Response> {
  return fetch(`${base}${path}`, {
    method,
    headers: { "Content-Type": "application/json" },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

async function createMemory(
  base: string,
  input: { botId: string | null; path: string; title: string; body: string },
): Promise<Memory> {
  const response = await sendJson(base, "POST", "/v1/memories", input);
  expect(response.status).toBe(201);
  return ((await response.json()) as { memory: Memory }).memory;
}

function listUrl(base: string, params: Record<string, string>): string {
  return `${base}/v1/memories?${new URLSearchParams(params).toString()}`;
}

describe("memories HTTP API", () => {
  test("create, get, list and the memory shape", async () => {
    const h = harness();
    const created = await sendJson(h.base, "POST", "/v1/memories", {
      botId: h.bot.id,
      path: "world/paris",
      title: "  Trip  ",
      body: "  Pack light.  ",
    });
    expect(created.status).toBe(201);
    const memory = ((await created.json()) as { memory: Memory }).memory;
    expect(Object.keys(memory).sort()).toEqual([
      "body",
      "botId",
      "createdAt",
      "id",
      "path",
      "title",
      "updatedAt",
    ]);
    expect(memory).toMatchObject({
      botId: h.bot.id,
      path: "world/paris",
      title: "Trip",
      body: "Pack light.",
    });
    expect(memory.createdAt).toBe(memory.updatedAt);

    const got = await fetch(`${h.base}/v1/memories/${memory.id}`);
    expect(got.status).toBe(200);
    expect(((await got.json()) as { memory: Memory }).memory).toEqual(memory);

    const shared = await createMemory(h.base, {
      botId: null,
      path: "rules",
      title: "Shared rule",
      body: "Be kind.",
    });
    expect(shared.botId).toBeNull();
    expect((await fetch(`${h.base}/v1/memories/${shared.id}`)).status).toBe(200);

    const empty = await fetch(`${h.base}/v1/memories?q=absentword`);
    expect(empty.status).toBe(200);
    expect(await empty.json()).toEqual({ memories: [] });
  });

  test("create validation and unknown bot", async () => {
    const h = harness();
    const bad: [unknown, string | undefined][] = [
      [{ path: "rules", title: "t", body: "b" }, "botId"],
      [{ botId: 5, path: "rules", title: "t", body: "b" }, "botId"],
      [{ botId: "", path: "rules", title: "t", body: "b" }, "botId"],
      [{ botId: "missing", path: "rules", title: "t", body: "b" }, undefined],
      [{ botId: h.bot.id, title: "t", body: "b" }, "path"],
      [{ botId: h.bot.id, path: "rules", body: "b" }, "title"],
      [{ botId: h.bot.id, path: "rules", title: "t" }, "body"],
      [{ botId: h.bot.id, path: "Rules", title: "t", body: "b" }, "path"],
      [{ botId: h.bot.id, path: "rules", title: " ", body: "b" }, "title"],
      [{ botId: h.bot.id, path: "rules", title: "t", body: "b".repeat(4001) }, "body"],
      [{ botId: h.bot.id, path: "rules", title: "t", body: "b", extra: true }, "extra"],
    ];
    for (const [body, field] of bad) {
      const response = await sendJson(h.base, "POST", "/v1/memories", body);
      if (body !== null && typeof body === "object" && (body as { botId?: unknown }).botId === "missing") {
        expect(response.status).toBe(404);
        expect(await response.json()).toMatchObject({ error: "not_found" });
      } else {
        expect(response.status, JSON.stringify(body)).toBe(400);
        const error = (await response.json()) as { error: string; message: string };
        expect(error.error).toBe("invalid_request");
        if (field !== undefined) expect(error.message).toContain(field);
      }
    }
    const badJson = await sendJson(h.base, "POST", "/v1/memories", "{nope");
    expect(badJson.status).toBe(400);
    expect(await badJson.json()).toMatchObject({ error: "invalid_json" });

    const wrongType = await fetch(`${h.base}/v1/memories`, {
      method: "POST",
      headers: { "Content-Type": "text/plain" },
      body: "hello",
    });
    expect(wrongType.status).toBe(415);
  });

  test("list filters by bot, path, query and limit, ordering newest first", async () => {
    const h = harness();
    const own = await createMemory(h.base, {
      botId: h.bot.id,
      path: "rules",
      title: "Alpha beta rule",
      body: "alpha beta",
    });
    const other = await createMemory(h.base, {
      botId: h.other.id,
      path: "rules",
      title: "Alpha gamma rule",
      body: "alpha gamma",
    });
    const shared = await createMemory(h.base, {
      botId: null,
      path: "world/paris",
      title: "Place",
      body: "river alpha",
    });
    const exactWorld = await createMemory(h.base, {
      botId: h.bot.id,
      path: "world",
      title: "World",
      body: "exact alpha",
    });
    h.db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-01T00:00:00.000Z", own.id]);
    h.db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-02T00:00:00.000Z", other.id]);
    h.db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-03T00:00:00.000Z", shared.id]);
    h.db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-04T00:00:00.000Z", exactWorld.id]);

    const all = (await (await fetch(listUrl(h.base, {}))).json()) as { memories: Memory[] };
    expect(all.memories.map((memory) => memory.id)).toEqual([exactWorld.id, shared.id, other.id, own.id]);
    const emptyParams = await fetch(`${h.base}/v1/memories?botId=&path=&q=&limit=`);
    expect(emptyParams.status).toBe(200);
    expect(((await emptyParams.json()) as { memories: Memory[] }).memories).toHaveLength(4);

    const scoped = (await (await fetch(listUrl(h.base, { botId: h.bot.id }))).json()) as { memories: Memory[] };
    expect(scoped.memories.map((memory) => memory.id)).toEqual([exactWorld.id, shared.id, own.id]);

    const exact = (await (await fetch(listUrl(h.base, { path: "world" }))).json()) as { memories: Memory[] };
    expect(exact.memories.map((memory) => memory.id)).toEqual([exactWorld.id]);
    const below = (await (await fetch(listUrl(h.base, { path: "world/" }))).json()) as { memories: Memory[] };
    expect(below.memories.map((memory) => memory.id)).toEqual([shared.id]);

    const searched = (await (await fetch(listUrl(h.base, { q: "alpha" }))).json()) as { memories: Memory[] };
    expect(searched.memories.map((memory) => memory.id).sort()).toEqual(
      [own.id, other.id, shared.id, exactWorld.id].sort(),
    );
    const allWords = (await (await fetch(listUrl(h.base, { q: "alpha beta" }))).json()) as { memories: Memory[] };
    expect(allWords.memories.map((memory) => memory.id)).toEqual([own.id]);
    const searchScoped = (await (
      await fetch(listUrl(h.base, { q: "alpha", botId: h.other.id }))
    ).json()) as { memories: Memory[] };
    expect(searchScoped.memories.map((memory) => memory.id).sort()).toEqual([other.id, shared.id].sort());
    const searchPath = (await (
      await fetch(listUrl(h.base, { q: "alpha", path: "world/" }))
    ).json()) as { memories: Memory[] };
    expect(searchPath.memories.map((memory) => memory.id)).toEqual([shared.id]);

    const limited = (await (await fetch(listUrl(h.base, { limit: "1" }))).json()) as { memories: Memory[] };
    expect(limited.memories.map((memory) => memory.id)).toEqual([exactWorld.id]);
  });

  test("list rejects bad filters and limit, and wrong methods return 405 with Allow", async () => {
    const h = harness();
    for (const query of ["path=World", "path=a%2F%2Fb", `q=${"a".repeat(501)}`, "q=%20%20", "limit=0", "limit=abc", "limit=201"]) {
      const response = await fetch(`${h.base}/v1/memories?${query}`);
      expect(response.status, query).toBe(400);
      expect(await response.json()).toMatchObject({ error: "invalid_request" });
    }
    const wrongListMethod = await fetch(`${h.base}/v1/memories`, { method: "DELETE" });
    expect(wrongListMethod.status).toBe(405);
    expect(wrongListMethod.headers.get("allow")).toBe("GET, POST");
    expect(await wrongListMethod.json()).toMatchObject({ error: "method_not_allowed" });

    const memory = await createMemory(h.base, { botId: null, path: "rules", title: "t", body: "b" });
    const wrongItemMethod = await fetch(`${h.base}/v1/memories/${memory.id}`, { method: "POST" });
    expect(wrongItemMethod.status).toBe(405);
    expect(wrongItemMethod.headers.get("allow")).toBe("GET, PATCH, DELETE");
    expect(await wrongItemMethod.json()).toMatchObject({ error: "method_not_allowed" });

    expect((await fetch(`${h.base}/v1/memories/${memory.id}/extra`)).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memories/missing`)).status).toBe(404);
  });

  test("a bad q names the parameter the client sent", async () => {
    const h = harness();
    const response = await fetch(`${h.base}/v1/memories?q=${"a".repeat(501)}`);
    expect(response.status).toBe(400);
    expect(((await response.json()) as { message: string }).message).toContain('"q"');
  });

  test("PATCH updates fields, bumps updatedAt and rejects bad bodies", async () => {
    const h = harness();
    const memory = await createMemory(h.base, {
      botId: h.bot.id,
      path: "rules",
      title: "Old title",
      body: "Old body",
    });
    const old = "2000-01-01T00:00:00.000Z";
    h.db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", [old, memory.id]);

    const patched = await sendJson(h.base, "PATCH", `/v1/memories/${memory.id}`, {
      path: "workstreams/launch",
      title: "New title",
    });
    expect(patched.status).toBe(200);
    const updated = ((await patched.json()) as { memory: Memory }).memory;
    expect(updated).toMatchObject({
      id: memory.id,
      botId: h.bot.id,
      path: "workstreams/launch",
      title: "New title",
      body: "Old body",
      createdAt: memory.createdAt,
    });
    expect(updated.updatedAt > old).toBe(true);
    expect(updated.updatedAt).not.toBe(old);

    const bodyOnly = await sendJson(h.base, "PATCH", `/v1/memories/${memory.id}`, { body: "Replacement body" });
    expect(bodyOnly.status).toBe(200);
    expect(((await bodyOnly.json()) as { memory: Memory }).memory.body).toBe("Replacement body");

    const badBodies: [unknown, string?][] = [
      [{}, "update"],
      [{ path: "Bad Path" }, "path"],
      [{ title: "" }, "title"],
      [{ body: "b".repeat(4001) }, "body"],
      [{ botId: h.other.id }, "botId"],
      [{ botId: h.bot.id }, "botId"],
      [{ title: "ok", extra: 1 }, "extra"],
    ];
    for (const [body, field] of badBodies) {
      const response = await sendJson(h.base, "PATCH", `/v1/memories/${memory.id}`, body);
      expect(response.status, JSON.stringify(body)).toBe(400);
      const error = (await response.json()) as { error: string; message: string };
      expect(error.error).toBe("invalid_request");
      if (field !== undefined) expect(error.message).toContain(field);
    }
    expect((await sendJson(h.base, "PATCH", "/v1/memories/missing", { title: "x" })).status).toBe(404);
  });

  test("DELETE is permanent, returns 204 and removes the memory from search", async () => {
    const h = harness();
    const memory = await createMemory(h.base, {
      botId: h.bot.id,
      path: "rules",
      title: "Findme title",
      body: "uniqueforgottenword",
    });
    const beforeDelete = (await (
      await fetch(listUrl(h.base, { q: "uniqueforgottenword" }))
    ).json()) as { memories: Memory[] };
    expect(beforeDelete.memories).toHaveLength(1);

    const removed = await fetch(`${h.base}/v1/memories/${memory.id}`, { method: "DELETE" });
    expect(removed.status).toBe(204);
    expect(await removed.text()).toBe("");
    expect((await fetch(`${h.base}/v1/memories/${memory.id}`)).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memories/${memory.id}`, { method: "DELETE" })).status).toBe(404);
    expect((await fetch(`${h.base}/v1/memories/missing`, { method: "DELETE" })).status).toBe(404);
    const found = (await (
      await fetch(listUrl(h.base, { q: "uniqueforgottenword" }))
    ).json()) as { memories: Memory[] };
    expect(found.memories).toEqual([]);
    const all = (await (await fetch(listUrl(h.base, {}))).json()) as { memories: Memory[] };
    expect(all.memories).toEqual([]);
  });
});
