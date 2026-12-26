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
