import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { createApp, type App, type ProviderManagementOptions } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import { ChatCompletionsDriver } from "../src/providers/chat-completions.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { insertProvider, listProviders } from "../src/store/providers.ts";
import { createTempDir, writeBunScript, type TempDir } from "./support/fake-cli.ts";

interface Harness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
}

interface UpstreamRequest {
  readonly method: string;
  readonly path: string;
  readonly search: string;
  readonly headers: Headers;
  readonly body: string;
}

interface Upstream {
  readonly url: string;
  readonly requests: UpstreamRequest[];
}

interface StartHarnessOptions {
  readonly providers?: ProviderRegistry;
  readonly management?: ProviderManagementOptions;
  readonly preload?: (db: Database) => void;
}

const harnesses: Harness[] = [];
const temps: TempDir[] = [];
const upstreams: Server<undefined>[] = [];

function temp(): TempDir {
  const dir = createTempDir();
  temps.push(dir);
  return dir;
}

function fakeKey(suffix = "9f2a"): string {
  return "sk-" + "test-".repeat(4) + suffix;
}

async function withTempPath<T>(fn: (dir: TempDir) => Promise<T>): Promise<T> {
  const dir = temp();
  const oldPath = process.env["PATH"];
  process.env["PATH"] = dir.dir;
  try {
    return await fn(dir);
  } finally {
    if (oldPath === undefined) delete process.env["PATH"];
    else process.env["PATH"] = oldPath;
  }
}

async function closedBaseUrl(): Promise<string> {
  const server = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch: () => new Response("{}") });
  const port = server.port;
  await server.stop(true);
  return `http://127.0.0.1:${port}/v1`;
}

async function startHarness(options: StartHarnessOptions = {}): Promise<Harness> {
  const db = openDatabase(":memory:");
  options.preload?.(db);
  const providers = options.providers ?? new ProviderRegistry([]);
  const management: ProviderManagementOptions = {
    ollamaBaseUrl: await closedBaseUrl(),
    ...options.management,
  };
  const app = createApp({ db, providers, providerManagement: management });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const h: Harness = { db, app, server, base: `http://127.0.0.1:${server.port}` };
  harnesses.push(h);
  return h;
}

async function startUpstream(
  handler: (request: Request, body: string) => Response | Promise<Response>,
): Promise<Upstream> {
  const requests: UpstreamRequest[] = [];
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request) {
      const url = new URL(request.url);
      const body = await request.text();
      requests.push({
        method: request.method,
        path: url.pathname,
        search: url.search,
        headers: request.headers,
        body,
      });
      return handler(request, body);
    },
  });
  upstreams.push(server);
  return { url: `http://127.0.0.1:${server.port}`, requests };
}

function json(value: unknown, status = 200): Response {
  return new Response(JSON.stringify(value), { status, headers: { "Content-Type": "application/json" } });
}

function postJson(base: string, path: string, body: unknown, headers: Record<string, string> = {}): Promise<Response> {
  return fetch(`${base}${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json", ...headers },
    body: JSON.stringify(body),
  });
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

function sseText(text: string): Response {
  return sseResponse([sseChunk({ content: text }), sseChunk({}, "stop"), "data: [DONE]\n\n"]);
}

function sseToolCall(): Response {
  return sseResponse([
    sseChunk({
      tool_calls: [{ index: 0, id: "call_0", function: { name: "send_message", arguments: "{\"text\":\"ok\"}" } }],
    }),
    sseChunk({}, "tool_calls"),
    "data: [DONE]\n\n",
  ]);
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
  for (const t of temps.splice(0)) t.cleanup();
});

describe("provider test route", () => {
  test("lists models and makes a real call with the tool attached without storing anything", async () => {
    await withTempPath(async () => {
      const h = await startHarness();
      const key = fakeKey("aaaa");
      let mode: "models" | "reply" | "tool" = "models";
      const upstream = await startUpstream((request) => {
        if (request.method === "GET" && new URL(request.url).pathname === "/v1/models") {
          return json({ data: [{ id: "model-a", display_name: "Model A" }, { id: "model-b" }] });
        }
        if (new URL(request.url).pathname === "/v1/chat/completions") {
          if (mode === "tool") return sseToolCall();
          return sseText("OK");
        }
        return json({ error: "unexpected" }, 500);
      });

      const listResponse = await postJson(h.base, "/v1/providers/test", {
        kind: "chat-completions",
        baseUrl: `${upstream.url}/v1`,
        apiKey: key,
      });
      expect(listResponse.status).toBe(200);
      const listText = await listResponse.text();
      expect(listText).not.toContain(key);
      expect(listText).not.toContain(upstream.url);
      expect(JSON.parse(listText)).toEqual({
        ok: true,
        keyVerified: false,
        reply: "not_tested",
        models: [
          { id: "model-a", name: "Model A" },
          { id: "model-b", name: "model-b" },
        ],
        suggestedModel: null,
        modelsTruncated: false,
      });
      expect(upstream.requests[0]?.path).toBe("/v1/models");
      expect(upstream.requests[0]?.headers.get("authorization")).toBe(`Bearer ${key}`);

      mode = "reply";
      const replyResponse = await postJson(h.base, "/v1/providers/test", {
        kind: "chat-completions",
        baseUrl: `${upstream.url}/v1`,
        apiKey: key,
        model: "model-a",
      });
      expect(replyResponse.status).toBe(200);
      const replyText = await replyResponse.text();
      expect(replyText).not.toContain(key);
      expect(JSON.parse(replyText)).toEqual({
        ok: true,
        keyVerified: true,
        reply: "received",
        models: [],
        suggestedModel: null,
        modelsTruncated: false,
      });
      const chatRequest = upstream.requests.find((request) => request.path === "/v1/chat/completions");
      const body = JSON.parse(chatRequest?.body ?? "{}") as {
        model: string;
        messages: Array<{ role: string; content: string }>;
        tools: Array<{ type: string; function: { name: string; description: string; parameters: unknown } }>;
      };
      expect(body.model).toBe("model-a");
      expect(body.messages).toEqual([{ role: "user", content: "Reply with the single word OK." }]);
      expect(body.tools).toHaveLength(1);
      expect(body.tools[0]?.type).toBe("function");
      expect(body.tools[0]?.function.name).toBe("send_message");
      expect(body.tools[0]?.function.description).toContain("Send a message to the user");
      expect(body.tools[0]?.function.parameters).toMatchObject({ type: "object", required: ["text"] });

      mode = "tool";
      const toolResponse = await postJson(h.base, "/v1/providers/test", {
        kind: "chat-completions",
        baseUrl: `${upstream.url}/v1`,
        model: "model-a",
      });
      expect(await toolResponse.json()).toMatchObject({ ok: true, keyVerified: true, reply: "received" });

      expect(await listProviders(h.db)).toEqual([]);
      const listing = (await (await fetch(`${h.base}/v1/providers`)).json()) as { providers: unknown[] };
      expect(listing.providers).toEqual([]);
    });
  });

  test("maps provider errors, 402 credit errors and bad replies to the fixed result shapes", async () => {
    await withTempPath(async () => {
      const h = await startHarness();
      let response: Response = json({ data: [] });
      const upstream = await startUpstream((request) => {
        const url = new URL(request.url);
        if (url.pathname === "/v1/models" || url.pathname === "/v1/chat/completions") return response;
        return json({ error: "unexpected" }, 500);
      });
      const baseUrl = `${upstream.url}/v1`;

      response = json({ error: "pay" }, 402);
      expect(await (await postJson(h.base, "/v1/providers/test", { kind: "chat-completions", baseUrl })).json()).toEqual({
        ok: false,
        error: { code: "provider_credit", message: "The provider asks for more credit." },
      });

      response = new Response("upstream secret text", { status: 401 });
      const authList = await postJson(h.base, "/v1/providers/test", { kind: "chat-completions", baseUrl });
      const authText = await authList.text();
      expect(authText).not.toContain("upstream secret text");
      expect(JSON.parse(authText)).toEqual({
        ok: false,
        error: { code: "provider_auth", message: "The provider rejected the credentials (HTTP 401)." },
      });

      response = json({ error: "pay" }, 402);
      expect(
        await (
          await postJson(h.base, "/v1/providers/test", { kind: "chat-completions", baseUrl, model: "m" })
        ).json(),
      ).toEqual({
        ok: false,
        error: { code: "provider_credit", message: "The provider asks for more credit." },
      });

      response = new Response("a different bad request", { status: 400 });
      expect(
        await (
          await postJson(h.base, "/v1/providers/test", { kind: "chat-completions", baseUrl, model: "m" })
        ).json(),
      ).toEqual({
        ok: false,
        error: { code: "model_not_usable", message: "This model can't be used with Taps. Choose another one." },
      });

      response = new Response("Incorrect API key provided.", { status: 400 });
      expect(
        await (
          await postJson(h.base, "/v1/providers/test", { kind: "chat-completions", baseUrl, model: "m" })
        ).json(),
      ).toEqual({
        ok: false,
        error: { code: "provider_auth", message: "The provider rejected the credentials (HTTP 400)." },
      });

      response = new Response("down", { status: 503 });
      expect(
        await (
          await postJson(h.base, "/v1/providers/test", { kind: "chat-completions", baseUrl, model: "m" })
        ).json(),
      ).toEqual({
        ok: false,
        error: { code: "provider_unavailable", message: "The provider is unavailable (HTTP 503)." },
      });

      response = sseResponse(["data: {not json}\n\n"]);
      expect(
        await (
          await postJson(h.base, "/v1/providers/test", { kind: "chat-completions", baseUrl, model: "m" })
        ).json(),
      ).toEqual({
        ok: false,
        error: { code: "model_not_usable", message: "This model can't be used with Taps. Choose another one." },
      });

      response = sseResponse([sseChunk({}, "stop"), "data: [DONE]\n\n"]);
      expect(
        await (
          await postJson(h.base, "/v1/providers/test", { kind: "chat-completions", baseUrl, model: "m" })
        ).json(),
      ).toEqual({
        ok: false,
        error: { code: "model_not_usable", message: "This model can't be used with Taps. Choose another one." },
      });

      response = new Response("missing", { status: 404 });
      expect(await (await postJson(h.base, "/v1/providers/test", { kind: "chat-completions", baseUrl })).json()).toEqual({
        ok: true,
        keyVerified: false,
        reply: "not_tested",
        models: [],
        suggestedModel: null,
        modelsTruncated: false,
      });
    });
  });

  test("config providers are tested without exposing their URL or key", async () => {
    await withTempPath(async () => {
      const key = fakeKey("bbbb");
      let mode: "models" | "reply" = "models";
      const upstream = await startUpstream((request) => {
        if (new URL(request.url).pathname === "/v1/models") {
          return json({ data: [{ id: "claude-sonnet-4-5", display_name: "Claude Sonnet 4.5" }] });
        }
        if (new URL(request.url).pathname === "/v1/chat/completions") return sseText("OK");
        return json({ error: "unexpected" }, 500);
      });
      const driver = new ChatCompletionsDriver({
        id: "cfg",
        name: "Config API",
        baseUrl: `${upstream.url}/v1`,
        apiKey: key,
        preset: "anthropic",
      });
      const h = await startHarness({ providers: new ProviderRegistry([driver]) });

      const listResponse = await postJson(h.base, "/v1/providers/test", { providerId: "cfg" });
      const listText = await listResponse.text();
      expect(listText).not.toContain(key);
      expect(listText).not.toContain(upstream.url);
      expect(JSON.parse(listText)).toEqual({
        ok: true,
        keyVerified: true,
        reply: "not_tested",
        models: [{ id: "claude-sonnet-4-5", name: "Claude Sonnet 4.5" }],
        suggestedModel: "claude-sonnet-4-5",
        modelsTruncated: false,
      });
      expect(upstream.requests[0]?.path).toBe("/v1/models");
      expect(upstream.requests[0]?.search).toBe("?limit=1000");
      expect(upstream.requests[0]?.headers.get("x-api-key")).toBe(key);
      expect(upstream.requests[0]?.headers.get("anthropic-version")).toBe("2023-06-01");

      mode = "reply";
      const replyResponse = await postJson(h.base, "/v1/providers/test", { providerId: "cfg", model: "claude-sonnet-4-5" });
      const replyText = await replyResponse.text();
      expect(replyText).not.toContain(key);
      expect(replyText).not.toContain(upstream.url);
      expect(JSON.parse(replyText)).toMatchObject({ ok: true, keyVerified: true, reply: "received" });
      expect(mode).toBe("reply");

      for (const body of [
        { providerId: "cfg", apiKey: key },
        { providerId: "cfg", apiKey: null },
        { providerId: "cfg", baseUrl: `${upstream.url}/v1` },
      ]) {
        const refused = await postJson(h.base, "/v1/providers/test", body);
        expect(refused.status).toBe(409);
        expect(await refused.json()).toEqual({
          error: "provider_read_only",
          message: "This provider is set in the server's configuration and can only be changed there.",
        });
      }
    });
  });

  test("managed providers use the saved key, work while disabled and refuse sending a key to another origin", async () => {
    await withTempPath(async () => {
      const key1 = fakeKey("c1d2");
      const key2 = fakeKey("e3f4");
      const one = await startUpstream(() => json({ data: [{ id: "m1" }] }));
      const two = await startUpstream(() => json({ data: [{ id: "m2" }] }));
      const h = await startHarness();
      const created = await postJson(h.base, "/v1/providers", {
        kind: "chat-completions",
        name: "Saved",
        baseUrl: `${one.url}/v1`,
        apiKey: key1,
      });
      expect(created.status).toBe(201);

      const first = await postJson(h.base, "/v1/providers/test", { providerId: "saved" });
      const firstText = await first.text();
      expect(firstText).not.toContain(key1);
      expect(JSON.parse(firstText)).toMatchObject({ ok: true, reply: "not_tested", models: [{ id: "m1" }] });
      expect(one.requests.at(-1)?.headers.get("authorization")).toBe(`Bearer ${key1}`);

      const disabled = await fetch(`${h.base}/v1/providers/saved`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ enabled: false }),
      });
      expect(disabled.status).toBe(200);
      const again = await postJson(h.base, "/v1/providers/test", { providerId: "saved" });
      expect(again.status).toBe(200);
      expect(await again.json()).toMatchObject({ ok: true });
      expect(one.requests.at(-1)?.headers.get("authorization")).toBe(`Bearer ${key1}`);

      const noKey = await postJson(h.base, "/v1/providers/test", { providerId: "saved", apiKey: null });
      expect(await noKey.json()).toMatchObject({ ok: true });
      expect(one.requests.at(-1)?.headers.get("authorization")).toBeNull();

      const beforeTwo = two.requests.length;
      const refused = await postJson(h.base, "/v1/providers/test", {
        providerId: "saved",
        baseUrl: `${two.url}/v1`,
      });
      expect(refused.status).toBe(400);
      expect(await refused.json()).toEqual({
        error: "api_key_required",
        message: "Enter the API key again when you change the server of a provider.",
      });
      expect(two.requests).toHaveLength(beforeTwo);
      expect(one.requests).toHaveLength(3);

      const moved = await postJson(h.base, "/v1/providers/test", {
        providerId: "saved",
        baseUrl: `${two.url}/v1`,
        apiKey: key2,
      });
      const movedText = await moved.text();
      expect(movedText).not.toContain(key2);
      expect(JSON.parse(movedText)).toMatchObject({ ok: true, models: [{ id: "m2" }] });
      expect(two.requests.at(-1)?.headers.get("authorization")).toBe(`Bearer ${key2}`);

      const movedNoKey = await postJson(h.base, "/v1/providers/test", {
        providerId: "saved",
        baseUrl: `${two.url}/v1`,
        apiKey: null,
      });
      expect(await movedNoKey.json()).toMatchObject({ ok: true });
      expect(two.requests.at(-1)?.headers.get("authorization")).toBeNull();

      const unknown = await postJson(h.base, "/v1/providers/test", { providerId: "missing" });
      expect(unknown.status).toBe(404);
      expect(await unknown.json()).toEqual({ error: "not_found", message: "Not found." });
    });
  });

  test("command-line checks honour the switch, program presence and saved providers", async () => {
    await withTempPath(async (dir) => {
      const marker = join(dir.dir, "claude-ran");
      writeBunScript(
        dir.dir,
        "claude",
        `import { appendFileSync, existsSync } from "node:fs";
appendFileSync(${JSON.stringify(marker)}, "ran\\n");
process.stdout.write(JSON.stringify({ loggedIn: true, email: "secret@example.com", orgName: "Secret Org" }) + "\\n");`,
      );
      const off = await startHarness({ management: { allowCli: false } });
      const disabled = await postJson(off.base, "/v1/providers/test", { kind: "claude-cli" });
      expect(disabled.status).toBe(403);
      expect(await disabled.json()).toEqual({
        error: "cli_providers_disabled",
        message: "Command-line providers are not allowed on this server.",
      });
      expect(existsSync(marker)).toBe(false);

      const h = await startHarness({ management: { allowCli: true } });
      const ready = await postJson(h.base, "/v1/providers/test", { kind: "claude-cli" });
      const readyText = await ready.text();
      expect(readyText).not.toContain("secret@example.com");
      expect(readyText).not.toContain("Secret Org");
      expect(JSON.parse(readyText)).toEqual({
        ok: true,
        keyVerified: true,
        reply: "not_tested",
        models: [
          { id: "sonnet", name: "Claude Sonnet" },
          { id: "opus", name: "Claude Opus" },
          { id: "haiku", name: "Claude Haiku" },
        ],
        suggestedModel: "sonnet",
        modelsTruncated: false,
      });
      expect(readFileSync(marker, "utf8")).toBe("ran\n");

      writeBunScript(dir.dir, "claude", 'process.stdout.write(JSON.stringify({ loggedIn: false }) + "\\n");');
      const signedOut = await postJson(h.base, "/v1/providers/test", { kind: "claude-cli" });
      expect(signedOut.status).toBe(200);
      expect(await signedOut.json()).toEqual({
        ok: false,
        error: { code: "provider_auth", message: "Not signed in on the server." },
      });

      writeBunScript(dir.dir, "claude", 'process.stdout.write("not json\\n");');
      const unverified = await postJson(h.base, "/v1/providers/test", { kind: "claude-cli" });
      expect(unverified.status).toBe(200);
      expect(await unverified.json()).toMatchObject({ ok: true, keyVerified: false, reply: "not_tested" });

      const created = await postJson(h.base, "/v1/providers", { kind: "claude-cli", defaultModel: "sonnet" });
      expect(created.status).toBe(201);
      const saved = await postJson(h.base, "/v1/providers/test", { providerId: "claude-cli" });
      expect(saved.status).toBe(200);
      expect(await saved.json()).toMatchObject({ ok: true, keyVerified: false });

      for (const extra of [{ apiKey: "x" }, { baseUrl: "http://127.0.0.1:1/v1" }]) {
        const refused = await postJson(h.base, "/v1/providers/test", { providerId: "claude-cli", ...extra });
        expect(refused.status).toBe(400);
        expect(await refused.json()).toMatchObject({ error: "invalid_request" });
      }

      const noProgram = await withTempPath(async (emptyDir) => {
        expect(emptyDir).toBeDefined();
        const missing = await startHarness({ management: { allowCli: true } });
        return postJson(missing.base, "/v1/providers/test", { kind: "claude-cli" });
      });
      expect(noProgram.status).toBe(400);
      expect(await noProgram.json()).toEqual({
        error: "invalid_request",
        message: "That command-line tool is not installed on the server.",
      });
    });
  });

  test("a command-line model check receives the prompt and tool and counts a tool call as a reply", async () => {
    await withTempPath(async (dir) => {
      const capture = join(dir.dir, "stdin.txt");
      writeBunScript(
        dir.dir,
        "codex",
        `import { readFileSync, writeFileSync } from "node:fs";
let stdin = "";
try { stdin = readFileSync(0, "utf8"); } catch {}
const args = process.argv.slice(2);
let system = "";
const rawSystem = args.find((arg) => arg.startsWith("model_instructions_file="));
if (rawSystem !== undefined) {
  try { system = readFileSync(JSON.parse(rawSystem.slice(rawSystem.indexOf("=") + 1)), "utf8"); } catch {}
}
writeFileSync(${JSON.stringify(capture)}, JSON.stringify({ stdin, system }));
const reply = JSON.stringify({ calls: [{ name: "send_message", arguments: JSON.stringify({ text: "hi" }) }] });
process.stdout.write(JSON.stringify({ type: "item.completed", item: { type: "agent_message", text: reply } }) + "\\n");
process.stdout.write(JSON.stringify({ type: "turn.completed" }) + "\\n");`,
      );
      const h = await startHarness({ management: { allowCli: true } });
      const response = await postJson(h.base, "/v1/providers/test", {
        kind: "codex-cli",
        model: "gpt-test",
      });
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual({
        ok: true,
        keyVerified: true,
        reply: "received",
        models: [],
        suggestedModel: null,
        modelsTruncated: false,
      });
      const captured = JSON.parse(readFileSync(capture, "utf8")) as { stdin: string; system: string };
      expect(captured.stdin).toContain("Reply with the single word OK.");
      expect(captured.system).toContain("send_message");
    });
  });

  test("at most four checks run at once and the fifth gets 429", async () => {
    await withTempPath(async () => {
      let gateOpen: () => void = () => {};
      const gate = new Promise<void>((resolve) => {
        gateOpen = resolve;
      });
      let seenCount = 0;
      let fourSeen: () => void = () => {};
      const four = new Promise<void>((resolve) => {
        fourSeen = resolve;
      });
      const upstream = await startUpstream(async (request) => {
        if (new URL(request.url).pathname === "/v1/chat/completions") {
          seenCount += 1;
          if (seenCount === 4) fourSeen();
          await gate;
          return sseText("OK");
        }
        return json({ data: [] });
      });
      const h = await startHarness();
      const body = { kind: "chat-completions", baseUrl: `${upstream.url}/v1`, model: "m" };
      const pending = Array.from({ length: 4 }, () => postJson(h.base, "/v1/providers/test", body));
      await four;
      const fifth = await postJson(h.base, "/v1/providers/test", body);
      expect(fifth.status).toBe(429);
      expect(await fifth.json()).toEqual({
        error: "too_many_checks",
        message: "Too many checks are running. Try again in a moment.",
      });
      gateOpen();
      for (const response of await Promise.all(pending)) {
        expect(response.status).toBe(200);
        expect(await response.json()).toMatchObject({ ok: true });
      }
      expect(seenCount).toBe(4);
    });
  });

  test("client disconnects abort the upstream request and a hanging program", async () => {
    await withTempPath(async (dir) => {
      let started: () => void = () => {};
      const startedPromise = new Promise<void>((resolve) => {
        started = resolve;
      });
      let aborted: () => void = () => {};
      const abortedPromise = new Promise<void>((resolve) => {
        aborted = resolve;
      });
      const upstream = await startUpstream(async (request) => {
        started();
        await new Promise<void>((resolve) => {
          if (request.signal.aborted) resolve();
          else request.signal.addEventListener("abort", () => resolve());
        });
        aborted();
        return new Response("", { status: 499 });
      });
      const h = await startHarness();
      const controller = new AbortController();
      const pending = fetch(`${h.base}/v1/providers/test`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ kind: "chat-completions", baseUrl: `${upstream.url}/v1`, model: "m" }),
        signal: controller.signal,
      });
      await startedPromise;
      controller.abort();
      await pending.catch(() => {});
      await abortedPromise;

      const pidPath = join(dir.dir, "claude.pid");
      writeBunScript(
        dir.dir,
        "claude",
        `import { writeFileSync } from "node:fs";
writeFileSync(${JSON.stringify(pidPath)}, String(process.pid));
setInterval(() => {}, 1000);`,
      );
      const cli = await startHarness({ management: { allowCli: true } });
      const cliController = new AbortController();
      const cliPending = fetch(`${cli.base}/v1/providers/test`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ kind: "claude-cli" }),
        signal: cliController.signal,
      });
      const deadline = Date.now() + 3000;
      while (!existsSync(pidPath) && Date.now() < deadline) await new Promise((resolve) => setTimeout(resolve, 10));
      const pid = Number(readFileSync(pidPath, "utf8"));
      cliController.abort();
      await cliPending.catch(() => {});
      const goneDeadline = Date.now() + 3000;
      let alive = true;
      while (Date.now() < goneDeadline) {
        try {
          process.kill(pid, 0);
        } catch {
          alive = false;
          break;
        }
        await new Promise((resolve) => setTimeout(resolve, 20));
      }
      expect(alive).toBe(false);
    });
  });

  test("token rules guard the test route but not detection, and read-only refuses checks", async () => {
    await withTempPath(async (dir) => {
      const marker = join(dir.dir, "claude-ran");
      writeBunScript(
        dir.dir,
        "claude",
        `import { writeFileSync } from "node:fs";
writeFileSync(${JSON.stringify(marker)}, "ran");
process.stdout.write(JSON.stringify({ loggedIn: true }) + "\\n");`,
      );
      let ollamaHits = 0;
      const ollama = Bun.serve({
        hostname: "127.0.0.1",
        port: 0,
        fetch() {
          ollamaHits += 1;
          return json({ data: [{ id: "llama3" }] });
        },
      });
      upstreams.push(ollama);
      const token = "admin-" + "token-".repeat(3) + "value";
      const wrong = "wrong-" + "token-".repeat(3) + "x";
      const h = await startHarness({
        management: {
          adminToken: token,
          allowCli: true,
          ollamaBaseUrl: `http://127.0.0.1:${ollama.port}/v1`,
        },
      });
      const noToken = await postJson(h.base, "/v1/providers/test", { kind: "claude-cli" });
      expect(noToken.status).toBe(401);
      expect(noToken.headers.get("www-authenticate")).toBe("Bearer");
      expect(await noToken.json()).toEqual({
        error: "admin_token_required",
        message: "This server needs an admin token to change providers.",
      });
      const badToken = await postJson(h.base, "/v1/providers/test", { kind: "claude-cli" }, { "X-Taps-Admin-Token": wrong });
      expect(badToken.status).toBe(401);
      expect(await badToken.json()).toEqual({
        error: "admin_token_invalid",
        message: "The admin token is not correct.",
      });
      expect(existsSync(marker)).toBe(false);

      const detected = await fetch(`${h.base}/v1/providers/detected`);
      expect(detected.status).toBe(200);
      const detectedBody = (await detected.json()) as {
        detected: Array<{ id: string; providerId: string | null }>;
      };
      expect(detectedBody.detected.map((entry) => entry.id)).toEqual(["claude-cli", "ollama"]);
      expect(existsSync(marker)).toBe(true);
      expect(ollamaHits).toBe(1);

      const allowed = await postJson(h.base, "/v1/providers/test", { kind: "claude-cli" }, { Authorization: `Bearer ${token}` });
      expect(allowed.status).toBe(200);
      expect(await allowed.json()).toMatchObject({ ok: true, keyVerified: true });

      const readonly = await startHarness({
        management: { adminToken: token, readonly: true, allowCli: true, ollamaBaseUrl: `http://127.0.0.1:${ollama.port}/v1` },
      });
      const refused = await postJson(readonly.base, "/v1/providers/test", { kind: "claude-cli" }, { Authorization: `Bearer ${token}` });
      expect(refused.status).toBe(403);
      expect(await refused.json()).toEqual({
        error: "config_readonly",
        message: "Provider settings are read-only on this server.",
      });
      const readonlyDetected = await fetch(`${readonly.base}/v1/providers/detected`);
      expect(await readonlyDetected.json()).toEqual({ detected: [] });
      const readonlyListing = (await (await fetch(`${readonly.base}/v1/providers`)).json()) as { presets: unknown[] };
      expect(readonlyListing.presets).toEqual([]);
    });
  });

  test("detection returns cached entries with providerId updated on every request", async () => {
    await withTempPath(async (dir) => {
      const countPath = join(dir.dir, "count.txt");
      writeBunScript(
        dir.dir,
        "claude",
        `import { appendFileSync } from "node:fs";
appendFileSync(${JSON.stringify(countPath)}, "x\\n");
process.stdout.write(JSON.stringify({ loggedIn: true, email: "secret@example.com", orgName: "Secret Org" }) + "\\n");`,
      );
      let ollamaHits = 0;
      const ollama = Bun.serve({
        hostname: "127.0.0.1",
        port: 0,
        fetch() {
          ollamaHits += 1;
          return json({ data: [{ id: "llama3", display_name: "Llama 3" }] });
        },
      });
      upstreams.push(ollama);
      const h = await startHarness({
        management: { allowCli: true, ollamaBaseUrl: `http://127.0.0.1:${ollama.port}/v1` },
      });

      const firstResponse = await fetch(`${h.base}/v1/providers/detected`);
      const firstText = await firstResponse.text();
      expect(firstText).not.toContain("secret@example.com");
      expect(firstText).not.toContain("Secret Org");
      const first = JSON.parse(firstText) as {
        detected: Array<{ id: string; providerId: string | null; models: unknown[]; baseUrl: string | null }>;
      };
      expect(first.detected.map((entry) => entry.id)).toEqual(["claude-cli", "ollama"]);
      expect(first.detected[0]?.providerId).toBeNull();
      expect(first.detected[0]?.models).toHaveLength(3);
      expect(first.detected[1]?.providerId).toBeNull();
      expect(first.detected[1]?.baseUrl).toBe(`http://127.0.0.1:${ollama.port}/v1`);
      expect(readFileSync(countPath, "utf8")).toBe("x\n");
      expect(ollamaHits).toBe(1);

      const createdCli = await postJson(h.base, "/v1/providers", { kind: "claude-cli", defaultModel: "sonnet" });
      expect(createdCli.status).toBe(201);
      const createdOllama = await postJson(h.base, "/v1/providers", {
        kind: "chat-completions",
        name: "Local Ollama",
        baseUrl: "http://127.0.0.1:11434/v1",
      });
      expect(createdOllama.status).toBe(201);

      const second = (await (await fetch(`${h.base}/v1/providers/detected`)).json()) as {
        detected: Array<{ id: string; providerId: string | null }>;
      };
      expect(second.detected[0]?.providerId).toBe("claude-cli");
      expect(second.detected[1]?.providerId).toBe("local-ollama");
      expect(readFileSync(countPath, "utf8")).toBe("x\n");
      expect(ollamaHits).toBe(1);
    });
  });

  test("reserved paths reject other methods and old stored rows keep working", async () => {
    await withTempPath(async () => {
      const h = await startHarness();
      const getTest = await fetch(`${h.base}/v1/providers/test`);
      expect(getTest.status).toBe(405);
      expect(getTest.headers.get("allow")).toBe("POST");
      const postDetected = await postJson(h.base, "/v1/providers/detected", {});
      expect(postDetected.status).toBe(405);
      expect(postDetected.headers.get("allow")).toBe("GET");
      const patchTest = await fetch(`${h.base}/v1/providers/test`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ name: "Nope" }),
      });
      expect(patchTest.status).toBe(405);
      expect(patchTest.headers.get("allow")).toBe("POST");
      const deleteDetected = await fetch(`${h.base}/v1/providers/detected`, { method: "DELETE" });
      expect(deleteDetected.status).toBe(405);
      expect(deleteDetected.headers.get("allow")).toBe("GET");
      const putTest = await fetch(`${h.base}/v1/providers/test`, { method: "PUT" });
      expect(putTest.status).toBe(405);
      expect(putTest.headers.get("allow")).toBe("POST");
      expect(await listProviders(h.db)).toEqual([]);

      for (const [name, expected] of [
        ["Test", "test-2"],
        ["Detected", "detected-2"],
        ["Chat completions", "chat-completions-2"],
      ] as const) {
        const created = await postJson(h.base, "/v1/providers", {
          kind: "chat-completions",
          name,
          baseUrl: "http://127.0.0.1:9/v1",
        });
        expect(created.status).toBe(201);
        expect(((await created.json()) as { provider: { id: string } }).provider.id).toBe(expected);
      }

      const legacy = await startHarness({
        preload(db) {
          insertProvider(db, {
            id: "test",
            kind: "chat-completions",
            name: "Old Test",
            baseUrl: "http://127.0.0.1:9/v1",
          });
          insertProvider(db, {
            id: "detected",
            kind: "chat-completions",
            name: "Old Detected",
            baseUrl: "http://127.0.0.1:9/v1",
          });
        },
      });
      const patched = await fetch(`${legacy.base}/v1/providers/test`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ name: "Renamed Old" }),
      });
      expect(patched.status).toBe(200);
      expect(((await patched.json()) as { provider: { name: string; id: string } }).provider).toMatchObject({
        id: "test",
        name: "Renamed Old",
      });
      const deleted = await fetch(`${legacy.base}/v1/providers/detected`, { method: "DELETE" });
      expect(deleted.status).toBe(204);
    });
  });

  test("validates bodies and refuses unknown fields and kind with providerId", async () => {
    await withTempPath(async () => {
      const h = await startHarness();
      const empty = await postJson(h.base, "/v1/providers/test", {});
      expect(empty.status).toBe(400);
      expect(await empty.json()).toMatchObject({ error: "invalid_request" });
      const unknown = await postJson(h.base, "/v1/providers/test", {
        kind: "chat-completions",
        baseUrl: "http://127.0.0.1:9/v1",
        extra: true,
      });
      expect(unknown.status).toBe(400);
      expect(await unknown.json()).toEqual({ error: "invalid_request", message: 'Unknown field "extra".' });
      const kindWithId = await postJson(h.base, "/v1/providers/test", {
        providerId: "x",
        kind: "chat-completions",
      });
      expect(kindWithId.status).toBe(400);
      expect(await kindWithId.json()).toEqual({ error: "invalid_request", message: 'Unknown field "kind".' });
      const badModel = await postJson(h.base, "/v1/providers/test", {
        kind: "chat-completions",
        baseUrl: "http://127.0.0.1:9/v1",
        model: null,
      });
      expect(badModel.status).toBe(400);
      const badUrl = await postJson(h.base, "/v1/providers/test", {
        kind: "chat-completions",
        baseUrl: "ftp://example.com",
      });
      expect(badUrl.status).toBe(400);
      const badKey = await postJson(h.base, "/v1/providers/test", {
        kind: "chat-completions",
        baseUrl: "http://127.0.0.1:9/v1",
        apiKey: 42,
      });
      expect(badKey.status).toBe(400);
    });
  });
});
