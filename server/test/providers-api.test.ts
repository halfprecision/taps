import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { existsSync, readFileSync, unlinkSync, writeFileSync, chmodSync } from "node:fs";
import { join } from "node:path";
import { createApp, type App } from "../src/app.ts";
import { DEFAULT_CONFIG, loadConfig } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { ChatCompletionsDriver } from "../src/providers/chat-completions.ts";
import { codexAdapter } from "../src/providers/cli/codex.ts";
import { CliDriver } from "../src/providers/cli/driver.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { listPresets } from "../src/providers/presets.ts";
import { createDrivers } from "../src/providers/create.ts";
import { startServer } from "../src/server.ts";
import {
  createTempDir,
  fakeBunScript,
  printLines,
  readCapture,
  writeBunScript,
  type TempDir,
} from "./support/fake-cli.ts";

interface Harness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
}

const harnesses: Harness[] = [];
const temps: TempDir[] = [];
const providerServers: Server<undefined>[] = [];

function temp(): TempDir {
  const t = createTempDir();
  temps.push(t);
  return t;
}

afterEach(async () => {
  for (const h of harnesses.splice(0)) {
    await h.app.shutdown().catch(() => {});
    await h.server.stop(true);
    h.db.close();
  }
  for (const server of providerServers.splice(0)) {
    await server.stop(true);
  }
  for (const t of temps.splice(0)) t.cleanup();
});

async function startHarness(providers: ProviderRegistry): Promise<Harness> {
  const db = openDatabase(":memory:");
  const app = createApp({ db, providers });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const base = `http://127.0.0.1:${server.port}`;
  const h: Harness = { db, app, server, base };
  harnesses.push(h);
  return h;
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

async function startChatProvider(text: string): Promise<{ url: string; requests: Array<Record<string, unknown>> }> {
  const requests: Array<Record<string, unknown>> = [];
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request) {
      const body = (await request.json()) as Record<string, unknown>;
      requests.push(body);
      const args = JSON.stringify({ text });
      return sseResponse([
        sseChunk({
          tool_calls: [{ index: 0, id: "call_0", function: { name: "send_message", arguments: args } }],
        }),
        sseChunk({}, "tool_calls"),
        "data: [DONE]\n\n",
      ]);
    },
  });
  providerServers.push(server);
  return { url: `http://127.0.0.1:${server.port}`, requests };
}

describe("providers API", () => {
  test("lists the full provider shape and never leaks URLs, keys, paths or env names", async () => {
    const dir = temp();
    const fakeCommand = writeBunScript(dir.dir, "codex-fake", "process.exit(0);");
    const missingClaude = join(dir.dir, "missing-claude");
    const missingVibe = join(dir.dir, "missing-vibe");
    const plantedKey = "fake-fake-fake-fake";
    const envUrl = "https://secret-host.example.com/v1";
    const fileUrl = "https://api.example.com/v1";
    const providersPath = "/placeholder/providers.json";
    const config = loadConfig(
      {
        TAPS_CHAT_API_URL: envUrl,
        TAPS_CHAT_API_KEY: plantedKey,
        TAPS_PROVIDERS_FILE: providersPath,
        EXAMPLE_KEY: plantedKey,
      },
      () =>
        JSON.stringify({
          providers: [
            {
              id: "example-api",
              kind: "chat-completions",
              name: "Example API",
              baseUrl: fileUrl,
              apiKeyEnv: "EXAMPLE_KEY",
            },
            { id: "codex", kind: "codex-cli", command: fakeCommand },
            { id: "claude", kind: "claude-cli", command: missingClaude },
            { id: "vibe", kind: "vibe-cli", command: missingVibe },
          ],
        }),
    );
    const h = await startHarness(new ProviderRegistry(createDrivers(config)));
    const response = await fetch(`${h.base}/v1/providers`);
    expect(response.status).toBe(200);
    const text = await response.text();
    expect(JSON.parse(text)).toEqual({
      providers: [
        {
          id: "chat-completions",
          name: "Chat completions",
          kind: "chat-completions",
          available: true,
          capabilities: { toolCalls: "native", streaming: true },
          preset: null,
          source: "config",
        },
        {
          id: "example-api",
          name: "Example API",
          kind: "chat-completions",
          available: true,
          capabilities: { toolCalls: "native", streaming: true },
          preset: null,
          source: "config",
        },
        {
          id: "codex",
          name: "Codex",
          kind: "codex-cli",
          available: true,
          capabilities: { toolCalls: "structured", streaming: false },
          preset: null,
          source: "config",
        },
        {
          id: "claude",
          name: "Claude",
          kind: "claude-cli",
          available: false,
          capabilities: { toolCalls: "structured", streaming: true },
          preset: null,
          source: "config",
        },
        {
          id: "vibe",
          name: "Mistral Vibe",
          kind: "vibe-cli",
          available: false,
          capabilities: { toolCalls: "prompt", streaming: false },
          preset: null,
          source: "config",
        },
      ],
      presets: listPresets(),
      canManageProviders: true,
      requiresAdminToken: false,
      cliProviders: [],
    });
    for (const forbidden of [plantedKey, envUrl, fileUrl, fakeCommand, missingClaude, missingVibe, "EXAMPLE_KEY"]) {
      expect(text).not.toContain(forbidden);
    }
    const providersText = JSON.stringify((JSON.parse(text) as { providers: unknown }).providers);
    expect(providersText).not.toContain("https://");
  });

  test("unknown versus unavailable providers on POST and PATCH, and availability changes live", async () => {
    const dir = temp();
    const commandPath = join(dir.dir, "flaky-tool");
    const config = loadConfig(
      { TAPS_PROVIDERS_FILE: "/placeholder/providers.json" },
      () => JSON.stringify({ providers: [{ id: "flaky", kind: "codex-cli", command: commandPath }] }),
    );
    const drivers = createDrivers(config);
    const other = new ChatCompletionsDriver({ id: "other", baseUrl: "http://127.0.0.1:1" });
    const h = await startHarness(new ProviderRegistry([...drivers, other]));

    const unknownPost = await postJson(h.base, "/v1/bots", { name: "x", provider: "nope", model: "m" });
    expect(unknownPost.status).toBe(400);
    expect(await unknownPost.json()).toEqual({ error: "invalid_request", message: 'Unknown provider "nope".' });

    const unavailablePost = await postJson(h.base, "/v1/bots", { name: "x", provider: "flaky", model: "m" });
    expect(unavailablePost.status).toBe(400);
    expect(await unavailablePost.json()).toEqual({
      error: "invalid_request",
      message: 'Provider "flaky" is not available.',
    });

    writeBunScript(dir.dir, "flaky-tool", "process.exit(0);");
    const created = await postJson(h.base, "/v1/bots", { name: "x", provider: "flaky", model: "m" });
    expect(created.status).toBe(201);
    const bot = ((await created.json()) as { bot: Bot }).bot;

    const unavailablePatch = await patchJson(h.base, `/v1/bots/${bot.id}`, { provider: "flaky" });
    expect(unavailablePatch.status).toBe(200);

    const unknownPatch = await patchJson(h.base, `/v1/bots/${bot.id}`, { provider: "nope" });
    expect(unknownPatch.status).toBe(400);
    expect(await unknownPatch.json()).toMatchObject({ message: 'Unknown provider "nope".' });

    unlinkSync(commandPath);
    const providers = (await (await fetch(`${h.base}/v1/providers`)).json()) as {
      providers: Array<{ id: string; available: boolean }>;
    };
    expect(providers.providers.find((p) => p.id === "flaky")?.available).toBe(false);

    const patchOtherField = await patchJson(h.base, `/v1/bots/${bot.id}`, { name: "Renamed" });
    expect(patchOtherField.status).toBe(200);
    expect(((await patchOtherField.json()) as { bot: Bot }).bot).toMatchObject({ name: "Renamed", provider: "flaky" });

    const patchUnavailableProvider = await patchJson(h.base, `/v1/bots/${bot.id}`, { provider: "flaky" });
    expect(patchUnavailableProvider.status).toBe(400);
    expect(await patchUnavailableProvider.json()).toEqual({
      error: "invalid_request",
      message: 'Provider "flaky" is not available.',
    });

    const patchToOther = await patchJson(h.base, `/v1/bots/${bot.id}`, { provider: "other" });
    expect(patchToOther.status).toBe(200);
    expect(((await patchToOther.json()) as { bot: Bot }).bot.provider).toBe("other");

    writeBunScript(dir.dir, "flaky-tool", "process.exit(0);");
    const patchBack = await patchJson(h.base, `/v1/bots/${bot.id}`, { provider: "flaky" });
    expect(patchBack.status).toBe(200);

    const postUnavailableAgain = await postJson(h.base, "/v1/bots", { name: "y", provider: "flaky", model: "m" });
    expect(postUnavailableAgain.status).toBe(201);
  });

  test("switching a bot between two HTTP providers and a fake command answers from the right backend", async () => {
    const one = await startChatProvider("from-one");
    const two = await startChatProvider("from-two");
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const fakeCommand = fakeBunScript(
      dir.dir,
      "codex-fake",
      capturePath,
      printLines([
        JSON.stringify({
          type: "item.completed",
          item: {
            type: "agent_message",
            text: JSON.stringify({
              calls: [{ name: "send_message", arguments: JSON.stringify({ text: "from-codex" }) }],
            }),
          },
        }),
        JSON.stringify({ type: "turn.completed" }),
      ]),
    );
    const registry = new ProviderRegistry([
      new ChatCompletionsDriver({ id: "one", baseUrl: `${one.url}/v1` }),
      new ChatCompletionsDriver({ id: "two", baseUrl: `${two.url}/v1` }),
      new CliDriver(codexAdapter, { id: "codex", command: fakeCommand, timeoutSeconds: 5 }),
    ]);
    const h = await startHarness(registry);
    const botResponse = await postJson(h.base, "/v1/bots", { name: "Switchbot", provider: "one", model: "m-one" });
    const bot = ((await botResponse.json()) as { bot: Bot }).bot;
    const chatResponse = await postJson(h.base, "/v1/chats", { botId: bot.id, title: "chat" });
    const chat = ((await chatResponse.json()) as { chat: Chat }).chat;

    expect((await sendTurn(h.base, chat.id, "first")).at(-1)?.event).toBe("turn.completed");
    expect(await lastAssistantText(h.base, chat.id)).toBe("from-one");
    expect(one.requests).toHaveLength(1);
    expect(two.requests).toHaveLength(0);
    expect(one.requests[0]?.["model"]).toBe("m-one");

    const toTwo = await patchJson(h.base, `/v1/bots/${bot.id}`, { provider: "two", model: "m-two" });
    expect(toTwo.status).toBe(200);
    expect((await sendTurn(h.base, chat.id, "second")).at(-1)?.event).toBe("turn.completed");
    expect(await lastAssistantText(h.base, chat.id)).toBe("from-two");
    expect(one.requests).toHaveLength(1);
    expect(two.requests).toHaveLength(1);
    expect(two.requests[0]?.["model"]).toBe("m-two");

    const toCodex = await patchJson(h.base, `/v1/bots/${bot.id}`, { provider: "codex", model: "codex-model" });
    expect(toCodex.status).toBe(200);
    const events = await sendTurn(h.base, chat.id, "third");
    expect(events.at(-1)?.event).toBe("turn.completed");
    expect(await lastAssistantText(h.base, chat.id)).toBe("from-codex");
    expect(one.requests).toHaveLength(1);
    expect(two.requests).toHaveLength(1);
    const captured = readCapture(capturePath);
    expect(captured.args).toContain("--model=codex-model");
    expect(captured.stdin).toContain('"text":"third"');
    expect(existsSync(captured.scratchDir)).toBe(false);
  });

  test("a two-step turn through a fake command feeds the tool result into the second prompt", async () => {
    const dir = temp();
    const logDir = join(dir.dir, "log");
    const scriptPath = join(dir.dir, "two-step");
    const script = `import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { join } from "node:path";
const logDir = ${JSON.stringify(logDir)};
mkdirSync(logDir, { recursive: true });
const args = process.argv.slice(2);
const stdin = readFileSync(0, "utf8");
let count = 0;
try { count = Number(readFileSync(join(logDir, "count"), "utf8")) || 0; } catch {}
writeFileSync(join(logDir, \`request-\${count}.json\`), JSON.stringify({ args, stdin }));
writeFileSync(join(logDir, "count"), String(count + 1));
const reply = count === 0
  ? JSON.stringify({ calls: [{ name: "recall_memory", arguments: JSON.stringify({ path: "profile" }) }] })
  : JSON.stringify({ calls: [{ name: "send_message", arguments: JSON.stringify({ text: "done" }) }] });
process.stdout.write(JSON.stringify({ type: "item.completed", item: { type: "agent_message", text: reply } }) + "\\n");
process.stdout.write(JSON.stringify({ type: "turn.completed" }) + "\\n");
`;
    writeFileSync(scriptPath, `#!${process.execPath}\n${script}`, { mode: 0o755 });
    chmodSync(scriptPath, 0o755);

    const h = await startHarness(new ProviderRegistry([new CliDriver(codexAdapter, { id: "codex", command: scriptPath, timeoutSeconds: 5 })]));
    const botResponse = await postJson(h.base, "/v1/bots", { name: "Memorybot", provider: "codex", model: "test-model" });
    const bot = ((await botResponse.json()) as { bot: Bot }).bot;
    const chatResponse = await postJson(h.base, "/v1/chats", { botId: bot.id, title: "chat" });
    const chat = ((await chatResponse.json()) as { chat: Chat }).chat;
    const memory = await postJson(h.base, "/v1/memories", {
      botId: null,
      path: "profile",
      title: "User name",
      body: "The user is called Ada.",
    });
    expect(memory.status).toBe(201);

    const events = await sendTurn(h.base, chat.id, "who am I?");
    expect(events.map((e) => e.event)).toContain("turn.completed");
    expect(events.at(-1)?.event).toBe("turn.completed");
    expect(await lastAssistantText(h.base, chat.id)).toBe("done");

    const first = JSON.parse(readFileSync(join(logDir, "request-0.json"), "utf8")) as {
      args: string[];
      stdin: string;
    };
    const second = JSON.parse(readFileSync(join(logDir, "request-1.json"), "utf8")) as {
      args: string[];
      stdin: string;
    };
    expect(first.args).toContain("--model=test-model");
    const firstLines = first.stdin.split("\n");
    expect(firstLines[0]).toBe("Conversation so far, oldest first, one JSON object per line:");
    expect(JSON.parse(firstLines[1] ?? "")).toEqual({ role: "user", text: "who am I?" });
    expect(firstLines.some((line) => line.includes('"role":"tool"'))).toBe(false);

    const secondLines = second.stdin.split("\n");
    expect(JSON.parse(secondLines[1] ?? "")).toEqual({ role: "user", text: "who am I?" });
    const assistantLine = JSON.parse(secondLines[2] ?? "") as {
      role: string;
      calls: Array<{ id: string; name: string; arguments: string }>;
    };
    expect(assistantLine.role).toBe("assistant");
    expect(assistantLine.calls[0]?.name).toBe("recall_memory");
    const toolLine = JSON.parse(secondLines[3] ?? "") as { role: string; callId: string; output: string };
    expect(toolLine.role).toBe("tool");
    expect(assistantLine.calls[0]?.id).toBeDefined();
    expect(toolLine.callId).toBe(assistantLine.calls[0]?.id ?? "");
    const output = JSON.parse(toolLine.output) as {
      results: Array<{ path: string; title: string; body: string }>;
    };
    expect(output.results[0]).toMatchObject({ path: "profile", title: "User name", body: "The user is called Ada." });
    expect(second.stdin).toContain("Continue the conversation. Reply with the JSON object only.");
    expect(second.stdin).toContain("recall_memory");
    expect(existsSync(second.args[second.args.indexOf("--cd") + 1] ?? "")).toBe(false);
  });
});
