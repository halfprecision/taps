import { afterAll, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import { ChatCompletionsDriver } from "../src/providers/chat-completions.ts";
import { ProviderError, type ProviderEvent, type ProviderRequest } from "../src/providers/types.ts";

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
      requests.push({ method: request.method, path: new URL(request.url).pathname, headers: request.headers, body });
      return handler(request, srv);
    },
  });
  const entry: ProviderServer = { server, url: `http://127.0.0.1:${server.port}`, requests };
  servers.push(entry);
  return entry;
}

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

function chunk(delta: Record<string, unknown>, finishReason: string | null = null): string {
  return `data: ${JSON.stringify({ choices: [{ delta, finish_reason: finishReason }] })}\n\n`;
}

const REQUEST: ProviderRequest = {
  model: "test-model",
  system: "You are test.",
  messages: [
    { role: "user", text: "hi" },
    { role: "assistant", text: "", toolCalls: [{ id: "c1", name: "send_message", arguments: "{\"text\":\"yo\"}" }] },
    { role: "tool", callId: "c1", output: "sent" },
  ],
  tools: [{ name: "send_message", description: "Send.", parameters: { type: "object" } }],
};

async function collect(
  driver: ChatCompletionsDriver,
  request: ProviderRequest = REQUEST,
  signal: AbortSignal = new AbortController().signal,
): Promise<ProviderEvent[]> {
  const events: ProviderEvent[] = [];
  for await (const event of driver.stream(request, signal)) {
    events.push(event);
  }
  return events;
}

describe("chat-completions driver", () => {
  test("sends the right request shape and headers", async () => {
    const provider = await startProvider(() => sseResponse([chunk({}, "stop"), "data: [DONE]\n\n"]));
    const driver = new ChatCompletionsDriver({ baseUrl: `${provider.url}/v1/`, apiKey: "key-123" });
    await collect(driver);

    expect(provider.requests).toHaveLength(1);
    const sent = provider.requests[0];
    expect(sent?.method).toBe("POST");
    expect(sent?.path).toBe("/v1/chat/completions");
    expect(sent?.headers.get("authorization")).toBe("Bearer key-123");
    expect(sent?.headers.get("content-type")).toContain("application/json");
    expect(sent?.body).toEqual({
      model: "test-model",
      stream: true,
      messages: [
        { role: "system", content: "You are test." },
        { role: "user", content: "hi" },
        {
          role: "assistant",
          content: null,
          tool_calls: [{ id: "c1", type: "function", function: { name: "send_message", arguments: "{\"text\":\"yo\"}" } }],
        },
        { role: "tool", tool_call_id: "c1", content: "sent" },
      ],
      tools: [{ type: "function", function: { name: "send_message", description: "Send.", parameters: { type: "object" } } }],
    });
  });

  test("omits the key, system and tools when unset or empty", async () => {
    const provider = await startProvider(() => sseResponse([chunk({}, "stop")]));
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    await collect(driver, { model: "m", system: "", messages: [{ role: "user", text: "hi" }], tools: [] });
    const sent = provider.requests[0];
    expect(sent?.headers.get("authorization")).toBeNull();
    expect(sent?.body).toEqual({ model: "m", stream: true, messages: [{ role: "user", content: "hi" }] });
  });

  test("streams text deltas and a stop finish", async () => {
    const provider = await startProvider(() =>
      sseResponse([chunk({ content: "hel" }), chunk({ content: "lo" }), chunk({}, "stop"), "data: [DONE]\n\n"]),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    expect(await collect(driver)).toEqual([
      { type: "text_delta", text: "hel" },
      { type: "text_delta", text: "lo" },
      { type: "finish", reason: "stop" },
    ]);
  });

  test("assembles tool call fragments keyed by index", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        chunk({ tool_calls: [{ index: 0, id: "call_1", function: { name: "send_message", arguments: "{\"te" } }] }),
        chunk({ tool_calls: [{ index: 0, function: { arguments: "xt\":\"hi\"}" } }] }),
        chunk({ tool_calls: [{ index: 1, id: "call_2", function: { name: "other", arguments: "{}" } }] }),
        chunk({}, "tool_calls"),
      ]),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    expect(await collect(driver)).toEqual([
      { type: "tool_call_start", index: 0, id: "call_1", name: "send_message" },
      { type: "tool_call_delta", index: 0, argumentsDelta: "{\"te" },
      { type: "tool_call_delta", index: 0, argumentsDelta: "xt\":\"hi\"}" },
      { type: "tool_call_start", index: 1, id: "call_2", name: "other" },
      { type: "tool_call_delta", index: 1, argumentsDelta: "{}" },
      { type: "tool_call_end", index: 0 },
      { type: "tool_call_end", index: 1 },
      { type: "finish", reason: "tool_calls" },
    ]);
  });

  test("buffers argument fragments until the name is known", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        chunk({ tool_calls: [{ index: 0, function: { arguments: "{\"a\":" } }] }),
        chunk({ tool_calls: [{ index: 0, id: "x", function: { name: "send_message", arguments: "1}" } }] }),
        chunk({}, "tool_calls"),
      ]),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    expect(await collect(driver)).toEqual([
      { type: "tool_call_start", index: 0, id: "x", name: "send_message" },
      { type: "tool_call_delta", index: 0, argumentsDelta: "{\"a\":1}" },
      { type: "tool_call_end", index: 0 },
      { type: "finish", reason: "tool_calls" },
    ]);
  });

  test("a missing id becomes call_<index> and a missing index becomes 0", async () => {
    const provider = await startProvider(() =>
      sseResponse([chunk({ tool_calls: [{ function: { name: "send_message", arguments: "{}" } }] }), chunk({}, "tool_calls")]),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    const events = await collect(driver);
    expect(events[0]).toEqual({ type: "tool_call_start", index: 0, id: "call_0", name: "send_message" });
  });

  test("handles split UTF-8, CRLF, comments and multiple data lines", async () => {
    const encoder = new TextEncoder();
    const payload = `${chunk({ content: "ab😀cd" })}${chunk({}, "stop")}`;
    const bytes = encoder.encode(payload);
    // Split inside the four-byte emoji and use CRLF line endings with a comment.
    const crlf = payload.replaceAll("\n", "\r\n");
    const crlfBytes = encoder.encode(`: keep-alive\r\n${crlf}`);
    const splitAt = bytes.length - 10;
    const provider = await startProvider(
      () =>
        new Response(
          new ReadableStream<Uint8Array>({
            start(controller) {
              controller.enqueue(crlfBytes.slice(0, 20));
              controller.enqueue(crlfBytes.slice(20, splitAt + 15));
              controller.enqueue(crlfBytes.slice(splitAt + 15));
              controller.close();
            },
          }),
          { headers: { "Content-Type": "text/event-stream" } },
        ),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    expect(await collect(driver)).toEqual([
      { type: "text_delta", text: "ab😀cd" },
      { type: "finish", reason: "stop" },
    ]);
  });

  test("joins multiple data lines of one event", async () => {
    const provider = await startProvider(() =>
      sseResponse(["data: {\"choices\":\ndata: [{\"delta\": {\"content\": \"hi\"}, \"finish_reason\": \"stop\"}]}\n\n"]),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    expect(await collect(driver)).toEqual([
      { type: "text_delta", text: "hi" },
      { type: "finish", reason: "stop" },
    ]);
  });

  test("ignores chunks with empty choices and unknown fields", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        `data: ${JSON.stringify({ id: "x", choices: [], usage: { tokens: 1 } })}\n\n`,
        chunk({ content: "hi" }, "stop"),
      ]),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    expect(await collect(driver)).toEqual([
      { type: "text_delta", text: "hi" },
      { type: "finish", reason: "stop" },
    ]);
  });

  test("[DONE] without finish_reason ends with tool_calls when there were calls", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        chunk({ tool_calls: [{ index: 0, id: "c", function: { name: "send_message", arguments: "{}" } }] }),
        "data: [DONE]\n\n",
      ]),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    const events = await collect(driver);
    expect(events[events.length - 1]).toEqual({ type: "finish", reason: "tool_calls" });
    expect(events.filter((e) => e.type === "tool_call_end")).toHaveLength(1);
  });

  test("[DONE] without calls ends with stop", async () => {
    const provider = await startProvider(() => sseResponse(["data: [DONE]\n\n"]));
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    expect(await collect(driver)).toEqual([{ type: "finish", reason: "stop" }]);
  });

  test("maps every error status to a ProviderError", async () => {
    const cases: readonly [number, string, boolean][] = [
      [401, "provider_auth", false],
      [403, "provider_auth", false],
      [429, "provider_rate_limited", true],
      [400, "provider_rejected", false],
      [404, "provider_rejected", false],
      [500, "provider_unavailable", true],
      [503, "provider_unavailable", true],
    ];
    for (const [status, code, retryable] of cases) {
      const provider = await startProvider(() => new Response("secret upstream body", { status }));
      const driver = new ChatCompletionsDriver({ baseUrl: provider.url, apiKey: "secret-key-123" });
      const promise = collect(driver);
      await expect(promise).rejects.toMatchObject({ code, retryable });
      const error = await promise.catch((e: unknown) => e);
      expect(error).toBeInstanceOf(ProviderError);
      const message = (error as Error).message;
      expect(message).toContain(String(status));
      expect(message).not.toContain("secret upstream body");
      expect(message).not.toContain("secret-key-123");
      expect(message).not.toContain(provider.url);
    }
  });

  test("malformed JSON in a chunk is a protocol error", async () => {
    const provider = await startProvider(() => sseResponse(["data: {not json}\n\n"]));
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    await expect(collect(driver)).rejects.toMatchObject({ code: "provider_protocol" });
  });

  test("an error object in a chunk is a protocol error", async () => {
    const provider = await startProvider(() =>
      sseResponse([`data: ${JSON.stringify({ error: { message: "upstream secret" } })}\n\n`]),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    const promise = collect(driver);
    await expect(promise).rejects.toMatchObject({ code: "provider_protocol" });
    const error = await promise.catch((e: unknown) => e);
    expect((error as Error).message).not.toContain("upstream secret");
  });

  test("a truncated stream is a protocol error", async () => {
    const provider = await startProvider(() => sseResponse([chunk({ content: "hi" })]));
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    await expect(collect(driver)).rejects.toMatchObject({ code: "provider_protocol" });
  });

  test("an incomplete tool call at finish is a protocol error", async () => {
    const provider = await startProvider(() =>
      sseResponse([chunk({ tool_calls: [{ index: 0, id: "c", function: { arguments: "{}" } }] }), chunk({}, "tool_calls")]),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    await expect(collect(driver)).rejects.toMatchObject({ code: "provider_protocol" });
  });

  test("the idle timeout aborts a silent provider", async () => {
    const provider = await startProvider(async () => {
      await new Promise(() => {});
      return new Response("never");
    });
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url, idleTimeoutMs: 50 });
    await expect(collect(driver)).rejects.toMatchObject({ code: "provider_timeout", retryable: true });
  });

  test("the idle timeout covers a stalled stream", async () => {
    const provider = await startProvider(
      () =>
        new Response(
          new ReadableStream<Uint8Array>({
            start(controller) {
              controller.enqueue(new TextEncoder().encode(chunk({ content: "hi" })));
              // Never sends the finish and never closes.
            },
          }),
          { headers: { "Content-Type": "text/event-stream" } },
        ),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url, idleTimeoutMs: 50 });
    await expect(collect(driver)).rejects.toMatchObject({ code: "provider_timeout" });
  });

  test("aborting the caller signal reaches the server and throws the abort reason", async () => {
    let serverSawAbort = false;
    const provider = await startProvider((request) => {
      request.signal.addEventListener("abort", () => {
        serverSawAbort = true;
      });
      return new Response(
        new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(new TextEncoder().encode(chunk({ content: "hi" })));
          },
        }),
        { headers: { "Content-Type": "text/event-stream" } },
      );
    });
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url, idleTimeoutMs: 5_000 });
    const controller = new AbortController();
    const iterate = async (): Promise<unknown> => {
      const events: ProviderEvent[] = [];
      for await (const event of driver.stream(REQUEST, controller.signal)) {
        events.push(event);
      }
      return events;
    };
    const promise = iterate();
    await new Promise((resolve) => setTimeout(resolve, 20));
    controller.abort();
    const result = await promise.catch((e: unknown) => e);
    expect(result).not.toBeInstanceOf(ProviderError);
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(serverSawAbort).toBe(true);
  });

  test("redirects are refused and never followed", async () => {
    let followed = 0;
    const provider = await startProvider((request) => {
      if (new URL(request.url).pathname === "/elsewhere") {
        followed += 1;
        return new Response("followed");
      }
      return new Response(null, { status: 302, headers: { Location: "/elsewhere" } });
    });
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url, apiKey: "secret-key-123" });
    const promise = collect(driver);
    await expect(promise).rejects.toBeInstanceOf(ProviderError);
    const error = await promise.catch((e: unknown) => e);
    expect((error as Error).message).not.toContain("secret-key-123");
    expect(followed).toBe(0);
  });

  test("a duplicate provider id is refused by the registry", async () => {
    const { ProviderRegistry } = await import("../src/providers/registry.ts");
    const driver = new ChatCompletionsDriver({ baseUrl: "http://127.0.0.1:1" });
    expect(() => new ProviderRegistry([driver, driver])).toThrow(/Duplicate/);
  });
});

describe("chat-completions preset, extra data and wrong-key handling", () => {
  test("derives the preset from the base URL and lets an explicit option override it", () => {
    expect(new ChatCompletionsDriver({ baseUrl: "https://api.deepseek.com/v1" }).preset).toBe("deepseek");
    expect(new ChatCompletionsDriver({ baseUrl: "https://api.anthropic.com/v1" }).preset).toBe("anthropic");
    expect(new ChatCompletionsDriver({ baseUrl: "https://api.deepseek.com.evil.test/v1" }).preset).toBeNull();
    expect(new ChatCompletionsDriver({ baseUrl: "http://api.deepseek.com/v1" }).preset).toBeNull();
    expect(new ChatCompletionsDriver({ baseUrl: "https://api.deepseek.com/v1", preset: null }).preset).toBeNull();
    expect(new ChatCompletionsDriver({ baseUrl: "http://127.0.0.1:1", preset: "custom" }).preset).toBe("custom");
  });

  test("sends thinking disabled only for deepseek", async () => {
    const deepseekProvider = await startProvider(() => sseResponse([chunk({}, "stop"), "data: [DONE]\n\n"]));
    const deepseek = new ChatCompletionsDriver({ baseUrl: deepseekProvider.url, preset: "deepseek" });
    await collect(deepseek);
    expect(deepseekProvider.requests[0]?.body).toMatchObject({ thinking: { type: "disabled" } });

    for (const preset of ["anthropic", null, "custom"]) {
      const provider = await startProvider(() => sseResponse([chunk({}, "stop"), "data: [DONE]\n\n"]));
      const driver = new ChatCompletionsDriver({ baseUrl: provider.url, preset });
      await collect(driver);
      const body = provider.requests[0]?.body as Record<string, unknown>;
      expect("thinking" in body).toBe(false);
    }
  });

  test("collects extra_content split before, with and after the name and merges later keys", async () => {
    const provider = await startProvider(() =>
      sseResponse([
        chunk({ tool_calls: [{ index: 0, extra_content: { a: 1, b: "first" } }] }),
        chunk({ tool_calls: [{ index: 0, id: "c1", function: { name: "send_message" } }] }),
        chunk({ tool_calls: [{ index: 0, extra_content: { b: "second", c: [1, 2] } }] }),
        chunk({ tool_calls: [{ index: 0, function: { arguments: "{\"text\":\"hi\"}" } }] }),
        chunk({
          tool_calls: [{ index: 1, id: "c2", extra_content: { x: { y: 1 } }, function: { name: "other", arguments: "{}" } }],
        }),
        chunk({}, "tool_calls"),
      ]),
    );
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    const events = await collect(driver);
    const ends = events.filter((event) => event.type === "tool_call_end");
    expect(ends).toEqual([
      { type: "tool_call_end", index: 0, extra: { a: 1, b: "second", c: [1, 2] } },
      { type: "tool_call_end", index: 1, extra: { x: { y: 1 } } },
    ]);
    expect(events[0]).toEqual({ type: "tool_call_start", index: 0, id: "c1", name: "send_message" });
  });

  test("null or missing extra_content keeps the exact tool_call_end shape; wrong shapes and oversize are protocol errors", async () => {
    const clean = await startProvider(() =>
      sseResponse([
        chunk({
          tool_calls: [
            {
              index: 0,
              id: "c1",
              extra_content: null,
              function: { name: "send_message", arguments: "{}" },
            },
          ],
        }),
        chunk({}, "tool_calls"),
      ]),
    );
    const events = await collect(new ChatCompletionsDriver({ baseUrl: clean.url }));
    const end = events.find((event) => event.type === "tool_call_end");
    expect(end).toEqual({ type: "tool_call_end", index: 0 });
    expect(Object.prototype.hasOwnProperty.call(end ?? {}, "extra")).toBe(false);

    for (const bad of ["text", [], 42, true]) {
      const provider = await startProvider(() =>
        sseResponse([
          chunk({ tool_calls: [{ index: 0, id: "c", extra_content: bad, function: { name: "x", arguments: "{}" } }] }),
          chunk({}, "tool_calls"),
        ]),
      );
      await expect(collect(new ChatCompletionsDriver({ baseUrl: provider.url }))).rejects.toMatchObject({
        code: "provider_protocol",
      });
    }
    const huge = await startProvider(() =>
      sseResponse([
        chunk({
          tool_calls: [
            {
              index: 0,
              id: "c",
              extra_content: { data: "x".repeat(1024 * 1024) },
              function: { name: "x", arguments: "{}" },
            },
          ],
        }),
        chunk({}, "tool_calls"),
      ]),
    );
    await expect(collect(new ChatCompletionsDriver({ baseUrl: huge.url }))).rejects.toMatchObject({
      code: "provider_protocol",
    });
  });

  test("writes extra_content back on the matching assistant tool call only", async () => {
    const provider = await startProvider(() => sseResponse([chunk({}, "stop")]));
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
    const extra = { google: { thought_signature: "sig-123" } };
    await collect(driver, {
      model: "m",
      system: "",
      tools: [],
      messages: [
        { role: "user", text: "hi" },
        {
          role: "assistant",
          text: "",
          toolCalls: [
            { id: "c1", name: "send_message", arguments: "{\"text\":\"a\"}", extra },
            { id: "c2", name: "send_message", arguments: "{\"text\":\"b\"}" },
          ],
        },
        { role: "tool", callId: "c1", output: "sent" },
        { role: "tool", callId: "c2", output: "sent" },
      ],
    });
    const body = provider.requests[0]?.body as {
      messages: Array<{ role: string; tool_calls?: Array<Record<string, unknown>> }>;
    };
    const assistant = body.messages.find((message) => message.role === "assistant");
    expect(assistant?.tool_calls?.[0]?.["extra_content"]).toEqual(extra);
    expect(assistant?.tool_calls?.[1] && "extra_content" in assistant.tool_calls[1]!).toBe(false);
  });

  test("an HTTP 400 with a wrong-key body is provider_auth and keeps upstream text out", async () => {
    const key = "sk-" + "test-".repeat(4) + "9f2a";
    for (const text of [
      "Incorrect API key provided.",
      '[{"error":{"message":"Please pass a valid API key"}}]',
      "API_KEY_INVALID",
      "api key not valid",
    ]) {
      const provider = await startProvider(() => new Response(text, { status: 400 }));
      const driver = new ChatCompletionsDriver({ baseUrl: provider.url, apiKey: key });
      const promise = collect(driver);
      await expect(promise).rejects.toMatchObject({
        code: "provider_auth",
        status: 400,
        message: "The provider rejected the credentials (HTTP 400).",
      });
      const error = await promise.catch((e: unknown) => e);
      expect((error as Error).message).not.toContain(text);
      expect((error as Error).message).not.toContain(key);
      expect((error as Error).message).not.toContain(provider.url);
    }

    for (const text of ["a different bad request", "a different bad request ".repeat(3000)]) {
      const provider = await startProvider(() => new Response(text, { status: 400 }));
      await expect(
        collect(new ChatCompletionsDriver({ baseUrl: provider.url, apiKey: key })),
      ).rejects.toMatchObject({
        code: "provider_rejected",
        status: 400,
        message: "The provider rejected the request (HTTP 400).",
      });
    }

    const prefixMatch = await startProvider(
      () => new Response(`Incorrect API key provided.${"x".repeat(70 * 1024)}`, { status: 400 }),
    );
    await expect(
      collect(new ChatCompletionsDriver({ baseUrl: prefixMatch.url, apiKey: key })),
    ).rejects.toMatchObject({ code: "provider_auth", status: 400, message: "The provider rejected the credentials (HTTP 400)." });

    const plain = new ProviderError("provider_timeout", "later");
    expect(plain.status).toBeUndefined();
    expect(new ProviderError("provider_auth", "later", 401).status).toBe(401);
  });

  test("the driver can fetch its own model list", async () => {
    const key = "sk-" + "test-".repeat(4) + "9f2a";
    let seenPath = "";
    let seenAuth = "";
    const provider = await startProvider((request) => {
      seenPath = new URL(request.url).pathname;
      seenAuth = request.headers.get("authorization") ?? "";
      return Response.json({ data: [{ id: "only-model", name: "Only" }] });
    });
    const driver = new ChatCompletionsDriver({ baseUrl: `${provider.url}/v1/`, apiKey: key });
    const list = await driver.fetchModels(new AbortController().signal);
    expect(seenPath).toBe("/v1/models");
    expect(seenAuth).toBe(`Bearer ${key}`);
    expect(list.models).toEqual([{ id: "only-model", name: "Only" }]);
    expect(list.suggestedModel).toBe("only-model");
  });
});

describe("chat-completions user parts", () => {
  test("sends parts as a content array with text and image data URIs", async () => {
    const provider = await startProvider(() => sseResponse([chunk({}, "stop"), "data: [DONE]\n\n"]));
    const driver = new ChatCompletionsDriver({ baseUrl: provider.url });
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
      messages: [
        {
          role: "user",
          content: [
            { type: "text", text: "see" },
            { type: "image_url", image_url: { url: "data:image/png;base64,aGVsbG8=" } },
          ],
        },
        { role: "user", content: "plain" },
      ],
    });
  });
});
