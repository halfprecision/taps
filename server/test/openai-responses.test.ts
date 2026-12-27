import { afterAll, afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createApp, type App } from "../src/app.ts";
import { ConfigError, DEFAULT_CONFIG, loadConfig } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import { DEFAULT_OPENAI_BASE_URL, OpenAIResponsesDriver } from "../src/providers/responses.ts";
import { createProviderDriver } from "../src/providers/create.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { ProviderError, type ProviderEvent, type ProviderRequest } from "../src/providers/types.ts";
import { startServer } from "../src/server.ts";

interface CapturedRequest {
  readonly method: string;
  readonly path: string;
  readonly headers: Headers;
  readonly body: unknown;
}

interface ProviderServer {
  readonly server: Server<undefined>;
  readonly url: string;
  readonly requests: CapturedRequest[];
}

type Handler = (request: Request, server: Server<undefined>) => Response | Promise<Response>;

const servers: ProviderServer[] = [];
const harnesses: Harness[] = [];

interface Harness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
}

async function startProvider(handler: Handler): Promise<ProviderServer> {
  const requests: CapturedRequest[] = [];
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request, srv) {
      let body: unknown = null;
      try {
        body = await request.json();
      } catch {
        body = null;
      }
      requests.push({
        method: request.method,
        path: new URL(request.url).pathname,
        headers: request.headers,
        body,
      });
      return handler(request, srv);
    },
  });
  const entry: ProviderServer = { server, url: `http://127.0.0.1:${server.port}`, requests };
  servers.push(entry);
  return entry;
}

async function startHarness(drivers: readonly OpenAIResponsesDriver[] = []): Promise<Harness> {
  const db = openDatabase(":memory:");
  const app = createApp({
    db,
    providers: new ProviderRegistry(drivers),
    providerManagement: { ollamaBaseUrl: "http://127.0.0.1:9/v1" },
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const h: Harness = { db, app, server, base: `http://127.0.0.1:${server.port}` };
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
});

afterAll(async () => {
  for (const entry of servers) {
    await entry.server.stop(true);
  }
});

function sseResponse(chunks: readonly string[]): Response {
  const encoder = new TextEncoder();
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      for (const chunk of chunks) {
        controller.enqueue(encoder.encode(chunk));
      }
      controller.close();
    },
  });
  return new Response(stream, { headers: { "Content-Type": "text/event-stream" } });
}

function sseEvent(type: string, payload: Record<string, unknown> = {}): string {
  return `event: ${type}\ndata: ${JSON.stringify({ type, ...payload })}\n\n`;
}

const REQUEST: ProviderRequest = {
  model: "gpt-5",
  system: "You are test.",
  messages: [
    { role: "user", text: "hi" },
    {
      role: "assistant",
      text: "hello",
      toolCalls: [{ id: "call_1", name: "send_message", arguments: "{\"text\":\"yo\"}" }],
    },
    { role: "tool", callId: "call_1", output: "sent" },
  ],
  tools: [{ name: "send_message", description: "Send.", parameters: { type: "object" } }],
};

async function collect(
  driver: OpenAIResponsesDriver,
  request: ProviderRequest = REQUEST,
  signal: AbortSignal = new AbortController().signal,
): Promise<ProviderEvent[]> {
  const events: ProviderEvent[] = [];
  for await (const event of driver.stream(request, signal)) {
    events.push(event);
  }
  return events;
}

function expectConfigError(fn: () => unknown): ConfigError {
  try {
    fn();
  } catch (error) {
    expect(error).toBeInstanceOf(ConfigError);
    return error as ConfigError;
  }
  throw new Error("expected ConfigError");
}

describe("openai-responses driver request shape", () => {
  test("posts to /responses with the full request shape and headers", async () => {
    const provider = await startProvider(() =>
      sseResponse([sseEvent("response.completed", { response: { status: "completed" } })]),
    );
    const driver = new OpenAIResponsesDriver({
      baseUrl: `${provider.url}/v1/`,
      apiKey: "test-key",
      reasoningEffort: "high",
    });
    expect(await collect(driver)).toEqual([{ type: "finish", reason: "stop" }]);

    expect(provider.requests).toHaveLength(1);
    const sent = provider.requests[0];
    expect(sent?.method).toBe("POST");
    expect(sent?.path).toBe("/v1/responses");
    expect(sent?.headers.get("authorization")).toBe("Bearer test-key");
    expect(sent?.headers.get("content-type")).toContain("application/json");
    expect(sent?.headers.get("accept")).toBe("text/event-stream");
    expect(sent?.body).toEqual({
      model: "gpt-5",
      stream: true,
      instructions: "You are test.",
      reasoning: { effort: "high" },
      input: [
        { type: "message", role: "user", content: "hi" },
        { type: "message", role: "assistant", content: "hello" },
        {
          type: "function_call",
          call_id: "call_1",
          name: "send_message",
          arguments: "{\"text\":\"yo\"}",
        },
        { type: "function_call_output", call_id: "call_1", output: "sent" },
      ],
      tools: [
        {
          type: "function",
          name: "send_message",
          description: "Send.",
          parameters: { type: "object" },
          strict: false,
        },
      ],
    });
  });

  test("omits the key, instructions, reasoning and tools when unset or empty", async () => {
    const provider = await startProvider(() =>
      sseResponse([sseEvent("response.completed", { response: { status: "completed" } })]),
    );
    const driver = new OpenAIResponsesDriver({ baseUrl: provider.url, apiKey: "   " });
    await collect(driver, {
      model: "m",
      system: "",
      messages: [{ role: "user", text: "hi" }],
      tools: [],
    });
    const sent = provider.requests[0];
    expect(sent?.headers.get("authorization")).toBeNull();
    expect(sent?.body).toEqual({
      model: "m",
      stream: true,
      input: [{ type: "message", role: "user", content: "hi" }],
    });
  });

  test("defaults baseUrl, id, name and preset", () => {
    expect(DEFAULT_OPENAI_BASE_URL).toBe("https://api.openai.com/v1");
    const driver = new OpenAIResponsesDriver({});
    expect(driver.id).toBe("openai-responses");
    expect(driver.preset).toBe("openai");
    expect((driver as unknown as { baseUrl: string }).baseUrl).toBe("https://api.openai.com/v1");
    expect(driver.describe()).toEqual({
      name: "OpenAI",
      kind: "openai-responses",
      available: true,
      capabilities: { toolCalls: "native", streaming: true },
    });
  });

  test("maps user parts to input_text and input_image data URIs", async () => {
    const provider = await startProvider(() =>
      sseResponse([sseEvent("response.completed", { response: { status: "completed" } })]),
    );
    const driver = new OpenAIResponsesDriver({ baseUrl: provider.url });
    await collect(driver, {
      model: "m",
      system: "",
      tools: [],
      messages: [
        {
          role: "user",
          text: "see\n\n[Image \"cat.png\" (image/png, 3 bytes); the picture itself is not included]",
          parts: [
            { type: "text", text: "see" },
            { type: "image", mimeType: "image/png", data: "aGVsbG8=" },
          ],
        },
        { role: "user", text: "plain" },
      ],
    });
    expect(provider.requests[0]?.body).toEqual({
      model: "m",
      stream: true,
      input: [
        {
          type: "message",
          role: "user",
          content: [
            { type: "input_text", text: "see" },
            { type: "input_image", image_url: "data:image/png;base64,aGVsbG8=" },
          ],
        },
        { type: "message", role: "user", content: "plain" },
      ],
    });
  });
});

describe("openai-responses streaming", () => {
  test("streams text deltas and ignores comments and lifecycle events", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        ": keep-alive\n\n",
        sseEvent("response.created", { response: { id: "resp_1", status: "in_progress" } }),
        sseEvent("response.in_progress", { response: { id: "resp_1", status: "in_progress" } }),
        sseEvent("response.output_text.delta", { delta: "Hel" }),
        sseEvent("response.reasoning_summary_text.delta", { delta: "thinking" }),
        sseEvent("response.output_text.delta", { delta: "lo" }),
        sseEvent("response.output_text.done", { text: "Hello" }),
        sseEvent("response.completed", { response: { status: "completed" } }),
      ]),
    );
    const driver = new OpenAIResponsesDriver({ baseUrl: provider.url });
    expect(await collect(driver)).toEqual([
      { type: "text_delta", text: "Hel" },
      { type: "text_delta", text: "lo" },
      { type: "finish", reason: "stop" },
    ]);
  });

  test("handles CRLF framing, split UTF-8, event names as fallback and [DONE]", async () => {
    const encoder = new TextEncoder();
    const text = `event: response.output_text.delta\ndata: ${JSON.stringify({ delta: "ab😀cd" })}\r\n\r\n`;
    const done = "data: [DONE]\r\n\r\n";
    const bytes = encoder.encode(`: keep-alive\r\n${text}${done}`);
    const provider = await startProvider(
      () =>
        new Response(
          new ReadableStream<Uint8Array>({
            start(controller) {
              controller.enqueue(bytes.slice(0, 30));
              controller.enqueue(bytes.slice(30));
              controller.close();
            },
          }),
          { headers: { "Content-Type": "text/event-stream" } },
        ),
    );
    const driver = new OpenAIResponsesDriver({ baseUrl: provider.url });
    expect(await collect(driver)).toEqual([
      { type: "text_delta", text: "ab😀cd" },
      { type: "finish", reason: "stop" },
    ]);
  });

  test("[DONE] ends open tool calls and finishes with tool_calls", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        sseEvent("response.output_item.added", {
          output_index: 0,
          item: { id: "fc_1", type: "function_call", call_id: "call_1", name: "send_message" },
        }),
        "data: [DONE]\n\n",
      ]),
    );
    const events = await collect(new OpenAIResponsesDriver({ baseUrl: provider.url }));
    expect(events).toEqual([
      { type: "tool_call_start", index: 0, id: "call_1", name: "send_message" },
      { type: "tool_call_end", index: 0 },
      { type: "finish", reason: "tool_calls" },
    ]);
  });

  test("maps incomplete responses to length, content_filter and other", async () => {
    for (const [reason, expected] of [
      ["max_output_tokens", "length"],
      ["content_filter", "content_filter"],
      ["something_else", "other"],
    ] as const) {
      const provider = await startProvider(() =>
        sseResponse([
          sseEvent("response.incomplete", {
            response: { status: "incomplete", incomplete_details: { reason } },
          }),
        ]),
      );
      expect(await collect(new OpenAIResponsesDriver({ baseUrl: provider.url }))).toEqual([
        { type: "finish", reason: expected },
      ]);
    }
    const completedIncomplete = await startProvider(() =>
      sseResponse([
        sseEvent("response.completed", {
          response: { status: "incomplete", incomplete_details: { reason: "max_output_tokens" } },
        }),
      ]),
    );
    expect(await collect(new OpenAIResponsesDriver({ baseUrl: completedIncomplete.url }))).toEqual([
      { type: "finish", reason: "length" },
    ]);
  });
});

describe("openai-responses tool calls", () => {
  test("assembles a streamed function call with split argument deltas", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        sseEvent("response.output_item.added", {
          output_index: 1,
          item: {
            id: "fc_1",
            type: "function_call",
            call_id: "call_1",
            name: "send_message",
            arguments: "",
          },
        }),
        sseEvent("response.function_call_arguments.delta", {
          item_id: "fc_1",
          output_index: 1,
          delta: "{\"te",
        }),
        sseEvent("response.function_call_arguments.delta", {
          item_id: "fc_1",
          output_index: 1,
          delta: "xt\":\"hi\"}",
        }),
        sseEvent("response.function_call_arguments.done", {
          item_id: "fc_1",
          output_index: 1,
          arguments: "{\"text\":\"hi\"}",
        }),
        sseEvent("response.output_item.done", {
          output_index: 1,
          item: {
            id: "fc_1",
            type: "function_call",
            call_id: "call_1",
            name: "send_message",
            arguments: "{\"text\":\"hi\"}",
          },
        }),
        sseEvent("response.completed", { response: { status: "completed" } }),
      ]),
    );
    const events = await collect(new OpenAIResponsesDriver({ baseUrl: provider.url }));
    expect(events).toEqual([
      { type: "tool_call_start", index: 0, id: "call_1", name: "send_message" },
      { type: "tool_call_delta", index: 0, argumentsDelta: "{\"te" },
      { type: "tool_call_delta", index: 0, argumentsDelta: "xt\":\"hi\"}" },
      { type: "tool_call_end", index: 0 },
      { type: "finish", reason: "tool_calls" },
    ]);
  });

  test("gives parallel tool calls sequential indexes even after non-call items", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        sseEvent("response.output_item.added", {
          output_index: 0,
          item: { id: "rs_1", type: "reasoning" },
        }),
        sseEvent("response.output_item.added", {
          output_index: 1,
          item: { id: "msg_1", type: "message", role: "assistant" },
        }),
        sseEvent("response.output_item.added", {
          output_index: 2,
          item: { id: "fc_a", type: "function_call", call_id: "call_a", name: "tool_a" },
        }),
        sseEvent("response.output_item.added", {
          output_index: 3,
          item: { id: "fc_b", type: "function_call", call_id: "call_b", name: "tool_b" },
        }),
        sseEvent("response.output_item.done", {
          output_index: 2,
          item: {
            id: "fc_a",
            type: "function_call",
            call_id: "call_a",
            name: "tool_a",
            arguments: "{\"a\":1}",
          },
        }),
        sseEvent("response.output_item.done", {
          output_index: 3,
          item: {
            id: "fc_b",
            type: "function_call",
            call_id: "call_b",
            name: "tool_b",
            arguments: "{\"b\":2}",
          },
        }),
        sseEvent("response.completed", { response: { status: "completed" } }),
      ]),
    );
    const events = await collect(new OpenAIResponsesDriver({ baseUrl: provider.url }));
    expect(events).toEqual([
      { type: "tool_call_start", index: 0, id: "call_a", name: "tool_a" },
      { type: "tool_call_start", index: 1, id: "call_b", name: "tool_b" },
      { type: "tool_call_delta", index: 0, argumentsDelta: "{\"a\":1}" },
      { type: "tool_call_end", index: 0 },
      { type: "tool_call_delta", index: 1, argumentsDelta: "{\"b\":2}" },
      { type: "tool_call_end", index: 1 },
      { type: "finish", reason: "tool_calls" },
    ]);
  });

  test("accepts a tool call delivered only in output_item.done", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        sseEvent("response.output_item.done", {
          output_index: 0,
          item: {
            id: "fc_2",
            type: "function_call",
            call_id: "call_2",
            name: "send_message",
            arguments: "{\"text\":\"ok\"}",
          },
        }),
        sseEvent("response.completed", { response: { status: "completed" } }),
      ]),
    );
    const events = await collect(new OpenAIResponsesDriver({ baseUrl: provider.url }));
    expect(events).toEqual([
      { type: "tool_call_start", index: 0, id: "call_2", name: "send_message" },
      { type: "tool_call_delta", index: 0, argumentsDelta: "{\"text\":\"ok\"}" },
      { type: "tool_call_end", index: 0 },
      { type: "finish", reason: "tool_calls" },
    ]);
  });

  test("buffers argument deltas that arrive before output_item.added", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        sseEvent("response.function_call_arguments.delta", {
          item_id: "fc_buf",
          output_index: 0,
          delta: "{\"x\":",
        }),
        sseEvent("response.function_call_arguments.delta", {
          item_id: "fc_buf",
          output_index: 0,
          delta: "1}",
        }),
        sseEvent("response.output_item.added", {
          output_index: 0,
          item: {
            id: "fc_buf",
            type: "function_call",
            call_id: "call_buf",
            name: "send_message",
            arguments: "",
          },
        }),
        sseEvent("response.output_item.done", {
          output_index: 0,
          item: {
            id: "fc_buf",
            type: "function_call",
            call_id: "call_buf",
            name: "send_message",
            arguments: "{\"x\":1}",
          },
        }),
        sseEvent("response.completed", { response: { status: "completed" } }),
      ]),
    );
    const events = await collect(new OpenAIResponsesDriver({ baseUrl: provider.url }));
    expect(events).toEqual([
      { type: "tool_call_start", index: 0, id: "call_buf", name: "send_message" },
      { type: "tool_call_delta", index: 0, argumentsDelta: "{\"x\":1}" },
      { type: "tool_call_end", index: 0 },
      { type: "finish", reason: "tool_calls" },
    ]);
  });

  test("round 2 sends function_call and function_call_output and streams final text", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        sseEvent("response.output_text.delta", { delta: "Done" }),
        sseEvent("response.completed", { response: { status: "completed" } }),
      ]),
    );
    const driver = new OpenAIResponsesDriver({ baseUrl: provider.url, apiKey: "test-key" });
    const events = await collect(driver, {
      model: "gpt-5",
      system: "",
      tools: [{ name: "send_message", description: "Send.", parameters: { type: "object" } }],
      messages: [
        { role: "user", text: "hi" },
        {
          role: "assistant",
          text: "",
          toolCalls: [{ id: "call_1", name: "send_message", arguments: "{\"text\":\"hi\"}" }],
        },
        { role: "tool", callId: "call_1", output: "sent" },
      ],
    });
    expect(events).toEqual([
      { type: "text_delta", text: "Done" },
      { type: "finish", reason: "stop" },
    ]);
    const body = provider.requests[0]?.body as Record<string, unknown>;
    expect(body["input"]).toEqual([
      { type: "message", role: "user", content: "hi" },
      {
        type: "function_call",
        call_id: "call_1",
        name: "send_message",
        arguments: "{\"text\":\"hi\"}",
      },
      { type: "function_call_output", call_id: "call_1", output: "sent" },
    ]);
  });
});

describe("openai-responses cancellation and timeout", () => {
  test("a pre-aborted signal throws its reason, not a ProviderError", async () => {
    const provider = await startProvider(() =>
      sseResponse([sseEvent("response.completed", { response: { status: "completed" } })]),
    );
    const driver = new OpenAIResponsesDriver({ baseUrl: provider.url });
    const controller = new AbortController();
    const reason = new Error("already stopped");
    controller.abort(reason);
    const result = await collect(driver, REQUEST, controller.signal).catch((error: unknown) => error);
    expect(result).toBe(reason);
    expect(result).not.toBeInstanceOf(ProviderError);
  });

  test("aborting mid-stream throws the abort reason and reaches the server", async () => {
    let serverSawAbort = false;
    const provider = await startProvider((request) => {
      request.signal.addEventListener("abort", () => {
        serverSawAbort = true;
      });
      return new Response(
        new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(
              new TextEncoder().encode(sseEvent("response.output_text.delta", { delta: "hi" })),
            );
          },
        }),
        { headers: { "Content-Type": "text/event-stream" } },
      );
    });
    const driver = new OpenAIResponsesDriver({ baseUrl: provider.url, idleTimeoutMs: 5_000 });
    const controller = new AbortController();
    const reason = new Error("caller stopped");
    const promise = collect(driver, REQUEST, controller.signal);
    await new Promise((resolve) => setTimeout(resolve, 20));
    controller.abort(reason);
    const result = await promise.catch((error: unknown) => error);
    expect(result).toBe(reason);
    expect(result).not.toBeInstanceOf(ProviderError);
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(serverSawAbort).toBe(true);
  });

  test("the idle timeout aborts a silent provider", async () => {
    const provider = await startProvider(async () => {
      await new Promise(() => {});
      return new Response("never");
    });
    const driver = new OpenAIResponsesDriver({ baseUrl: provider.url, idleTimeoutMs: 50 });
    await expect(collect(driver)).rejects.toMatchObject({
      code: "provider_timeout",
      retryable: true,
      message: "The provider took too long to respond.",
    });
  });

  test("the idle timeout covers a stalled stream", async () => {
    const provider = await startProvider(
      () =>
        new Response(
          new ReadableStream<Uint8Array>({
            start(controller) {
              controller.enqueue(
                new TextEncoder().encode(sseEvent("response.output_text.delta", { delta: "hi" })),
              );
            },
          }),
          { headers: { "Content-Type": "text/event-stream" } },
        ),
    );
    const driver = new OpenAIResponsesDriver({ baseUrl: provider.url, idleTimeoutMs: 50 });
    await expect(collect(driver)).rejects.toMatchObject({ code: "provider_timeout" });
  });
});

describe("openai-responses HTTP and SSE errors", () => {
  test("maps HTTP statuses to fixed ProviderErrors without leaking details", async () => {
    const cases: readonly [number, string, boolean][] = [
      [401, "provider_auth", false],
      [403, "provider_auth", false],
      [429, "provider_rate_limited", true],
      [400, "provider_rejected", false],
      [500, "provider_unavailable", true],
    ];
    for (const [status, code, retryable] of cases) {
      const provider = await startProvider(() => new Response("secret upstream body", { status }));
      const driver = new OpenAIResponsesDriver({ baseUrl: provider.url, apiKey: "test-key" });
      const promise = collect(driver);
      await expect(promise).rejects.toMatchObject({ code, retryable, status });
      const error = await promise.catch((e: unknown) => e);
      expect(error).toBeInstanceOf(ProviderError);
      const message = (error as Error).message;
      expect(message).toContain(String(status));
      expect(message).not.toContain("secret upstream body");
      expect(message).not.toContain("test-key");
      expect(message).not.toContain(provider.url);
    }
  });

  test("maps HTTP 400 with a wrong-key body to provider_auth", async () => {
    for (const text of ["Incorrect API key provided.", "a valid api key is required", "API_KEY_INVALID"]) {
      const provider = await startProvider(() => new Response(text, { status: 400 }));
      const driver = new OpenAIResponsesDriver({ baseUrl: provider.url, apiKey: "test-key" });
      const promise = collect(driver);
      await expect(promise).rejects.toMatchObject({
        code: "provider_auth",
        status: 400,
        message: "The provider rejected the credentials (HTTP 400).",
      });
      const error = await promise.catch((e: unknown) => e);
      expect((error as Error).message).not.toContain(text);
      expect((error as Error).message).not.toContain("test-key");
    }
  });

  test("refuses redirects and never follows them", async () => {
    let followed = 0;
    const provider = await startProvider((request) => {
      if (new URL(request.url).pathname === "/elsewhere") {
        followed += 1;
        return new Response("followed");
      }
      return new Response(null, { status: 302, headers: { Location: "/elsewhere" } });
    });
    const driver = new OpenAIResponsesDriver({ baseUrl: provider.url, apiKey: "test-key" });
    const promise = collect(driver);
    await expect(promise).rejects.toMatchObject({ code: "provider_unreachable" });
    const error = await promise.catch((e: unknown) => e);
    expect((error as Error).message).not.toContain("test-key");
    expect(followed).toBe(0);
  });

  test("classifies response.failed and error events without leaking upstream text", async () => {
    const cases: readonly [Record<string, unknown>, string, string][] = [
      [
        { type: "response.failed", response: { error: { message: "upstream secret test-key" } } },
        "provider_protocol",
        "The provider failed to complete the response.",
      ],
      [
        {
          type: "response.failed",
          response: { error: { code: "rate_limit_exceeded", message: "upstream secret test-key" } },
        },
        "provider_rate_limited",
        "The provider rate limit was exceeded.",
      ],
      [
        {
          type: "response.failed",
          response: { error: { code: "invalid_api_key", message: "upstream secret test-key" } },
        },
        "provider_auth",
        "The provider rejected the credentials.",
      ],
      [
        {
          type: "response.failed",
          response: { error: { type: "server_error", message: "upstream secret test-key" } },
        },
        "provider_unavailable",
        "The provider is unavailable.",
      ],
      [
        { type: "error", error: { message: "upstream secret test-key" } },
        "provider_protocol",
        "The provider returned an error.",
      ],
      [
        { type: "error", error: { type: "rate_limit", message: "upstream secret test-key" } },
        "provider_rate_limited",
        "The provider rate limit was exceeded.",
      ],
      [
        { type: "error", error: { code: "authentication_error", message: "upstream secret test-key" } },
        "provider_auth",
        "The provider rejected the credentials.",
      ],
      [
        { type: "error", error: { type: "service_unavailable", message: "upstream secret test-key" } },
        "provider_unavailable",
        "The provider is unavailable.",
      ],
      [
        { type: "error", code: "rate_limit_exceeded", message: "upstream secret test-key" },
        "provider_rate_limited",
        "The provider rate limit was exceeded.",
      ],
      [
        { type: "error", code: "invalid_api_key", message: "upstream secret test-key" },
        "provider_auth",
        "The provider rejected the credentials.",
      ],
      [
        { type: "error", code: "server_error", message: "upstream secret test-key" },
        "provider_unavailable",
        "The provider is unavailable.",
      ],
    ];
    for (const [payload, code, message] of cases) {
      const provider = await startProvider(() =>
        sseResponse([`data: ${JSON.stringify(payload)}\n\n`]),
      );
      const driver = new OpenAIResponsesDriver({ baseUrl: provider.url, apiKey: "test-key" });
      const promise = collect(driver);
      await expect(promise).rejects.toMatchObject({ code, message });
      const error = await promise.catch((e: unknown) => e);
      expect(error).toBeInstanceOf(ProviderError);
      const thrown = (error as Error).message;
      expect(thrown).not.toContain("upstream secret");
      expect(thrown).not.toContain("test-key");
      expect(thrown).not.toContain(provider.url);
    }
  });

  test("malformed or non-object JSON is a protocol error", async () => {
    for (const data of ["data: {not json}\n\n", "data: [1,2]\n\n", "data: \"text\"\n\n"]) {
      const provider = await startProvider(() => sseResponse([data]));
      const driver = new OpenAIResponsesDriver({ baseUrl: provider.url });
      await expect(collect(driver)).rejects.toMatchObject({ code: "provider_protocol" });
    }
  });

  test("a truncated stream and an incomplete tool call are protocol errors", async () => {
    const truncated = await startProvider(() =>
      sseResponse([sseEvent("response.output_text.delta", { delta: "hi" })]),
    );
    await expect(
      collect(new OpenAIResponsesDriver({ baseUrl: truncated.url })),
    ).rejects.toMatchObject({
      code: "provider_protocol",
      message: "The provider stream ended before it finished.",
    });

    const incompleteCall = await startProvider(() =>
      sseResponse([
        sseEvent("response.function_call_arguments.delta", {
          item_id: "fc_1",
          output_index: 0,
          delta: "{\"text\":\"hi\"}",
        }),
        sseEvent("response.completed", { response: { status: "completed" } }),
      ]),
    );
    await expect(
      collect(new OpenAIResponsesDriver({ baseUrl: incompleteCall.url })),
    ).rejects.toMatchObject({
      code: "provider_protocol",
      message: "The provider sent an incomplete tool call.",
    });
  });
});

describe("openai-responses config, registry, models and setup API", () => {
  test("loadConfig accepts openai-responses providers with defaults and validation", () => {
    const loadFile = (value: unknown, env: Record<string, string> = {}) =>
      loadConfig({ TAPS_PROVIDERS_FILE: "/placeholder/providers.json", ...env }, () => JSON.stringify(value));

    const defaults = loadFile({ providers: [{ id: "oai", kind: "openai-responses" }] });
    expect(defaults.providers).toEqual([
      {
        kind: "openai-responses",
        id: "oai",
        name: "oai",
        baseUrl: "https://api.openai.com/v1",
      },
    ]);

    const custom = loadFile(
      {
        providers: [
          {
            id: "custom",
            kind: "openai-responses",
            name: "  Custom  ",
            baseUrl: " https://example.test/v1 ",
            apiKeyEnv: "TEST_OAI_KEY",
            reasoningEffort: "low",
          },
        ],
      },
      { TEST_OAI_KEY: " key-value " },
    );
    expect(custom.providers).toEqual([
      {
        kind: "openai-responses",
        id: "custom",
        name: "Custom",
        baseUrl: "https://example.test/v1",
        apiKey: "key-value",
        reasoningEffort: "low",
      },
    ]);

    const badEffort = expectConfigError(() =>
      loadFile({ providers: [{ id: "oai", kind: "openai-responses", reasoningEffort: "extreme" }] }),
    );
    expect(badEffort.message).toBe(
      "providers[0].reasoningEffort must be minimal, low, medium or high.",
    );

    const literalKey = expectConfigError(() =>
      loadFile({ providers: [{ id: "oai", kind: "openai-responses", apiKey: "test-key" }] }),
    );
    expect(literalKey.message).toContain("apiKey");

    const badUrl = expectConfigError(() =>
      loadFile({ providers: [{ id: "oai", kind: "openai-responses", baseUrl: "ftp://example.test" }] }),
    );
    expect(badUrl.message).toContain("providers[0].baseUrl");
  });

  test("createProviderDriver and ProviderRegistry describe openai-responses drivers", () => {
    const driver = createProviderDriver({
      kind: "openai-responses",
      id: "oai",
      name: "OpenAI",
      baseUrl: "https://api.openai.com/v1",
      reasoningEffort: "medium",
    });
    expect(driver.describe()).toEqual({
      name: "OpenAI",
      kind: "openai-responses",
      available: true,
      capabilities: { toolCalls: "native", streaming: true },
    });
    const registry = new ProviderRegistry([driver]);
    expect(registry.describe()).toEqual([
      {
        id: "oai",
        name: "OpenAI",
        kind: "openai-responses",
        available: true,
        capabilities: { toolCalls: "native", streaming: true },
      },
    ]);
  });

  test("openai preset models suggest gpt-5, gpt-4.1 and gpt-4o in order", async () => {
    const suggest = async (ids: readonly string[]): Promise<string | null> => {
      const provider = await startProvider(() =>
        Response.json({ data: ids.map((id) => ({ id })) }),
      );
      const driver = new OpenAIResponsesDriver({
        baseUrl: provider.url,
        apiKey: "test-key",
        preset: "openai",
      });
      const list = await driver.fetchModels(new AbortController().signal);
      expect(provider.requests[0]?.path).toBe("/models");
      expect(provider.requests[0]?.headers.get("authorization")).toBe("Bearer test-key");
      expect(list.keyVerified).toBe(true);
      return list.suggestedModel;
    };

    expect(await suggest(["gpt-4o", "gpt-4.1", "gpt-5"])).toBe("gpt-5");
    expect(await suggest(["gpt-4o", "gpt-4.1"])).toBe("gpt-4.1");
    expect(await suggest(["gpt-4o"])).toBe("gpt-4o");
    expect(await suggest(["o3"])).toBe("o3");
    expect(await suggest(["gpt-5-mini"])).toBeNull();
  });

  test("POST /v1/providers/test lists models and runs a live streaming check", async () => {
    const upstream = await startProvider((request) => {
      const url = new URL(request.url);
      if (request.method === "GET" && url.pathname === "/v1/models") {
        return Response.json({ data: [{ id: "gpt-5" }, { id: "gpt-4o" }] });
      }
      if (request.method === "POST" && url.pathname === "/v1/responses") {
        return sseResponse([
          sseEvent("response.output_text.delta", { delta: "OK" }),
          sseEvent("response.completed", { response: { status: "completed" } }),
        ]);
      }
      return Response.json({ error: "unexpected" }, { status: 500 });
    });
    const h = await startHarness();
    const baseUrl = `${upstream.url}/v1`;

    const listResponse = await postJson(h.base, "/v1/providers/test", {
      kind: "openai-responses",
      baseUrl,
      apiKey: "test-key",
    });
    expect(listResponse.status).toBe(200);
    const listText = await listResponse.text();
    expect(listText).not.toContain("test-key");
    expect(JSON.parse(listText)).toEqual({
      ok: true,
      keyVerified: false,
      reply: "not_tested",
      models: [
        { id: "gpt-5", name: "gpt-5" },
        { id: "gpt-4o", name: "gpt-4o" },
      ],
      suggestedModel: null,
      modelsTruncated: false,
    });
    expect(upstream.requests[0]?.path).toBe("/v1/models");
    expect(upstream.requests[0]?.headers.get("authorization")).toBe("Bearer test-key");

    const replyResponse = await postJson(h.base, "/v1/providers/test", {
      kind: "openai-responses",
      baseUrl,
      apiKey: "test-key",
      model: "gpt-5",
    });
    expect(replyResponse.status).toBe(200);
    const replyText = await replyResponse.text();
    expect(replyText).not.toContain("test-key");
    expect(JSON.parse(replyText)).toEqual({
      ok: true,
      keyVerified: true,
      reply: "received",
      models: [],
      suggestedModel: null,
      modelsTruncated: false,
    });
    const responsesRequest = upstream.requests.find((request) => request.path === "/v1/responses");
    expect(responsesRequest?.headers.get("authorization")).toBe("Bearer test-key");
    const body = responsesRequest?.body as {
      model: string;
      stream: boolean;
      instructions?: string;
      input: unknown[];
      tools: Array<{ type: string; name: string; description: string; parameters: unknown; strict?: boolean }>;
    };
    expect(body.model).toBe("gpt-5");
    expect(body.stream).toBe(true);
    expect(body.instructions).toBeUndefined();
    expect(body.input).toEqual([{ type: "message", role: "user", content: "Reply with the single word OK." }]);
    expect(body.tools).toHaveLength(1);
    expect(body.tools[0]?.type).toBe("function");
    expect(body.tools[0]?.name).toBe("send_message");
    expect(body.tools[0]?.description).toContain("Send a message to the user");
    expect(body.tools[0]?.parameters).toMatchObject({ type: "object", required: ["text"] });
    expect(body.tools[0]?.strict).toBe(false);
    expect("function" in (body.tools[0] ?? {})).toBe(false);
  });

  test("configured openai-responses providers can be tested through providerId", async () => {
    const upstream = await startProvider((request) => {
      const url = new URL(request.url);
      if (request.method === "GET" && url.pathname === "/v1/models") {
        return Response.json({ data: [{ id: "gpt-5" }] });
      }
      return Response.json({ error: "unexpected" }, { status: 500 });
    });
    const driver = new OpenAIResponsesDriver({
      id: "cfg",
      name: "Config OpenAI",
      baseUrl: `${upstream.url}/v1`,
      apiKey: "test-key",
    });
    const h = await startHarness([driver]);
    const response = await postJson(h.base, "/v1/providers/test", { providerId: "cfg" });
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({
      ok: true,
      reply: "not_tested",
      models: [{ id: "gpt-5", name: "gpt-5" }],
    });
    expect(upstream.requests[0]?.path).toBe("/v1/models");
    expect(upstream.requests[0]?.headers.get("authorization")).toBe("Bearer test-key");
  });
});
