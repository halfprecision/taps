import { afterEach, describe, expect, spyOn, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createApp, type App, type ProviderManagementOptions } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { ChatCompletionsDriver } from "../src/providers/chat-completions.ts";
import { listPresets } from "../src/providers/presets.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { getProvider } from "../src/store/providers.ts";
import {
  createTempDir,
  fakeBunScript,
  printLines,
  readCapture,
  writeBunScript,
  type TempDir,
} from "./support/fake-cli.ts";
import { MockDriver, sendMessageCall } from "./support/mock-driver.ts";

interface Harness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
}

const harnesses: Harness[] = [];
const temps: TempDir[] = [];
const providerServers: Server<undefined>[] = [];
const dirs: string[] = [];

function temp(): TempDir {
  const t = createTempDir();
  temps.push(t);
  return t;
}

function tempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "taps-manage-"));
  dirs.push(dir);
  return dir;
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
  for (const server of providerServers.splice(0)) {
    await server.stop(true);
  }
  for (const t of temps.splice(0)) t.cleanup();
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

interface StartOptions {
  readonly dbPath?: string;
  readonly providers?: ProviderRegistry;
  readonly management?: ProviderManagementOptions;
}

async function startHarness(options: StartOptions = {}): Promise<Harness> {
  const db = openDatabase(options.dbPath ?? ":memory:");
  const providers = options.providers ?? new ProviderRegistry([]);
  const app = createApp({ db, providers, providerManagement: options.management });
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

function fakeKey(suffix = "9f2a"): string {
  return "sk-" + "test-".repeat(4) + suffix;
}

function postJson(
  base: string,
  path: string,
  body: unknown,
  headers: Record<string, string> = {},
): Promise<Response> {
  return fetch(`${base}${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json", ...headers },
    body: JSON.stringify(body),
  });
}

function patchJson(
  base: string,
  path: string,
  body: unknown,
  headers: Record<string, string> = {},
): Promise<Response> {
  return fetch(`${base}${path}`, {
    method: "PATCH",
    headers: { "Content-Type": "application/json", ...headers },
    body: JSON.stringify(body),
  });
}

function deleteReq(base: string, path: string, headers: Record<string, string> = {}): Promise<Response> {
  return fetch(`${base}${path}`, { method: "DELETE", headers });
}

interface SseEvent {
  readonly event: string;
  readonly data: Record<string, unknown>;
}

function parseSse(text: string): SseEvent[] {
  const events: SseEvent[] = [];
  for (const block of text.split("\n\n")) {
    if (block === "" || block.startsWith(":")) continue;
    let event = "";
    let data = "";
    for (const line of block.split("\n")) {
      if (line.startsWith("event: ")) event = line.slice(7);
      else if (line.startsWith("data: ")) data = line.slice(6);
    }
    if (event !== "") events.push({ event, data: JSON.parse(data) as Record<string, unknown> });
  }
  return events;
}

async function sendTurn(base: string, chatId: string, text: string): Promise<SseEvent[]> {
  const response = await postJson(base, `/v1/chats/${chatId}/messages`, { text });
  expect(response.status).toBe(200);
  return parseSse(await response.text());
}

async function lastAssistantText(base: string, chatId: string): Promise<string> {
  const history = (await (await fetch(`${base}/v1/chats/${chatId}/messages`)).json()) as {
    messages: Array<{ role: string; blocks: Array<{ type: string; text?: string }> }>;
  };
  const assistant = [...history.messages].reverse().find((message) => message.role === "assistant");
  if (assistant === undefined) throw new Error("no assistant message");
  return assistant.blocks
    .filter((block) => block.type === "text")
    .map((block) => block.text ?? "")
    .join("");
}

function sseChunk(delta: Record<string, unknown>, finishReason: string | null = null): string {
  return `data: ${JSON.stringify({ choices: [{ delta, finish_reason: finishReason }] })}\n\n`;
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

interface UpstreamRequest {
  readonly path: string;
  readonly authorization: string | null;
  readonly body: Record<string, unknown>;
}

interface UpstreamOptions {
  readonly text: string;
  readonly gate?: Promise<void>;
  readonly onRequest?: () => void;
}

async function startUpstream(options: UpstreamOptions): Promise<{ url: string; requests: UpstreamRequest[] }> {
  const requests: UpstreamRequest[] = [];
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request) {
      const body = (await request.json()) as Record<string, unknown>;
      requests.push({
        path: new URL(request.url).pathname,
        authorization: request.headers.get("authorization"),
        body,
      });
      options.onRequest?.();
      if (options.gate !== undefined) await options.gate;
      const tools = body["tools"];
      const isTask =
        Array.isArray(tools) &&
        tools.some((tool) => {
          if (typeof tool !== "object" || tool === null) return false;
          const fn = (tool as Record<string, unknown>)["function"];
          if (typeof fn !== "object" || fn === null) return false;
          return (fn as Record<string, unknown>)["name"] === "finish_task";
        });
      const name = isTask ? "finish_task" : "send_message";
      const args = JSON.stringify(isTask ? { result: options.text } : { text: options.text });
      return sseResponse([
        sseChunk({
          tool_calls: [{ index: 0, id: "call_0", function: { name, arguments: args } }],
        }),
        sseChunk({}, "tool_calls"),
        "data: [DONE]\n\n",
      ]);
    },
  });
  providerServers.push(server);
  return { url: `http://127.0.0.1:${server.port}`, requests };
}

async function createBotAndChat(base: string, provider: string, model = "m"): Promise<{ bot: Bot; chat: Chat }> {
  const botResponse = await postJson(base, "/v1/bots", { name: "Bot", provider, model });
  expect(botResponse.status).toBe(201);
  const bot = ((await botResponse.json()) as { bot: Bot }).bot;
  const chatResponse = await postJson(base, "/v1/chats", { botId: bot.id, title: "chat" });
  expect(chatResponse.status).toBe(201);
  const chat = ((await chatResponse.json()) as { chat: Chat }).chat;
  return { bot, chat };
}

async function listProviders(base: string, headers: Record<string, string> = {}): Promise<Record<string, unknown>> {
  const response = await fetch(`${base}/v1/providers`, { headers });
  expect(response.status).toBe(200);
  return (await response.json()) as Record<string, unknown>;
}

async function providerEntry(base: string, id: string): Promise<Record<string, unknown> | undefined> {
  const listing = await listProviders(base);
  const providers = listing["providers"] as Array<Record<string, unknown>>;
  return providers.find((provider) => provider["id"] === id);
}

describe("managed providers API", () => {
  test("creates, edits and deletes chat-completions providers and uses them for turns", async () => {
    const one = await startUpstream({ text: "from-one" });
    const two = await startUpstream({ text: "from-two" });
    const h = await startHarness();
    const key1 = fakeKey("a1b2");
    const key2 = fakeKey("c3d4");

    const created = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "My API",
      baseUrl: `${one.url}/v1`,
      apiKey: key1,
      defaultModel: "model-a",
    });
    expect(created.status).toBe(201);
    const createdText = await created.text();
    expect(createdText).not.toContain(key1);
    const createdBody = JSON.parse(createdText) as { provider: Record<string, unknown> };
    expect(createdBody.provider).toEqual({
      id: "my-api",
      name: "My API",
      kind: "chat-completions",
      available: true,
      capabilities: { toolCalls: "native", streaming: true },
      preset: null,
      source: "managed",
      enabled: true,
      defaultModel: "model-a",
      baseUrl: `${one.url}/v1`,
      hasApiKey: true,
      apiKeyPreview: `${key1.slice(0, 3)}...${key1.slice(-4)}`,
    });

    const second = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Second API",
      baseUrl: `${one.url}/v1`,
    });
    expect(second.status).toBe(201);
    const listingText = await (await fetch(`${h.base}/v1/providers`)).text();
    expect(listingText).not.toContain(key1);
    const listing = JSON.parse(listingText) as { providers: Array<{ id: string }> };
    expect(listing.providers.map((provider) => provider.id)).toEqual(["my-api", "second-api"]);

    const { bot, chat } = await createBotAndChat(h.base, "my-api", "model-a");
    expect((await sendTurn(h.base, chat.id, "hello")).at(-1)?.event).toBe("turn.completed");
    expect(await lastAssistantText(h.base, chat.id)).toBe("from-one");
    expect(one.requests).toHaveLength(1);
    expect(one.requests[0]?.authorization).toBe(`Bearer ${key1}`);
    expect(one.requests[0]?.path).toBe("/v1/chat/completions");
    expect(one.requests[0]?.body["model"]).toBe("model-a");

    const patched = await patchJson(h.base, "/v1/providers/my-api", {
      baseUrl: `${two.url}/v1`,
      apiKey: key2,
      name: "Renamed API",
    });
    expect(patched.status).toBe(200);
    const patchedText = await patched.text();
    expect(patchedText).not.toContain(key1);
    expect(patchedText).not.toContain(key2);
    expect((JSON.parse(patchedText) as { provider: Record<string, unknown> }).provider).toMatchObject({
      id: "my-api",
      name: "Renamed API",
      baseUrl: `${two.url}/v1`,
      hasApiKey: true,
      apiKeyPreview: `${key2.slice(0, 3)}...${key2.slice(-4)}`,
    });

    const botPatch = await patchJson(h.base, `/v1/bots/${bot.id}`, { name: "Renamed Bot" });
    expect(botPatch.status).toBe(200);
    expect((await sendTurn(h.base, chat.id, "again")).at(-1)?.event).toBe("turn.completed");
    expect(await lastAssistantText(h.base, chat.id)).toBe("from-two");
    expect(one.requests).toHaveLength(1);
    expect(two.requests).toHaveLength(1);
    expect(two.requests[0]?.authorization).toBe(`Bearer ${key2}`);

    expect((await deleteReq(h.base, "/v1/providers/second-api")).status).toBe(204);
    expect(await providerEntry(h.base, "second-api")).toBeUndefined();
    expect((await deleteReq(h.base, "/v1/providers/missing")).status).toBe(404);
  });

  test("persists providers across restarts and uses the stored key", async () => {
    const upstream = await startUpstream({ text: "stored" });
    const dir = tempDir();
    const dbPath = join(dir, "taps.sqlite");
    const key = fakeKey("f00d");
    const first = await startHarness({ dbPath });
    const created = await postJson(first.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Stored API",
      baseUrl: `${upstream.url}/v1`,
      apiKey: key,
      defaultModel: "m-stored",
    });
    expect(created.status).toBe(201);
    await stopHarness(first);

    const second = await startHarness({ dbPath });
    const entry = await providerEntry(second.base, "stored-api");
    expect(entry).toMatchObject({
      id: "stored-api",
      name: "Stored API",
      source: "managed",
      hasApiKey: true,
      apiKeyPreview: `${key.slice(0, 3)}...${key.slice(-4)}`,
      defaultModel: "m-stored",
    });
    const { chat } = await createBotAndChat(second.base, "stored-api", "m-stored");
    expect((await sendTurn(second.base, chat.id, "hi")).at(-1)?.event).toBe("turn.completed");
    expect(await lastAssistantText(second.base, chat.id)).toBe("stored");
    expect(upstream.requests[0]?.authorization).toBe(`Bearer ${key}`);
  });

  test("never returns or prints the full key and previews long and short keys", async () => {
    const upstream = await startUpstream({ text: "ok" });
    const h = await startHarness();
    const key = fakeKey("1e2f");
    const shortKey = "short-key";
    const spies = [spyOn(console, "log"), spyOn(console, "warn"), spyOn(console, "error")];
    try {
      const created = await postJson(h.base, "/v1/providers", {
        kind: "chat-completions",
        name: "Secret API",
        baseUrl: `${upstream.url}/v1`,
        apiKey: key,
      });
      expect(created.status).toBe(201);
      const createdText = await created.text();
      expect(createdText).not.toContain(key);
      expect((JSON.parse(createdText) as { provider: Record<string, unknown> }).provider["apiKeyPreview"]).toBe(
        `${key.slice(0, 3)}...${key.slice(-4)}`,
      );

      const listText = await (await fetch(`${h.base}/v1/providers`)).text();
      expect(listText).not.toContain(key);
      expect(listText).toContain(`${key.slice(0, 3)}...${key.slice(-4)}`);

      const patched = await patchJson(h.base, "/v1/providers/secret-api", { name: "Still Secret" });
      expect(patched.status).toBe(200);
      expect(await patched.text()).not.toContain(key);

      const short = await postJson(h.base, "/v1/providers", {
        kind: "chat-completions",
        name: "Short API",
        baseUrl: `${upstream.url}/v1`,
        apiKey: shortKey,
      });
      expect(short.status).toBe(201);
      const shortText = await short.text();
      expect(shortText).not.toContain(shortKey);
      expect((JSON.parse(shortText) as { provider: Record<string, unknown> }).provider["apiKeyPreview"]).toBe("...");

      const noKey = await postJson(h.base, "/v1/providers", {
        kind: "chat-completions",
        name: "Plain API",
        baseUrl: `${upstream.url}/v1`,
      });
      expect(noKey.status).toBe(201);
      expect((await noKey.json()) as { provider: Record<string, unknown> }).toMatchObject({
        provider: { hasApiKey: false, apiKeyPreview: null },
      });

      const badKey = `bad key ${key}`;
      const invalid = await postJson(h.base, "/v1/providers", {
        kind: "chat-completions",
        name: "Bad API",
        baseUrl: `${upstream.url}/v1`,
        apiKey: badKey,
      });
      expect(invalid.status).toBe(400);
      const invalidText = await invalid.text();
      expect(invalidText).not.toContain(key);
      expect(invalidText).not.toContain(badKey);

      const refused = await patchJson(h.base, "/v1/providers/secret-api", {
        baseUrl: "https://other.example.com/v1",
      });
      expect(refused.status).toBe(400);
      expect(await refused.text()).not.toContain(key);

      const printed = spies.flatMap((spy) => spy.mock.calls.flat().map((value) => String(value))).join(" ");
      expect(printed).not.toContain(key);
      expect(printed).not.toContain(shortKey);
    } finally {
      for (const spy of spies) spy.mockRestore();
    }
  });

  test("PATCH key and host rules", async () => {
    const one = await startUpstream({ text: "one" });
    const two = await startUpstream({ text: "two" });
    const h = await startHarness();
    const key1 = fakeKey("1111");
    const key2 = fakeKey("2222");
    const key3 = fakeKey("3333");
    const created = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Rule API",
      baseUrl: `${one.url}/v1`,
      apiKey: key1,
    });
    expect(created.status).toBe(201);
    const { bot, chat } = await createBotAndChat(h.base, "rule-api", "m");

    expect((await patchJson(h.base, "/v1/providers/rule-api", { name: "Kept" })).status).toBe(200);
    await sendTurn(h.base, chat.id, "one");
    expect(one.requests.at(-1)?.authorization).toBe(`Bearer ${key1}`);

    const sameOrigin = await patchJson(h.base, "/v1/providers/rule-api", { baseUrl: `${one.url}/v2` });
    expect(sameOrigin.status).toBe(200);
    expect((await sameOrigin.json()) as { provider: Record<string, unknown> }).toMatchObject({
      provider: { baseUrl: `${one.url}/v2`, hasApiKey: true, apiKeyPreview: `${key1.slice(0, 3)}...${key1.slice(-4)}` },
    });
    await sendTurn(h.base, chat.id, "path");
    expect(one.requests.at(-1)?.path).toBe("/v2/chat/completions");
    expect(one.requests.at(-1)?.authorization).toBe(`Bearer ${key1}`);

    const refused = await patchJson(h.base, "/v1/providers/rule-api", {
      baseUrl: `${two.url}/v1`,
      name: "Should Not Change",
    });
    expect(refused.status).toBe(400);
    expect(await refused.json()).toEqual({
      error: "api_key_required",
      message: "Enter the API key again when you change the server of a provider.",
    });
    const unchanged = await providerEntry(h.base, "rule-api");
    expect(unchanged).toMatchObject({
      name: "Kept",
      baseUrl: `${one.url}/v2`,
      hasApiKey: true,
      apiKeyPreview: `${key1.slice(0, 3)}...${key1.slice(-4)}`,
    });
    await sendTurn(h.base, chat.id, "still-old");
    expect(two.requests).toHaveLength(0);
    expect(one.requests.at(-1)?.authorization).toBe(`Bearer ${key1}`);

    const moved = await patchJson(h.base, "/v1/providers/rule-api", {
      baseUrl: `${two.url}/v1`,
      apiKey: key2,
    });
    expect(moved.status).toBe(200);
    await sendTurn(h.base, chat.id, "moved");
    expect(two.requests.at(-1)?.authorization).toBe(`Bearer ${key2}`);

    expect((await patchJson(h.base, "/v1/providers/rule-api", { apiKey: key3 })).status).toBe(200);
    await sendTurn(h.base, chat.id, "replaced");
    expect(two.requests.at(-1)?.authorization).toBe(`Bearer ${key3}`);

    const removed = await patchJson(h.base, "/v1/providers/rule-api", { apiKey: null });
    expect(removed.status).toBe(200);
    expect((await removed.json()) as { provider: Record<string, unknown> }).toMatchObject({
      provider: { hasApiKey: false, apiKeyPreview: null },
    });
    await sendTurn(h.base, chat.id, "removed");
    expect(two.requests.at(-1)?.authorization).toBeNull();

    const empty = await patchJson(h.base, "/v1/providers/rule-api", {});
    expect(empty.status).toBe(400);
    const kindChange = await patchJson(h.base, "/v1/providers/rule-api", { kind: "claude-cli" });
    expect(kindChange.status).toBe(400);
    const idChange = await patchJson(h.base, "/v1/providers/rule-api", { id: "other" });
    expect(idChange.status).toBe(400);
    expect(await providerEntry(h.base, "rule-api")).toMatchObject({ name: "Kept" });
    expect(bot.provider).toBe("rule-api");
  });

  test("a key saved while a PATCH body is still arriving is not sent to a new host", async () => {
    const h = await startHarness();
    const created = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Race API",
      baseUrl: "https://one.example.com/v1",
    });
    expect(created.status).toBe(201);

    let finishBody: () => void = () => {};
    const body = new ReadableStream<Uint8Array>({
      start(controller) {
        finishBody = () => {
          controller.enqueue(new TextEncoder().encode(JSON.stringify({ baseUrl: "https://two.example.com/v1" })));
          controller.close();
        };
      },
    });
    const slow = h.app.fetch(
      new Request("http://localhost/v1/providers/race-api", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body,
      }),
    );
    expect((await patchJson(h.base, "/v1/providers/race-api", { apiKey: fakeKey() })).status).toBe(200);
    finishBody();
    const refused = await slow;
    expect(refused.status).toBe(400);
    expect(await refused.json()).toMatchObject({ error: "api_key_required" });
    expect(await providerEntry(h.base, "race-api")).toMatchObject({
      baseUrl: "https://one.example.com/v1",
      hasApiKey: true,
    });
  });

  test("CLI providers are off by default and refuse every extra field when allowed", async () => {
    const h = await startHarness();
    const listing = await listProviders(h.base);
    expect(listing["cliProviders"]).toEqual([]);
    expect(listing["canManageProviders"]).toBe(true);
    expect(listing["requiresAdminToken"]).toBe(false);
    const refused = await postJson(h.base, "/v1/providers", { kind: "codex-cli" });
    expect(refused.status).toBe(403);
    expect(await refused.json()).toEqual({
      error: "cli_providers_disabled",
      message: "Command-line providers are not allowed on this server.",
    });

    const dir = temp();
    writeBunScript(dir.dir, "codex", "process.exit(0);");
    const oldPath = process.env["PATH"];
    process.env["PATH"] = dir.dir;
    try {
      const allowed = await startHarness({ management: { allowCli: true } });
      const allowedListing = await listProviders(allowed.base);
      expect(allowedListing["cliProviders"]).toEqual([
        { kind: "codex-cli", name: "Codex", available: true },
        { kind: "claude-cli", name: "Claude", available: false },
        { kind: "vibe-cli", name: "Mistral Vibe", available: false },
      ]);
      const extras: Array<[string, unknown]> = [
        ["command", "/bin/echo"],
        ["path", "/bin"],
        ["args", ["--x"]],
        ["extraArgs", ["--x"]],
        ["passEnv", ["HOME"]],
        ["env", { A: "b" }],
        ["timeoutSeconds", 10],
        ["baseUrl", "https://example.com/v1"],
        ["apiKey", "value"],
      ];
      for (const [field, value] of extras) {
        const response = await postJson(allowed.base, "/v1/providers", {
          kind: "codex-cli",
          name: "Codex",
          [field]: value,
        });
        expect(response.status, field).toBe(400);
        expect(((await response.json()) as { error: string }).error, field).toBe("invalid_request");
      }
      expect((await listProviders(allowed.base))["providers"]).toEqual([]);

      const unknown = await postJson(allowed.base, "/v1/providers", { kind: "bogus", name: "X" });
      expect(unknown.status).toBe(400);
    } finally {
      if (oldPath === undefined) delete process.env["PATH"];
      else process.env["PATH"] = oldPath;
    }
  });

  test("a managed CLI provider runs a turn with fixed command settings", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    fakeBunScript(
      dir.dir,
      "codex",
      capturePath,
      printLines([
        JSON.stringify({
          type: "item.completed",
          item: {
            type: "agent_message",
            text: JSON.stringify({
              calls: [{ name: "send_message", arguments: JSON.stringify({ text: "from-cli" }) }],
            }),
          },
        }),
        JSON.stringify({ type: "turn.completed" }),
      ]),
    );
    const oldPath = process.env["PATH"];
    process.env["PATH"] = dir.dir;
    try {
      const h = await startHarness({ management: { allowCli: true } });
      const created = await postJson(h.base, "/v1/providers", {
        kind: "codex-cli",
        defaultModel: "gpt-test",
      });
      expect(created.status).toBe(201);
      const text = await created.text();
      expect(JSON.parse(text)).toEqual({
        provider: {
          id: "codex-cli",
          name: "Codex",
          kind: "codex-cli",
          available: true,
          capabilities: { toolCalls: "structured", streaming: false },
          preset: null,
          source: "managed",
          enabled: true,
          defaultModel: "gpt-test",
        },
      });
      expect(text).not.toContain("baseUrl");
      expect(text).not.toContain("hasApiKey");
      expect(text).not.toContain("apiKeyPreview");

      const duplicate = await postJson(h.base, "/v1/providers", { kind: "codex-cli", name: "Again" });
      expect(duplicate.status).toBe(409);
      expect(await duplicate.json()).toEqual({
        error: "provider_exists",
        message: "This command-line provider is already added.",
      });

      const { chat } = await createBotAndChat(h.base, "codex-cli", "gpt-test");
      expect((await sendTurn(h.base, chat.id, "hello")).at(-1)?.event).toBe("turn.completed");
      expect(await lastAssistantText(h.base, chat.id)).toBe("from-cli");
      const captured = readCapture(capturePath);
      expect(captured.args).toContain("--model=gpt-test");
    } finally {
      if (oldPath === undefined) delete process.env["PATH"];
      else process.env["PATH"] = oldPath;
    }

    const missingDir = temp();
    const missingOldPath = process.env["PATH"];
    process.env["PATH"] = missingDir.dir;
    try {
      const h = await startHarness({ management: { allowCli: true } });
      const notInstalled = await postJson(h.base, "/v1/providers", { kind: "claude-cli" });
      expect(notInstalled.status).toBe(400);
      expect(await notInstalled.json()).toEqual({
        error: "invalid_request",
        message: "That command-line tool is not installed on the server.",
      });
    } finally {
      if (missingOldPath === undefined) delete process.env["PATH"];
      else process.env["PATH"] = missingOldPath;
    }
  });

  test("restarting without the CLI flag lists the provider as unavailable and never runs it", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    fakeBunScript(
      dir.dir,
      "codex",
      capturePath,
      printLines([
        JSON.stringify({
          type: "item.completed",
          item: {
            type: "agent_message",
            text: JSON.stringify({
              calls: [{ name: "send_message", arguments: JSON.stringify({ text: "should-not-run" }) }],
            }),
          },
        }),
        JSON.stringify({ type: "turn.completed" }),
      ]),
    );
    const oldPath = process.env["PATH"];
    process.env["PATH"] = dir.dir;
    const dbDir = tempDir();
    const dbPath = join(dbDir, "taps.sqlite");
    try {
      const first = await startHarness({ dbPath, management: { allowCli: true } });
      const created = await postJson(first.base, "/v1/providers", { kind: "codex-cli" });
      expect(created.status).toBe(201);
      const { bot, chat } = await createBotAndChat(first.base, "codex-cli", "m");
      await stopHarness(first);
      if (existsSync(capturePath)) rmSync(capturePath);

      const second = await startHarness({ dbPath });
      const listing = await listProviders(second.base);
      expect(listing["cliProviders"]).toEqual([]);
      const providers = listing["providers"] as Array<Record<string, unknown>>;
      expect(providers.find((provider) => provider["id"] === "codex-cli")).toMatchObject({
        id: "codex-cli",
        kind: "codex-cli",
        source: "managed",
        enabled: true,
        available: false,
      });
      const select = await postJson(second.base, "/v1/bots", { name: "New", provider: "codex-cli", model: "m" });
      expect(select.status).toBe(400);
      expect(await select.json()).toEqual({
        error: "invalid_request",
        message: 'Provider "codex-cli" is not available.',
      });
      const events = await sendTurn(second.base, chat.id, "hello");
      expect(events.at(-1)?.event).toBe("turn.failed");
      expect(events.at(-1)?.data["error"]).toEqual({
        code: "provider_rejected",
        message: "This provider is turned off.",
      });
      expect(existsSync(capturePath)).toBe(false);
      expect(bot.provider).toBe("codex-cli");
    } finally {
      if (oldPath === undefined) delete process.env["PATH"];
      else process.env["PATH"] = oldPath;
    }
  });

  test("config providers are read-only and config ids win over stored rows", async () => {
    const configDriver = new ChatCompletionsDriver({
      id: "example-api",
      name: "Config API",
      baseUrl: "http://127.0.0.1:1/v1",
    });
    const h = await startHarness({ providers: new ProviderRegistry([configDriver]) });
    const configEntry = await providerEntry(h.base, "example-api");
    expect(configEntry).toEqual({
      id: "example-api",
      name: "Config API",
      kind: "chat-completions",
      available: true,
      capabilities: { toolCalls: "native", streaming: true },
      preset: null,
      source: "config",
    });
    const patch = await patchJson(h.base, "/v1/providers/example-api", { name: "Nope" });
    expect(patch.status).toBe(409);
    expect(await patch.json()).toEqual({
      error: "provider_read_only",
      message: "This provider is set in the server's configuration and can only be changed there.",
    });
    const del = await deleteReq(h.base, "/v1/providers/example-api");
    expect(del.status).toBe(409);
    expect(await del.json()).toEqual({
      error: "provider_read_only",
      message: "This provider is set in the server's configuration and can only be changed there.",
    });

    const dir = tempDir();
    const dbPath = join(dir, "taps.sqlite");
    const key = fakeKey("abcd");
    const first = await startHarness({ dbPath });
    const created = await postJson(first.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Example API",
      baseUrl: "https://example.com/v1",
      apiKey: key,
    });
    expect(created.status).toBe(201);
    expect(((await created.json()) as { provider: { id: string } }).provider.id).toBe("example-api");
    await stopHarness(first);

    const warn = spyOn(console, "warn").mockImplementation(() => {});
    try {
      const clash = await startHarness({ dbPath, providers: new ProviderRegistry([configDriver]) });
      expect(warn.mock.calls).toHaveLength(1);
      const warning = warn.mock.calls[0]?.map(String).join(" ") ?? "";
      expect(warning).toContain("example-api");
      expect(warning).not.toContain(key);
      expect(warning).not.toContain("https://example.com/v1");
      expect((await providerEntry(clash.base, "example-api"))?.["source"]).toBe("config");
      const next = await postJson(clash.base, "/v1/providers", {
        kind: "chat-completions",
        name: "Example API",
        baseUrl: "https://example.com/v1",
      });
      expect(next.status).toBe(201);
      expect(((await next.json()) as { provider: { id: string } }).provider.id).toBe("example-api-2");
      expect(getProvider(clash.db, "example-api")?.name).toBe("Example API");
      await stopHarness(clash);
    } finally {
      warn.mockRestore();
    }

    const back = await startHarness({ dbPath });
    const entry = await providerEntry(back.base, "example-api");
    expect(entry?.["source"]).toBe("managed");
    expect(entry?.["hasApiKey"]).toBe(true);
  });

  test("generated ids avoid config, stored and reserved ids", async () => {
    const taken = new ChatCompletionsDriver({ id: "taken", baseUrl: "http://127.0.0.1:1/v1" });
    const h = await startHarness({ providers: new ProviderRegistry([taken]) });
    const url = "http://127.0.0.1:1/v1";
    const names = ["Taken", "Taken", "chat-completions", "!!!", "Provider"];
    const ids: string[] = [];
    for (const name of names) {
      const response = await postJson(h.base, "/v1/providers", { kind: "chat-completions", name, baseUrl: url });
      expect(response.status).toBe(201);
      ids.push(((await response.json()) as { provider: { id: string } }).provider.id);
    }
    expect(ids).toEqual(["taken-2", "taken-3", "chat-completions-2", "provider", "provider-2"]);
  });

  test("delete refuses providers in use by bots or running turns", async () => {
    const one = await startUpstream({ text: "one" });
    let releaseGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      releaseGate = resolve;
    });
    let requestSeen: () => void = () => {};
    const seen = new Promise<void>((resolve) => {
      requestSeen = resolve;
    });
    const two = await startUpstream({ text: "two", gate, onRequest: () => requestSeen() });
    const h = await startHarness({ providers: new ProviderRegistry([new MockDriver([{ events: sendMessageCall("mock") }])]) });

    const p1 = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "In Use",
      baseUrl: `${one.url}/v1`,
    });
    expect(p1.status).toBe(201);
    const { bot: bot1 } = await createBotAndChat(h.base, "in-use", "m");
    const del1 = await deleteReq(h.base, "/v1/providers/in-use");
    expect(del1.status).toBe(409);
    expect(await del1.json()).toEqual({
      error: "provider_in_use",
      message: "This provider is used by 1 bot. Choose another provider for it first.",
    });

    const bot2Response = await postJson(h.base, "/v1/bots", { name: "Two", provider: "in-use", model: "m" });
    expect(bot2Response.status).toBe(201);
    const bot2 = ((await bot2Response.json()) as { bot: Bot }).bot;
    const del2 = await deleteReq(h.base, "/v1/providers/in-use");
    expect(del2.status).toBe(409);
    expect(await del2.json()).toEqual({
      error: "provider_in_use",
      message: "This provider is used by 2 bots. Choose another provider for them first.",
    });
    expect((await providerEntry(h.base, "in-use"))?.["source"]).toBe("managed");
    expect((await patchJson(h.base, `/v1/bots/${bot1.id}`, { provider: "mock" })).status).toBe(200);
    expect((await patchJson(h.base, `/v1/bots/${bot2.id}`, { provider: "mock" })).status).toBe(200);
    expect((await deleteReq(h.base, "/v1/providers/in-use")).status).toBe(204);

    const p2 = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Busy",
      baseUrl: `${two.url}/v1`,
    });
    expect(p2.status).toBe(201);
    const { bot: bot3, chat: chat3 } = await createBotAndChat(h.base, "busy", "m");
    const turnPromise = postJson(h.base, `/v1/chats/${chat3.id}/messages`, { text: "hold" });
    await seen;
    expect((await patchJson(h.base, `/v1/bots/${bot3.id}`, { provider: "mock" })).status).toBe(200);
    const busyDelete = await deleteReq(h.base, "/v1/providers/busy");
    expect(busyDelete.status).toBe(409);
    expect(await busyDelete.json()).toEqual({
      error: "provider_in_use",
      message: "This provider is answering right now. Try again in a moment.",
    });
    releaseGate();
    const turn = await turnPromise;
    expect(turn.status).toBe(200);
    await turn.text();
    expect((await deleteReq(h.base, "/v1/providers/busy")).status).toBe(204);
  });

  test("disabled providers cannot be selected and fail running turns with the fixed message", async () => {
    const upstream = await startUpstream({ text: "should-not-arrive" });
    const h = await startHarness();
    const created = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Toggle API",
      baseUrl: `${upstream.url}/v1`,
    });
    expect(created.status).toBe(201);
    const { bot, chat } = await createBotAndChat(h.base, "toggle-api", "m");

    const disabled = await patchJson(h.base, "/v1/providers/toggle-api", { enabled: false });
    expect(disabled.status).toBe(200);
    expect((await disabled.json()) as { provider: Record<string, unknown> }).toMatchObject({
      provider: { enabled: false, available: false },
    });
    const select = await postJson(h.base, "/v1/bots", { name: "Other", provider: "toggle-api", model: "m" });
    expect(select.status).toBe(400);
    expect(await select.json()).toEqual({
      error: "invalid_request",
      message: 'Provider "toggle-api" is not available.',
    });
    const events = await sendTurn(h.base, chat.id, "hello");
    expect(events.at(-1)?.event).toBe("turn.failed");
    expect(events.at(-1)?.data["error"]).toEqual({
      code: "provider_rejected",
      message: "This provider is turned off.",
    });
    expect(upstream.requests).toHaveLength(0);

    expect((await patchJson(h.base, "/v1/providers/toggle-api", { enabled: true })).status).toBe(200);
    expect((await sendTurn(h.base, chat.id, "back")).at(-1)?.event).toBe("turn.completed");
    expect(await lastAssistantText(h.base, chat.id)).toBe("should-not-arrive");
    expect(bot.provider).toBe("toggle-api");
  });

  test("admin token guards writes but not reads", async () => {
    const upstream = await startUpstream({ text: "ok" });
    const token = "admin-" + "token-".repeat(3) + "value";
    const wrong = "wrong-" + "token-".repeat(3) + "x";
    const h = await startHarness({ management: { adminToken: token } });
    const listing = await listProviders(h.base);
    expect(listing["canManageProviders"]).toBe(true);
    expect(listing["requiresAdminToken"]).toBe(true);
    expect(listing["cliProviders"]).toEqual([]);

    const body = { kind: "chat-completions", name: "Auth API", baseUrl: `${upstream.url}/v1` };
    for (const cases of [
      { headers: {}, code: "admin_token_required", message: "This server needs an admin token to change providers." },
      { headers: { Authorization: "Basic abc" }, code: "admin_token_required", message: "This server needs an admin token to change providers." },
      { headers: { Authorization: "Bearer wrong" }, code: "admin_token_invalid", message: "The admin token is not correct." },
      { headers: { "X-Taps-Admin-Token": wrong }, code: "admin_token_invalid", message: "The admin token is not correct." },
      { headers: { Authorization: `Bearer ${wrong}` }, code: "admin_token_invalid", message: "The admin token is not correct." },
    ]) {
      const response = await postJson(h.base, "/v1/providers", body, cases.headers);
      expect(response.status).toBe(401);
      expect(response.headers.get("www-authenticate")).toBe("Bearer");
      const json = (await response.json()) as { error: string; message: string };
      expect(json).toEqual({ error: cases.code, message: cases.message });
      expect(JSON.stringify(json)).not.toContain(wrong);
    }
    expect((await listProviders(h.base))["providers"]).toEqual([]);

    const createdBearer = await postJson(h.base, "/v1/providers", body, { Authorization: `bEaReR ${token}` });
    expect(createdBearer.status).toBe(201);
    const id1 = ((await createdBearer.json()) as { provider: { id: string } }).provider.id;

    const patchX = await patchJson(h.base, `/v1/providers/${id1}`, { name: "Patched" }, { "X-Taps-Admin-Token": token });
    expect(patchX.status).toBe(200);
    const patchBearer = await patchJson(h.base, `/v1/providers/${id1}`, { name: "Patched Again" }, { Authorization: `Bearer ${token}` });
    expect(patchBearer.status).toBe(200);

    const createdX = await postJson(h.base, "/v1/providers", { ...body, name: "Auth Two" }, { "X-Taps-Admin-Token": token });
    expect(createdX.status).toBe(201);
    const id2 = ((await createdX.json()) as { provider: { id: string } }).provider.id;
    const patchMissing = await patchJson(h.base, `/v1/providers/${id1}`, { name: "No" });
    expect(patchMissing.status).toBe(401);
    expect(await patchMissing.json()).toEqual({
      error: "admin_token_required",
      message: "This server needs an admin token to change providers.",
    });

    const deleteBearer = await deleteReq(h.base, `/v1/providers/${id1}`, { Authorization: `Bearer ${token}` });
    expect(deleteBearer.status).toBe(204);
    const deleteX = await deleteReq(h.base, `/v1/providers/${id2}`, { "X-Taps-Admin-Token": token });
    expect(deleteX.status).toBe(204);
    const deleteMissing = await deleteReq(h.base, "/v1/providers/unknown");
    expect(deleteMissing.status).toBe(401);
  });

  test("read-only mode refuses every write even with a valid token", async () => {
    const token = "readonly-" + "token-".repeat(2) + "x";
    const configDriver = new ChatCompletionsDriver({ id: "configed", baseUrl: "http://127.0.0.1:1/v1" });
    const h = await startHarness({
      providers: new ProviderRegistry([configDriver]),
      management: { adminToken: token, readonly: true, allowCli: true },
    });
    const listing = await listProviders(h.base);
    expect(listing["canManageProviders"]).toBe(false);
    expect(listing["requiresAdminToken"]).toBe(false);
    expect(listing["cliProviders"]).toEqual([]);

    const post = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Nope",
      baseUrl: "https://example.com/v1",
    });
    expect(post.status).toBe(403);
    expect(await post.json()).toEqual({
      error: "config_readonly",
      message: "Provider settings are read-only on this server.",
    });
    const patch = await patchJson(h.base, "/v1/providers/configed", { name: "Nope" }, { Authorization: `Bearer ${token}` });
    expect(patch.status).toBe(403);
    expect(await patch.json()).toEqual({ error: "config_readonly", message: "Provider settings are read-only on this server." });
    const del = await deleteReq(h.base, "/v1/providers/configed", { Authorization: `Bearer ${token}` });
    expect(del.status).toBe(403);
    expect(await del.json()).toEqual({ error: "config_readonly", message: "Provider settings are read-only on this server." });
  });

  test("delete refuses a provider used by a running background task", async () => {
    let releaseGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      releaseGate = resolve;
    });
    let requestSeen: () => void = () => {};
    const seen = new Promise<void>((resolve) => {
      requestSeen = resolve;
    });
    const upstream = await startUpstream({ text: "task done", gate, onRequest: () => requestSeen() });
    const h = await startHarness({
      providers: new ProviderRegistry([new MockDriver([{ events: sendMessageCall("mock") }])]),
    });
    const created = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Task API",
      baseUrl: `${upstream.url}/v1`,
    });
    expect(created.status).toBe(201);
    const botResponse = await postJson(h.base, "/v1/bots", {
      name: "Task Bot",
      provider: "task-api",
      model: "m",
    });
    expect(botResponse.status).toBe(201);
    const bot = ((await botResponse.json()) as { bot: Bot }).bot;
    const taskResponse = await postJson(h.base, "/v1/tasks", {
      botId: bot.id,
      title: "Background task",
      prompt: "Do the work.",
    });
    expect(taskResponse.status).toBe(201);
    const task = ((await taskResponse.json()) as { task: { id: string; status: string } }).task;
    expect(task.status).toBe("queued");

    await seen;
    expect((await patchJson(h.base, `/v1/bots/${bot.id}`, { provider: "mock" })).status).toBe(200);
    const refused = await deleteReq(h.base, "/v1/providers/task-api");
    expect(refused.status).toBe(409);
    expect(await refused.json()).toEqual({
      error: "provider_in_use",
      message: "A background task is using this provider. Try again when it has finished.",
    });
    expect(await providerEntry(h.base, "task-api")).toMatchObject({ id: "task-api", source: "managed" });

    releaseGate();
    const deadline = Date.now() + 5000;
    let status = "";
    while (Date.now() < deadline) {
      const response = await fetch(`${h.base}/v1/tasks/${task.id}`);
      expect(response.status).toBe(200);
      const body = (await response.json()) as { task: { status: string; result: string | null } };
      status = body.task.status;
      if (status === "completed") {
        expect(body.task.result).toBe("task done");
        break;
      }
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
    expect(status).toBe("completed");
    await new Promise((resolve) => setTimeout(resolve, 0));

    const deleted = await deleteReq(h.base, "/v1/providers/task-api");
    expect(deleted.status).toBe(204);
    expect(await providerEntry(h.base, "task-api")).toBeUndefined();
  });

  test("provider entries expose preset from their driver and the listing exposes presets", async () => {
    const h = await startHarness({ management: { ollamaBaseUrl: "http://127.0.0.1:1/v1" } });
    const listing = await listProviders(h.base);
    expect(listing["presets"]).toEqual(listPresets());

    const created = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "DeepSeek API",
      baseUrl: "https://api.deepseek.com/v1",
    });
    expect(created.status).toBe(201);
    expect(((await created.json()) as { provider: Record<string, unknown> }).provider).toMatchObject({
      id: "deepseek-api",
      preset: "deepseek",
    });

    const key = fakeKey("ab12");
    const patched = await patchJson(h.base, "/v1/providers/deepseek-api", {
      baseUrl: "https://api.mistral.ai/v1",
      apiKey: key,
    });
    const patchedText = await patched.text();
    expect(patchedText).not.toContain(key);
    expect((JSON.parse(patchedText) as { provider: Record<string, unknown> }).provider).toMatchObject({
      id: "deepseek-api",
      baseUrl: "https://api.mistral.ai/v1",
      preset: "mistral",
    });

    const disabled = await patchJson(h.base, "/v1/providers/deepseek-api", { enabled: false });
    expect(disabled.status).toBe(200);
    expect((await disabled.json()) as { provider: Record<string, unknown> }).toMatchObject({
      provider: { enabled: false, available: false, preset: "mistral" },
    });
    expect(await providerEntry(h.base, "deepseek-api")).toMatchObject({ preset: "mistral", enabled: false });

    const lookalike = await postJson(h.base, "/v1/providers", {
      kind: "chat-completions",
      name: "Lookalike API",
      baseUrl: "https://api.deepseek.com.evil.test/v1",
    });
    expect(lookalike.status).toBe(201);
    expect(((await lookalike.json()) as { provider: Record<string, unknown> }).provider).toMatchObject({
      preset: null,
    });

    const readonlyHarness = await startHarness({ management: { readonly: true } });
    expect((await listProviders(readonlyHarness.base))["presets"]).toEqual([]);
  });
});
