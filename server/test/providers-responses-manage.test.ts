import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createApp, type App, type ProviderManagementOptions } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { getProvider } from "../src/store/providers.ts";

interface Harness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
}

interface UpstreamRequest {
  readonly method: string;
  readonly path: string;
  readonly authorization: string | null;
  readonly body: Record<string, unknown>;
}

interface Upstream {
  readonly url: string;
  readonly requests: UpstreamRequest[];
}

const harnesses: Harness[] = [];
const upstreams: Server<undefined>[] = [];
const dirs: string[] = [];

function fakeKey(suffix = "1234"): string {
  return ["sk", "test", "example", "key", suffix].join("-");
}

afterEach(async () => {
  for (const h of harnesses.splice(0)) {
    await h.app.shutdown().catch(() => {});
    await h.server.stop(true);
    try {
      h.db.close();
    } catch {
      // Already closed.
    }
  }
  for (const server of upstreams.splice(0)) {
    await server.stop(true);
  }
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

async function startHarness(options: { dbPath?: string; management?: ProviderManagementOptions } = {}): Promise<Harness> {
  const db = openDatabase(options.dbPath ?? ":memory:");
  const app = createApp({
    db,
    providers: new ProviderRegistry([]),
    providerManagement: options.management,
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const h: Harness = { db, app, server, base: `http://127.0.0.1:${server.port}` };
  harnesses.push(h);
  return h;
}

async function stopHarness(h: Harness): Promise<void> {
  const index = harnesses.indexOf(h);
  if (index >= 0) harnesses.splice(index, 1);
  await h.app.shutdown().catch(() => {});
  await h.server.stop(true);
  h.db.close();
}

function tempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "taps-responses-"));
  dirs.push(dir);
  return dir;
}

function sseEvent(type: string, payload: Record<string, unknown> = {}): string {
  return `event: ${type}\ndata: ${JSON.stringify({ type, ...payload })}\n\n`;
}

function sseResponse(chunks: readonly string[]): Response {
  const encoder = new TextEncoder();
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      for (const chunk of chunks) controller.enqueue(encoder.encode(chunk));
      controller.close();
    },
  });
  return new Response(stream, { headers: { "Content-Type": "text/event-stream" } });
}

async function startUpstream(options: { text?: string; models?: string[] } = {}): Promise<Upstream> {
  const requests: UpstreamRequest[] = [];
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request) {
      const url = new URL(request.url);
      let body: Record<string, unknown> = {};
      if (request.method === "POST") {
        body = (await request.json()) as Record<string, unknown>;
      }
      requests.push({
        method: request.method,
        path: url.pathname,
        authorization: request.headers.get("authorization"),
        body,
      });
      if (request.method === "GET" && url.pathname === "/v1/models") {
        return Response.json({ data: (options.models ?? ["gpt-5"]).map((id) => ({ id })) });
      }
      if (request.method === "POST" && url.pathname === "/v1/responses") {
        const args = JSON.stringify({ text: options.text ?? "from-responses" });
        return sseResponse([
          sseEvent("response.output_item.added", {
            output_index: 0,
            item: { id: "fc_1", type: "function_call", call_id: "call_1", name: "send_message", arguments: "" },
          }),
          sseEvent("response.function_call_arguments.delta", {
            item_id: "fc_1",
            output_index: 0,
            delta: args,
          }),
          sseEvent("response.function_call_arguments.done", {
            item_id: "fc_1",
            output_index: 0,
            arguments: args,
          }),
          sseEvent("response.output_item.done", {
            output_index: 0,
            item: {
              id: "fc_1",
              type: "function_call",
              call_id: "call_1",
              name: "send_message",
              arguments: args,
            },
          }),
          sseEvent("response.completed", { response: { status: "completed" } }),
        ]);
      }
      return Response.json({ error: "unexpected" }, { status: 500 });
    },
  });
  upstreams.push(server);
  return { url: `http://127.0.0.1:${server.port}`, requests };
}

function postJson(base: string, path: string, body: unknown): Promise<Response> {
  return fetch(`${base}${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
}

function patchJson(base: string, path: string, body: unknown): Promise<Response> {
  return fetch(`${base}${path}`, {
    method: "PATCH",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
}

async function createBotAndChat(base: string, provider: string, model = "m"): Promise<{ botId: string; chatId: string }> {
  const botResponse = await postJson(base, "/v1/bots", { name: "Bot", provider, model });
  expect(botResponse.status).toBe(201);
  const bot = ((await botResponse.json()) as { bot: { id: string } }).bot;
  const chatResponse = await postJson(base, "/v1/chats", { botId: bot.id, title: "chat" });
  expect(chatResponse.status).toBe(201);
  const chat = ((await chatResponse.json()) as { chat: { id: string } }).chat;
  return { botId: bot.id, chatId: chat.id };
}

async function sendTurn(base: string, chatId: string, text: string): Promise<string> {
  const response = await postJson(base, `/v1/chats/${chatId}/messages`, { text });
  expect(response.status).toBe(200);
  return response.text();
}

describe("managed openai-responses providers", () => {
  test("creates, lists, updates and validates openai-responses providers", async () => {
    const h = await startHarness();
    const key = fakeKey("aaaa");
    const listing = (await (await fetch(`${h.base}/v1/providers`)).json()) as {
      presets: Array<Record<string, unknown>>;
    };
    expect(listing.presets.find((preset) => preset["id"] === "openai")).toEqual({
      id: "openai",
      name: "OpenAI",
      kind: "openai-responses",
      baseUrl: "https://api.openai.com/v1",
      key: "required",
      keyUrl: "https://platform.openai.com/api-keys",
    });

    const created = await postJson(h.base, "/v1/providers", {
      kind: "openai-responses",
      name: "OpenAI Default",
      apiKey: key,
      defaultModel: "gpt-5",
      reasoningEffort: "high",
    });
    expect(created.status).toBe(201);
    const createdText = await created.text();
    expect(createdText).not.toContain(key);
    expect((JSON.parse(createdText) as { provider: Record<string, unknown> }).provider).toEqual({
      id: "openai-default",
      name: "OpenAI Default",
      kind: "openai-responses",
      available: true,
      capabilities: { toolCalls: "native", streaming: true },
      preset: "openai",
      source: "managed",
      enabled: true,
      defaultModel: "gpt-5",
      baseUrl: "https://api.openai.com/v1",
      hasApiKey: true,
      apiKeyPreview: `${key.slice(0, 3)}...${key.slice(-4)}`,
      reasoningEffort: "high",
    });

    for (const effort of ["minimal", "low", "medium", "high", null]) {
      const response = await postJson(h.base, "/v1/providers", {
        kind: "openai-responses",
        name: `Effort ${String(effort)}`,
        baseUrl: "https://api.example.com/v1",
        ...(effort === null ? { reasoningEffort: null } : { reasoningEffort: effort }),
      });
      expect(response.status).toBe(201);
      expect(
        ((await response.json()) as { provider: Record<string, unknown> }).provider["reasoningEffort"],
      ).toBe(effort);
    }
    const omitted = await postJson(h.base, "/v1/providers", {
      kind: "openai-responses",
      name: "Effort Omitted",
      baseUrl: "https://api.example.com/v1",
    });
    expect(omitted.status).toBe(201);
    expect(
      ((await omitted.json()) as { provider: Record<string, unknown> }).provider["reasoningEffort"],
    ).toBeNull();

    for (const bad of [
      { kind: "openai-responses", name: "Bad Effort", baseUrl: "https://api.example.com/v1", reasoningEffort: "extreme" },
      { kind: "openai-responses", name: "Bad Effort Number", baseUrl: "https://api.example.com/v1", reasoningEffort: 5 },
      { kind: "openai-responses", name: "Bad Url", baseUrl: "ftp://example.com/v1" },
      { kind: "openai-responses", name: "Query Url", baseUrl: "https://example.com/v1?x=1" },
      { kind: "chat-completions", name: "Chat Effort", baseUrl: "https://api.example.com/v1", reasoningEffort: "high" },
      { kind: "codex-cli", name: "Cli Effort", reasoningEffort: "high" },
    ]) {
      const response = await postJson(h.base, "/v1/providers", bad);
      expect(response.status, JSON.stringify(bad)).toBe(400);
    }

    const listingText = await (await fetch(`${h.base}/v1/providers`)).text();
    expect(listingText).not.toContain(key);
    const providers = (JSON.parse(listingText) as { providers: Array<Record<string, unknown>> }).providers;
    const listed = providers.find((provider) => provider["id"] === "openai-default");
    expect(listed).toMatchObject({
      kind: "openai-responses",
      baseUrl: "https://api.openai.com/v1",
      hasApiKey: true,
      apiKeyPreview: `${key.slice(0, 3)}...${key.slice(-4)}`,
      reasoningEffort: "high",
    });

    const updated = await patchJson(h.base, "/v1/providers/openai-default", { reasoningEffort: "low" });
    expect(updated.status).toBe(200);
    expect(((await updated.json()) as { provider: Record<string, unknown> }).provider["reasoningEffort"]).toBe("low");

    const renamed = await patchJson(h.base, "/v1/providers/openai-default", { name: "Renamed" });
    expect(renamed.status).toBe(200);
    expect((await renamed.json()) as unknown).toMatchObject({
      provider: { name: "Renamed", reasoningEffort: "low" },
    });

    const cleared = await patchJson(h.base, "/v1/providers/openai-default", { reasoningEffort: null });
    expect(cleared.status).toBe(200);
    expect(((await cleared.json()) as { provider: Record<string, unknown> }).provider["reasoningEffort"]).toBeNull();

    const badPatch = await patchJson(h.base, "/v1/providers/openai-default", { reasoningEffort: "extreme" });
    expect(badPatch.status).toBe(400);
    expect(await badPatch.json()).toMatchObject({ error: "invalid_request" });
  });

  test("chat-completions providers remain compatible and reject reasoningEffort", async () => {
    const h = await startHarness();
    const created = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Chat API",
      baseUrl: "https://api.example.com/v1",
      reasoningEffort: "low",
    });
    expect(created.status).toBe(400);

    const ok = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Chat API",
      baseUrl: "https://api.example.com/v1",
    });
    expect(ok.status).toBe(201);
    const body = (await ok.json()) as { provider: Record<string, unknown> };
    expect(body.provider).toMatchObject({ kind: "chat-completions", baseUrl: "https://api.example.com/v1" });
    expect("reasoningEffort" in body.provider).toBe(false);
    const patch = await patchJson(h.base, "/v1/providers/chat-api", { reasoningEffort: "low" });
    expect(patch.status).toBe(400);
  });

  test("turns hit /responses with saved reasoning effort before and after a restart", async () => {
    const upstream = await startUpstream({ text: "from-responses" });
    const dir = tempDir();
    const dbPath = join(dir, "taps.sqlite");
    const key = fakeKey("bbbb");
    const first = await startHarness({ dbPath });
    const created = await postJson(first.base, "/v1/providers", {
      kind: "openai-responses",
      name: "Responses API",
      baseUrl: `${upstream.url}/v1`,
      apiKey: key,
      defaultModel: "gpt-5",
      reasoningEffort: "medium",
    });
    expect(created.status).toBe(201);
    const { chatId } = await createBotAndChat(first.base, "responses-api", "gpt-5");

    const firstTurn = await sendTurn(first.base, chatId, "hello");
    expect(firstTurn).toContain("turn.completed");
    const firstRequest = upstream.requests.at(-1);
    expect(firstRequest?.path).toBe("/v1/responses");
    expect(firstRequest?.authorization).toBe(`Bearer ${key}`);
    expect(firstRequest?.body["model"]).toBe("gpt-5");
    expect(firstRequest?.body["reasoning"]).toEqual({ effort: "medium" });

    const patched = await patchJson(first.base, "/v1/providers/responses-api", { reasoningEffort: "high" });
    expect(patched.status).toBe(200);
    const secondTurn = await sendTurn(first.base, chatId, "again");
    expect(secondTurn).toContain("turn.completed");
    expect(upstream.requests.at(-1)?.body["reasoning"]).toEqual({ effort: "high" });
    await stopHarness(first);

    const second = await startHarness({ dbPath });
    expect(getProvider(second.db, "responses-api")?.reasoningEffort).toBe("high");
    const listed = (await (await fetch(`${second.base}/v1/providers`)).json()) as {
      providers: Array<Record<string, unknown>>;
    };
    expect(listed.providers.find((provider) => provider["id"] === "responses-api")).toMatchObject({
      kind: "openai-responses",
      baseUrl: `${upstream.url}/v1`,
      reasoningEffort: "high",
      preset: null,
    });
    const { chatId: restartedChat } = await createBotAndChat(second.base, "responses-api", "gpt-5");
    const thirdTurn = await sendTurn(second.base, restartedChat, "after restart");
    expect(thirdTurn).toContain("turn.completed");
    const restartedRequest = upstream.requests.at(-1);
    expect(restartedRequest?.path).toBe("/v1/responses");
    expect(restartedRequest?.authorization).toBe(`Bearer ${key}`);
    expect(restartedRequest?.body["reasoning"]).toEqual({ effort: "high" });
  });

  test("POST /v1/providers/test uses the Responses driver for saved providers and kind checks", async () => {
    const upstream = await startUpstream({ models: ["gpt-5"] });
    const h = await startHarness();
    const key = fakeKey("cccc");
    const created = await postJson(h.base, "/v1/providers", {
      kind: "openai-responses",
      name: "Responses API",
      baseUrl: `${upstream.url}/v1`,
      apiKey: key,
      reasoningEffort: "low",
    });
    expect(created.status).toBe(201);

    const testSaved = await postJson(h.base, "/v1/providers/test", {
      providerId: "responses-api",
      model: "gpt-5",
    });
    expect(testSaved.status).toBe(200);
    const savedText = await testSaved.text();
    expect(savedText).not.toContain(key);
    expect(JSON.parse(savedText)).toEqual({
      ok: true,
      keyVerified: true,
      reply: "received",
      models: [],
      suggestedModel: null,
      modelsTruncated: false,
    });
    const savedRequest = upstream.requests.at(-1);
    expect(savedRequest?.path).toBe("/v1/responses");
    expect(savedRequest?.authorization).toBe(`Bearer ${key}`);
    expect(savedRequest?.body["reasoning"]).toEqual({ effort: "low" });

    const models = await postJson(h.base, "/v1/providers/test", { providerId: "responses-api" });
    expect(models.status).toBe(200);
    expect(await models.json()).toMatchObject({
      ok: true,
      reply: "not_tested",
      models: [{ id: "gpt-5", name: "gpt-5" }],
    });
    expect(upstream.requests.at(-1)?.path).toBe("/v1/models");

    const byKind = await postJson(h.base, "/v1/providers/test", {
      kind: "openai-responses",
      baseUrl: `${upstream.url}/v1`,
      apiKey: key,
      model: "gpt-5",
      reasoningEffort: "minimal",
    });
    expect(byKind.status).toBe(200);
    expect(upstream.requests.at(-1)?.path).toBe("/v1/responses");
    expect(upstream.requests.at(-1)?.body["reasoning"]).toEqual({ effort: "minimal" });

    const badKindTest = await postJson(h.base, "/v1/providers/test", {
      kind: "openai-responses",
      baseUrl: `${upstream.url}/v1`,
      reasoningEffort: "extreme",
    });
    expect(badKindTest.status).toBe(400);
  });
});
