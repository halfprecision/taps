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
import { insertChat } from "../src/store/chats.ts";
import { insertMemoryNode } from "../src/store/memory.ts";
import { insertMessage } from "../src/store/messages.ts";
import { insertPage } from "../src/store/pages.ts";
import { insertTask } from "../src/store/tasks.ts";
import { insertTurn } from "../src/store/turns.ts";
import { MockDriver } from "./support/mock-driver.ts";

interface Harness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly bot: Bot;
  readonly token: string | undefined;
}

const running: Harness[] = [];

function harness(token?: string): Harness {
  const db = openDatabase(":memory:");
  const bot = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
  const app = createApp({
    db,
    providers: new ProviderRegistry([new MockDriver([], "mock")]),
    ...(token === undefined ? {} : { providerManagement: { adminToken: token } }),
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const base = `http://127.0.0.1:${server.port}`;
  const h: Harness = { db, app, server, base, bot, token };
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

async function errorBody(response: Response): Promise<{ error: string; message: string }> {
  return (await response.json()) as { error: string; message: string };
}

describe("GET /v1/search authentication", () => {
  test("enforces the admin token and accepts bearer and X-Taps-Admin-Token headers", async () => {
    const h = harness("search-secret");
    const missing = await fetch(`${h.base}/v1/search?q=hello`);
    expect(missing.status).toBe(401);
    expect(await errorBody(missing)).toMatchObject({ error: "admin_token_required" });
    expect(missing.headers.get("www-authenticate")).toBe("Bearer");

    const wrong = await fetch(`${h.base}/v1/search?q=hello`, {
      headers: { Authorization: "Bearer nope" },
    });
    expect(wrong.status).toBe(401);
    expect(await errorBody(wrong)).toMatchObject({ error: "admin_token_invalid" });
    expect(wrong.headers.get("www-authenticate")).toBe("Bearer");

    const bearer = await fetch(`${h.base}/v1/search?q=hello`, {
      headers: { Authorization: "Bearer search-secret" },
    });
    expect(bearer.status).toBe(200);
    expect(await bearer.json()).toEqual({ query: "hello", results: [] });

    const header = await fetch(`${h.base}/v1/search?q=hello`, {
      headers: { "X-Taps-Admin-Token": "search-secret" },
    });
    expect(header.status).toBe(200);
  });

  test("allows requests when no admin token is configured", async () => {
    const h = harness();
    const response = await fetch(`${h.base}/v1/search?q=hello`);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ query: "hello", results: [] });
  });
});

describe("GET /v1/search validation", () => {
  test("rejects bad query parameters and non-GET methods", async () => {
    const h = harness("token");
    const auth = { Authorization: "Bearer token" };
    const cases: Array<[string, string]> = [
      ["types=unknown", "types"],
      ["types=chats,unknown", "types"],
      ["types=chats,,pages", "types"],
      ["types=chats,", "types"],
      ["types=,chats", "types"],
      ["limit=abc", "whole number"],
      ["limit=1.5", "whole number"],
      ["limit=-1", "whole number"],
      ["limit=0", "between 1 and 50"],
      ["limit=51", "between 1 and 50"],
      [`q=${encodeURIComponent("x".repeat(501))}`, "at most 500"],
    ];
    for (const [query, fragment] of cases) {
      const response = await fetch(`${h.base}/v1/search?${query}`, { headers: auth });
      expect(response.status, query).toBe(400);
      const body = await errorBody(response);
      expect(body.error, query).toBe("invalid_request");
      expect(body.message, query).toContain(fragment);
    }

    const post = await fetch(`${h.base}/v1/search?q=hello`, {
      method: "POST",
      headers: auth,
    });
    expect(post.status).toBe(405);
    expect(post.headers.get("allow")).toBe("GET");
    expect((await errorBody(post)).error).toBe("method_not_allowed");

    const deleteResponse = await fetch(`${h.base}/v1/search?q=hello`, {
      method: "DELETE",
      headers: auth,
    });
    expect(deleteResponse.status).toBe(405);
    expect(deleteResponse.headers.get("allow")).toBe("GET");

    // Empty and punctuation-only queries are valid and return no results.
    for (const query of ["", "q=", "q=%20%20", "q=---%20***%20???"]) {
      const response = await fetch(`${h.base}/v1/search?${query}`, { headers: auth });
      expect(response.status, query).toBe(200);
      const body = (await response.json()) as { query: string; results: unknown[] };
      expect(body.results, query).toEqual([]);
    }
    const blank = await fetch(`${h.base}/v1/search?q=%20%20`, { headers: auth });
    expect(await blank.json()).toEqual({ query: "", results: [] });
  });
});

describe("GET /v1/search results", () => {
  test("returns typed results with target ids for all five types and filters by types", async () => {
    const h = harness();
    const chat = insertChat(h.db, { botId: h.bot.id, title: "Sharedtoken chat" });
    const turn = insertTurn(h.db, { chatId: chat.id, provider: "mock", model: "m" });
    const message = insertMessage(h.db, {
      chatId: chat.id,
      turnId: turn.id,
      role: "assistant",
      visibility: "visible",
      status: "complete",
      blocks: [{ type: "text", text: "A sharedtoken message" }],
    });
    insertMessage(h.db, {
      chatId: chat.id,
      turnId: turn.id,
      role: "assistant",
      visibility: "internal",
      status: "complete",
      blocks: [{ type: "text", text: "Hidden sharedtoken internal" }],
    });
    const page = insertPage(h.db, {
      botId: h.bot.id,
      chatId: chat.id,
      title: "Sharedtoken page",
      summary: "Summary",
      contentType: "markdown",
      content: "Page content sharedtoken",
      author: "user",
    });
    const task = insertTask(h.db, {
      botId: h.bot.id,
      chatId: chat.id,
      title: "Sharedtoken task",
      prompt: "Do sharedtoken work",
    });
    const memory = insertMemoryNode(h.db, {
      botId: h.bot.id,
      title: "Sharedtoken memory",
      body: "Remember sharedtoken",
      sourceChatId: chat.id,
      sourceMessageId: message.id,
    });

    const response = await fetch(`${h.base}/v1/search?q=${encodeURIComponent("  sharedtoken ")}&limit=50`);
    expect(response.status).toBe(200);
    const body = (await response.json()) as {
      query: string;
      results: Array<Record<string, unknown>>;
    };
    expect(body.query).toBe("sharedtoken");
    expect(body.results).toHaveLength(5);
    const byType = new Map(body.results.map((item) => [item["type"], item]));
    expect(byType.get("chat")).toMatchObject({
      type: "chat",
      id: chat.id,
      title: "Sharedtoken chat",
      chatId: chat.id,
      messageId: null,
      pageId: null,
      taskId: null,
      memoryId: null,
    });
    expect(byType.get("message")).toMatchObject({
      type: "message",
      id: message.id,
      title: "Sharedtoken chat",
      chatId: chat.id,
      messageId: message.id,
      pageId: null,
      taskId: null,
      memoryId: null,
    });
    expect(byType.get("page")).toMatchObject({
      type: "page",
      id: page.id,
      title: "Sharedtoken page",
      chatId: chat.id,
      pageId: page.id,
      messageId: null,
      taskId: null,
      memoryId: null,
    });
    expect(byType.get("task")).toMatchObject({
      type: "task",
      id: task.id,
      title: "Sharedtoken task",
      chatId: chat.id,
      taskId: task.id,
      pageId: null,
      messageId: null,
      memoryId: null,
    });
    expect(byType.get("memory")).toMatchObject({
      type: "memory",
      id: memory.id,
      title: "Sharedtoken memory",
      chatId: chat.id,
      messageId: message.id,
      memoryId: memory.id,
      pageId: null,
      taskId: null,
    });
    for (const item of body.results) {
      expect(typeof item["snippet"]).toBe("string");
      expect(typeof item["updatedAt"]).toBe("string");
    }
    expect(body.results.filter((item) => item["type"] === "message")).toHaveLength(1);

    const filtered = await fetch(`${h.base}/v1/search?q=sharedtoken&types=${encodeURIComponent(" chats , pages,chats ")}`);
    expect(filtered.status).toBe(200);
    const filteredBody = (await filtered.json()) as { query: string; results: Array<{ type: string; id: string }> };
    expect(filteredBody.results.map((item) => item.type).sort()).toEqual(["chat", "page"]);

    const limited = await fetch(`${h.base}/v1/search?q=sharedtoken&limit=1`);
    expect(limited.status).toBe(200);
    expect(((await limited.json()) as { results: unknown[] }).results).toHaveLength(1);
  });
});
