import { afterAll, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import { fetchModels } from "../src/providers/models.ts";
import { ProviderError } from "../src/providers/types.ts";

interface Captured {
  readonly method: string;
  readonly path: string;
  readonly search: string;
  readonly headers: Headers;
}

interface TestServer {
  readonly url: string;
  readonly requests: Captured[];
}

type Handler = (request: Request) => Response | Promise<Response>;

const servers: Array<{ server: Server<undefined>; captures: Captured[] }> = [];

async function startServer(handler: Handler): Promise<TestServer> {
  const requests: Captured[] = [];
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request) {
      const url = new URL(request.url);
      requests.push({ method: request.method, path: url.pathname, search: url.search, headers: request.headers });
      return handler(request);
    },
  });
  servers.push({ server, captures: requests });
  return { url: `http://127.0.0.1:${server.port}`, requests };
}

afterAll(async () => {
  for (const { server } of servers.splice(0)) await server.stop(true);
});

function json(value: unknown, status = 200): Response {
  return new Response(JSON.stringify(value), { status, headers: { "Content-Type": "application/json" } });
}

function fakeKey(): string {
  return "sk-" + "test-".repeat(4) + "9f2a";
}

describe("provider model lists", () => {
  test("sends Bearer auth and anthropic headers with the right paths", async () => {
    const provider = await startServer(() =>
      json({ data: [{ id: "claude-sonnet-4-5", display_name: "Claude Sonnet 4.5" }] }),
    );
    const key = fakeKey();
    const anthropic = await fetchModels(
      { baseUrl: `${provider.url}/v1/`, apiKey: key, preset: "anthropic" },
      new AbortController().signal,
    );
    expect(anthropic).toEqual({
      models: [{ id: "claude-sonnet-4-5", name: "Claude Sonnet 4.5" }],
      truncated: false,
      suggestedModel: "claude-sonnet-4-5",
      keyVerified: true,
    });
    expect(provider.requests[0]?.path).toBe("/v1/models");
    expect(provider.requests[0]?.search).toBe("?limit=1000");
    expect(provider.requests[0]?.headers.get("x-api-key")).toBe(key);
    expect(provider.requests[0]?.headers.get("anthropic-version")).toBe("2023-06-01");
    expect(provider.requests[0]?.headers.get("authorization")).toBeNull();

    const other = await startServer(() => json({ data: [{ id: "deepseek-flash" }] }));
    const deepseek = await fetchModels(
      { baseUrl: `${other.url}/v1`, apiKey: key, preset: "deepseek" },
      new AbortController().signal,
    );
    expect(deepseek.models).toEqual([{ id: "deepseek-flash", name: "deepseek-flash" }]);
    expect(deepseek.suggestedModel).toBe("deepseek-flash");
    expect(deepseek.keyVerified).toBe(true);
    expect(other.requests[0]?.path).toBe("/v1/models");
    expect(other.requests[0]?.search).toBe("");
    expect(other.requests[0]?.headers.get("authorization")).toBe(`Bearer ${key}`);

    const noKey = await startServer(() => json({ data: [] }));
    const noKeyResult = await fetchModels({ baseUrl: noKey.url, preset: "ollama" }, new AbortController().signal);
    expect(noKeyResult.keyVerified).toBe(false);
    expect(noKey.requests[0]?.headers.get("authorization")).toBeNull();
  });

  test("openrouter checks /key before /models and stops on a refused key", async () => {
    const refused = await startServer((request) =>
      new URL(request.url).pathname === "/key" ? json({ error: "nope" }, 401) : json({ data: [{ id: "x" }] }),
    );
    const key = fakeKey();
    const promise = fetchModels(
      { baseUrl: refused.url, apiKey: key, preset: "openrouter" },
      new AbortController().signal,
    );
    await expect(promise).rejects.toMatchObject({ code: "provider_auth", status: 401 });
    const error = await promise.catch((e: unknown) => e);
    expect((error as Error).message).not.toContain(key);
    expect(refused.requests.map((request) => request.path)).toEqual(["/key"]);

    await expect(
      fetchModels({ baseUrl: refused.url, preset: "openrouter" }, new AbortController().signal),
    ).rejects.toMatchObject({ code: "provider_auth", status: 401 });
    expect(refused.requests.map((request) => request.path)).toEqual(["/key", "/key"]);

    const ok = await startServer(() => json({ data: [{ id: "anthropic/claude-sonnet-4.5", supported_parameters: ["tools"], architecture: { output_modalities: ["text"] } }] }));
    const result = await fetchModels({ baseUrl: ok.url, apiKey: key, preset: "openrouter" }, new AbortController().signal);
    expect(ok.requests.map((request) => request.path)).toEqual(["/key", "/models"]);
    expect(ok.requests[0]?.headers.get("authorization")).toBe(`Bearer ${key}`);
    expect(result.keyVerified).toBe(true);
    expect(result.suggestedModel).toBe("anthropic/claude-sonnet-4.5");
  });

  test("maps errors like the driver, including wrong keys on HTTP 400", async () => {
    const cases: Array<[number, string, string, boolean]> = [
      [401, "provider_auth", "The provider rejected the credentials (HTTP 401).", false],
      [403, "provider_auth", "The provider rejected the credentials (HTTP 403).", false],
      [429, "provider_rate_limited", "The provider rate limit was exceeded (HTTP 429).", true],
      [500, "provider_unavailable", "The provider is unavailable (HTTP 500).", true],
      [400, "provider_rejected", "The provider rejected the request (HTTP 400).", false],
    ];
    for (const [status, code, message, retryable] of cases) {
      const provider = await startServer(() => new Response("secret upstream text", { status }));
      const result = fetchModels({ baseUrl: provider.url, preset: "openai" }, new AbortController().signal);
      await expect(result).rejects.toMatchObject({ code, message, retryable, status });
      const error = await result.catch((e: unknown) => e);
      expect((error as Error).message).not.toContain("secret upstream text");
    }
    for (const text of [
      'Incorrect API key provided.',
      '[{"error":{"message":"Please pass a valid API key"}}]',
      '{"error":"API_KEY_INVALID"}',
    ]) {
      const provider = await startServer(() => new Response(text, { status: 400 }));
      const promise = fetchModels({ baseUrl: provider.url, preset: "openai" }, new AbortController().signal);
      await expect(promise).rejects.toMatchObject({
        code: "provider_auth",
        message: "The provider rejected the credentials (HTTP 400).",
        status: 400,
      });
      const error = await promise.catch((e: unknown) => e);
      expect((error as Error).message).not.toContain(text);
    }
  });

  test("custom endpoints get an empty list for missing-list answers while known presets are errors", async () => {
    for (const status of [404, 405, 501]) {
      const provider = await startServer(() => new Response("absent", { status }));
      const custom = await fetchModels({ baseUrl: provider.url, preset: null }, new AbortController().signal);
      expect(custom).toEqual({ models: [], truncated: false, suggestedModel: null, keyVerified: false });
      const known = fetchModels({ baseUrl: provider.url, preset: "openai" }, new AbortController().signal);
      await expect(known).rejects.toBeInstanceOf(ProviderError);
    }
    const badBody = await startServer(() => json({ models: [] }));
    const custom = await fetchModels({ baseUrl: badBody.url, preset: null }, new AbortController().signal);
    expect(custom.models).toEqual([]);
    const known = fetchModels({ baseUrl: badBody.url, preset: "openai" }, new AbortController().signal);
    await expect(known).rejects.toMatchObject({ code: "provider_protocol" });
    const invalid = await startServer(() => new Response("not json", { headers: { "Content-Type": "application/json" } }));
    await expect(fetchModels({ baseUrl: invalid.url, preset: null }, new AbortController().signal)).resolves.toEqual({
      models: [],
      truncated: false,
      suggestedModel: null,
      keyVerified: false,
    });
    await expect(
      fetchModels({ baseUrl: invalid.url, preset: "openai" }, new AbortController().signal),
    ).rejects.toMatchObject({ code: "provider_protocol" });
  });

  test("parses names, ids, duplicates, gemini prefixes and truncates at 1000", async () => {
    const provider = await startServer(() =>
      json({
        data: [
          { id: 123, display_name: "Number id" },
          { id: "", name: "Empty" },
          { id: "x".repeat(201), name: "Too long id" },
          { id: "bad\u0001id", name: "Control" },
          { id: "good-1", display_name: "  ", name: "  Real Name  " },
          { id: "good-2", display_name: "  Display  ", name: "Ignored" },
          { id: "good-3" },
          { id: "good-4", display_name: "a".repeat(250) },
          { id: "good-1", name: "Duplicate" },
          { id: "bad\nid", name: "Newline" },
        ],
      }),
    );
    const result = await fetchModels({ baseUrl: provider.url, preset: "openai" }, new AbortController().signal);
    expect(result.models).toEqual([
      { id: "good-1", name: "Real Name" },
      { id: "good-2", name: "Display" },
      { id: "good-3", name: "good-3" },
      { id: "good-4", name: "a".repeat(200) },
    ]);
    expect(result.truncated).toBe(false);

    const gemini = await startServer(() =>
      json({
        data: [
          { id: "models/gemini-2.5-flash", display_name: "Gemini 2.5 Flash" },
          { id: "gemini-2.5-flash", display_name: "Duplicate" },
          { id: "models/", display_name: "Empty after prefix" },
        ],
      }),
    );
    const geminiResult = await fetchModels({ baseUrl: gemini.url, preset: "gemini" }, new AbortController().signal);
    expect(geminiResult.models).toEqual([{ id: "gemini-2.5-flash", name: "Gemini 2.5 Flash" }]);

    const many = Array.from({ length: 1001 }, (_, index) => ({ id: `m${index}` }));
    const big = await startServer(() => json({ data: many }));
    const manyResult = await fetchModels({ baseUrl: big.url, preset: "openai" }, new AbortController().signal);
    expect(manyResult.models).toHaveLength(1000);
    expect(manyResult.models[999]?.id).toBe("m999");
    expect(manyResult.truncated).toBe(true);
  });

  test("keeps only chat-capable models and applies per-preset filters", async () => {
    const noisy = [
      "text-embedding-3",
      "embedding-model",
      "deliver-model",
      "model-live",
      "whisper-1",
      "gpt-4o-mini-tts",
      "tts-1",
      "transcribe-model",
      "speech-model",
      "voice-model",
      "audio-model",
      "image-model",
      "imagine-model",
      "video-model",
      "veo-3",
      "imagen-4",
      "lyria",
      "nano-banana",
      "omni-model",
      "ocr-model",
      "rerank-v1",
      "realtime-preview",
      "moderation-model",
      "gpt-4o",
    ];
    const provider = await startServer(() => json({ data: noisy.map((id) => ({ id })) }));
    const filtered = await fetchModels({ baseUrl: provider.url, preset: "openai" }, new AbortController().signal);
    expect(filtered.models.map((model) => model.id)).toEqual(["deliver-model", "gpt-4o"]);
    const custom = await fetchModels({ baseUrl: provider.url, preset: null }, new AbortController().signal);
    expect(custom.models).toHaveLength(noisy.length);

    const mistral = await startServer(() =>
      json({
        data: [
          { id: "mistral-large-latest", capabilities: { completion_chat: true, function_calling: true } },
          { id: "mistral-chat-off", capabilities: { completion_chat: false, function_calling: true } },
          { id: "mistral-tools-off", capabilities: { completion_chat: true, function_calling: false } },
          { id: "mistral-no-capabilities" },
        ],
      }),
    );
    const mistralResult = await fetchModels({ baseUrl: mistral.url, preset: "mistral" }, new AbortController().signal);
    expect(mistralResult.models.map((model) => model.id)).toEqual(["mistral-large-latest", "mistral-no-capabilities"]);

    const openrouter = await startServer(() =>
      json({
        data: [
          { id: "keep/tools", supported_parameters: ["tools", "temperature"], architecture: { output_modalities: ["text"] } },
          { id: "no-tools", supported_parameters: ["temperature"], architecture: { output_modalities: ["text"] } },
          { id: "no-text", supported_parameters: ["tools"], architecture: { output_modalities: ["image"] } },
          { id: "batched:batch", supported_parameters: ["tools"], architecture: { output_modalities: ["text"] } },
          { id: "missing-fields" },
        ],
      }),
    );
    const orResult = await fetchModels({ baseUrl: openrouter.url, preset: "openrouter" }, new AbortController().signal);
    expect(orResult.models.map((model) => model.id)).toEqual(["keep/tools", "missing-fields"]);
  });

  test("suggests a model by ordered patterns and newest created value", async () => {
    const anthropic = await startServer(() =>
      json({
        data: [
          { id: "claude-sonnet-4-20250514", created_at: "2025-05-14T00:00:00Z" },
          { id: "claude-sonnet-4-5-20250929", created_at: "2025-09-29T00:00:00Z" },
          { id: "claude-opus-4", created_at: "2025-10-01T00:00:00Z" },
        ],
      }),
    );
    const anthropicResult = await fetchModels({ baseUrl: anthropic.url, preset: "anthropic" }, new AbortController().signal);
    expect(anthropicResult.suggestedModel).toBe("claude-sonnet-4-5-20250929");

    const deepseek = await startServer(() =>
      json({ data: [{ id: "deepseek-chat", created: 10 }, { id: "deepseek-v3-flash", created: 5 }, { id: "flash-1", created: 1 }] }),
    );
    const deepseekResult = await fetchModels({ baseUrl: deepseek.url, preset: "deepseek" }, new AbortController().signal);
    expect(deepseekResult.suggestedModel).toBe("deepseek-v3-flash");

    const mistral = await startServer(() =>
      json({ data: [{ id: "mistral-medium-latest", created: 1 }, { id: "mistral-medium-2501", created: 100 }] }),
    );
    const mistralResult = await fetchModels({ baseUrl: mistral.url, preset: "mistral" }, new AbortController().signal);
    expect(mistralResult.suggestedModel).toBe("mistral-medium-latest");

    const xai = await startServer(() =>
      json({ data: [{ id: "grok-3", created: 1 }, { id: "grok-3-latest", created: 2 }, { id: "grok-4", created: 5 }] }),
    );
    const xaiResult = await fetchModels({ baseUrl: xai.url, preset: "xai" }, new AbortController().signal);
    expect(xaiResult.suggestedModel).toBe("grok-3-latest");

    const gemini = await startServer(() =>
      json({ data: [{ id: "gemini-2.5-pro", created: 1 }, { id: "gemini-2.5-flash", created: 2 }, { id: "gemini-helium", created: 0 }] }),
    );
    const geminiResult = await fetchModels({ baseUrl: gemini.url, preset: "gemini" }, new AbortController().signal);
    expect(geminiResult.suggestedModel).toBe("gemini-helium");

    const single = await startServer(() => json({ data: [{ id: "only-one" }] }));
    const customSingle = await fetchModels({ baseUrl: single.url, preset: null }, new AbortController().signal);
    expect(customSingle.suggestedModel).toBe("only-one");
    const ollamaSingle = await fetchModels({ baseUrl: single.url, preset: "ollama" }, new AbortController().signal);
    expect(ollamaSingle.suggestedModel).toBe("only-one");
    const multi = await startServer(() => json({ data: [{ id: "a" }, { id: "b" }] }));
    expect((await fetchModels({ baseUrl: multi.url, preset: null }, new AbortController().signal)).suggestedModel).toBeNull();
    expect((await fetchModels({ baseUrl: multi.url, preset: "ollama" }, new AbortController().signal)).suggestedModel).toBeNull();
  });

  test("limits bodies to 4 MiB and refuses redirects", async () => {
    const tooBig = await startServer(() => new Response("x".repeat(4 * 1024 * 1024 + 1)));
    await expect(
      fetchModels({ baseUrl: tooBig.url, preset: "openai" }, new AbortController().signal),
    ).rejects.toMatchObject({ code: "provider_protocol" });

    let followed = 0;
    const redirect = await startServer((request) => {
      if (new URL(request.url).pathname === "/models") {
        return new Response(null, { status: 302, headers: { Location: "/elsewhere" } });
      }
      followed += 1;
      return json({ data: [] });
    });
    await expect(
      fetchModels({ baseUrl: redirect.url, preset: "openai" }, new AbortController().signal),
    ).rejects.toBeInstanceOf(ProviderError);
    expect(followed).toBe(0);
  });

  test("a network failure is unreachable and an abort throws the abort reason", async () => {
    const temporary = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      fetch: () => new Response("{}"),
    });
    const closedPort = temporary.port;
    await temporary.stop(true);
    await expect(
      fetchModels({ baseUrl: `http://127.0.0.1:${closedPort}`, preset: "openai" }, new AbortController().signal),
    ).rejects.toMatchObject({ code: "provider_unreachable" });

    let serverSawAbort = false;
    let seenRequest: () => void = () => {};
    const requestSeen = new Promise<void>((resolve) => {
      seenRequest = resolve;
    });
    const hanging = await startServer((request) => {
      seenRequest();
      request.signal.addEventListener("abort", () => {
        serverSawAbort = true;
      });
      return new Promise<Response>(() => {});
    });
    const controller = new AbortController();
    const promise = fetchModels({ baseUrl: hanging.url, preset: "openai" }, controller.signal);
    await requestSeen;
    controller.abort(new Error("client gone"));
    const error = await promise.catch((e: unknown) => e);
    expect(error).not.toBeInstanceOf(ProviderError);
    await new Promise((resolve) => setTimeout(resolve, 30));
    expect(serverSawAbort).toBe(true);
  });
});
