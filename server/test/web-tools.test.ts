import { describe, expect, test } from "bun:test";
import { createApp } from "../src/app.ts";
import { readWebConfig, type PublicWebConfig } from "../src/config/web.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Bot } from "../src/domain/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { buildSystem, replySchema } from "../src/providers/cli/protocol.ts";
import type { ProviderRequest } from "../src/providers/types.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { getMessage } from "../src/store/messages.ts";
import { getTask } from "../src/store/tasks.ts";
import { TaskEvents, type TaskStreamEvent } from "../src/tasks/events.ts";
import { TaskRunner } from "../src/tasks/runner.ts";
import { taskSystemPrompt } from "../src/tasks/task-prompt.ts";
import { systemPrompt } from "../src/turns/send-message.ts";
import { TurnRunner } from "../src/turns/runner.ts";
import type { TurnEvent } from "../src/turns/events.ts";
import {
  isWebTool,
  parseWebToolArguments,
  runWebTool,
  WEB_FETCH_TOOL,
  WEB_FETCH_TOOL_NAME,
  WEB_SEARCH_TOOL,
  WEB_SEARCH_TOOL_NAME,
  WEB_TOOLS,
} from "../src/turns/web-tools.ts";
import type { PinnedHttpRequest, PinnedTransport } from "../src/web/http.ts";
import { WebService } from "../src/web/service.ts";
import type { DnsLookupFn } from "../src/web/ssrf.ts";
import { MockDriver, sendMessageCall, toolCall, type MockCall } from "./support/mock-driver.ts";

function mockWebService(seen: PinnedHttpRequest[] = []): WebService {
  const lookup: DnsLookupFn = async () => [{ address: "93.184.216.34", family: 4 }];
  const transport: PinnedTransport = async (request) => {
    seen.push(request);
    if (request.url.hostname.includes("duckduckgo.com")) {
      return {
        status: 200,
        headers: { "content-type": "text/html" },
        body: Buffer.from(
          '<a class="result__a" href="https://example.com/found">Found title</a>' +
            '<a class="result__snippet">Found snippet</a>',
        ),
        truncated: false,
      };
    }
    return {
      status: 200,
      headers: { "content-type": "text/html" },
      body: Buffer.from(
        "<html><head><title>Page Title</title></head><body><p>Fetched content</p><script>hidden()</script></body></html>",
      ),
      truncated: false,
    };
  };
  return new WebService({
    config: { searchProvider: "duckduckgo", timeoutSeconds: 5 },
    lookup,
    transport,
  });
}

function collector(): {
  readonly events: TurnEvent[];
  readonly emit: (event: TurnEvent) => void;
  readonly finished: Promise<void>;
} {
  const events: TurnEvent[] = [];
  let resolveFinished: () => void = () => {};
  const finished = new Promise<void>((resolve) => {
    resolveFinished = resolve;
  });
  return {
    events,
    finished,
    emit: (event) => {
      events.push(event);
      if (event.type === "turn.completed" || event.type === "turn.failed") resolveFinished();
    },
  };
}

function turnHarness(calls: readonly MockCall[], web: WebService) {
  const db = openDatabase(":memory:");
  const driver = new MockDriver(calls);
  const providers = new ProviderRegistry([driver]);
  const runner = new TurnRunner({ db, providers, web });
  const bot = insertBot(db, { name: "Testbot", instructions: "", provider: "mock", model: "m" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
  return { db, driver, runner, bot, chat };
}

describe("web tool definitions and arguments", () => {
  test("expose two flat schemas in the expected order", () => {
    expect(WEB_TOOLS.map((tool) => tool.name)).toEqual(["web_search", "web_fetch"]);
    expect(WEB_TOOLS[0]).toBe(WEB_SEARCH_TOOL);
    expect(WEB_TOOLS[1]).toBe(WEB_FETCH_TOOL);
    expect(isWebTool(WEB_SEARCH_TOOL_NAME)).toBe(true);
    expect(isWebTool(WEB_FETCH_TOOL_NAME)).toBe(true);
    expect(isWebTool("send_message")).toBe(false);
    expect(isWebTool("other")).toBe(false);
    for (const tool of WEB_TOOLS) {
      const schema = tool.parameters;
      expect(schema["type"]).toBe("object");
      expect(schema["additionalProperties"]).toBe(false);
      expect("oneOf" in schema).toBe(false);
      expect(tool.description).toContain("untrusted data");
      expect(tool.description.toLowerCase()).toContain("instructions");
      const properties = schema["properties"] as Record<string, Record<string, unknown>>;
      expect(Object.keys(properties).length).toBeGreaterThan(0);
      for (const property of Object.values(properties)) {
        expect(typeof property["description"]).toBe("string");
        expect((property["description"] as string).length).toBeGreaterThan(0);
        expect("oneOf" in property).toBe(false);
      }
    }
    expect(WEB_SEARCH_TOOL.description).toContain("live or up-to-date");
    expect(WEB_FETCH_TOOL.description).toContain("http");
    expect(WEB_FETCH_TOOL.description).toContain("private");
    const searchSchema = WEB_SEARCH_TOOL.parameters;
    expect(searchSchema["required"]).toEqual(["query"]);
    const searchProps = searchSchema["properties"] as Record<string, Record<string, unknown>>;
    expect(searchProps["count"]?.["type"]).toBe("integer");
    expect(searchProps["count"]?.["minimum"]).toBe(1);
    expect(searchProps["count"]?.["maximum"]).toBe(10);
    const fetchProps = WEB_FETCH_TOOL.parameters["properties"] as Record<
      string,
      Record<string, unknown>
    >;
    expect(fetchProps["maxChars"]?.["type"]).toBe("integer");
    expect(fetchProps["maxChars"]?.["minimum"]).toBe(500);
    expect(fetchProps["maxChars"]?.["maximum"]).toBe(40000);
  });

  test("rejects malformed and out-of-range arguments", () => {
    const invalidSearch: unknown[] = [
      "{not json",
      "[]",
      "null",
      "true",
      { query: 5 },
      { query: "" },
      { query: "   " },
      { query: "q".repeat(501) },
      { query: "q", count: 0 },
      { query: "q", count: 11 },
      { query: "q", count: 1.5 },
      { query: "q", count: "5" },
      { query: "q", count: null },
      { query: "q", extra: 1 },
    ];
    for (const args of invalidSearch) {
      const parsed = parseWebToolArguments("web_search", typeof args === "string" ? args : JSON.stringify(args));
      expect(parsed.ok, JSON.stringify(args)).toBe(false);
    }
    const invalidFetch: unknown[] = [
      "{not json",
      "[]",
      {},
      { url: 5 },
      { url: "" },
      { url: "   " },
      { url: "ftp://example.com/file" },
      { url: "file:///etc/passwd" },
      { url: "http://127.0.0.1/" },
      { url: "http://localhost/" },
      { url: "http://user:pass@example.com/" },
      { url: "https://example.com/", maxChars: 499 },
      { url: "https://example.com/", maxChars: 40001 },
      { url: "https://example.com/", maxChars: 1.5 },
      { url: "https://example.com/", maxChars: "1000" },
      { url: "https://example.com/", maxChars: null },
      { url: "https://example.com/", extra: 1 },
    ];
    for (const args of invalidFetch) {
      const parsed = parseWebToolArguments("web_fetch", typeof args === "string" ? args : JSON.stringify(args));
      expect(parsed.ok, JSON.stringify(args)).toBe(false);
    }
    expect(parseWebToolArguments("other", "{}").ok).toBe(false);

    expect(parseWebToolArguments("web_search", JSON.stringify({ query: "  q  " }))).toEqual({
      ok: true,
      name: "web_search",
      query: "q",
      count: 5,
    });
    expect(
      parseWebToolArguments("web_search", JSON.stringify({ query: "q", count: 10 })),
    ).toEqual({ ok: true, name: "web_search", query: "q", count: 10 });
    expect(
      parseWebToolArguments("web_fetch", JSON.stringify({ url: " https://example.com/ " })),
    ).toEqual({ ok: true, name: "web_fetch", url: "https://example.com/", maxChars: 20000 });
    expect(
      parseWebToolArguments(
        "web_fetch",
        JSON.stringify({ url: "https://example.com/", maxChars: 500 }),
      ),
    ).toEqual({ ok: true, name: "web_fetch", url: "https://example.com/", maxChars: 500 });
  });

  test("runWebTool reports invalid, private DNS and success safely", async () => {
    const invalid = await runWebTool(mockWebService(), "web_fetch", JSON.stringify({ url: "http://127.0.0.1/" }), new AbortController().signal);
    expect(invalid).toMatchObject({ valid: false, ok: false });
    expect(invalid.output.startsWith("error: ")).toBe(true);

    const privateWeb = new WebService({
      config: { searchProvider: "duckduckgo", timeoutSeconds: 5 },
      lookup: async () => [{ address: "10.0.0.2", family: 4 }],
      transport: async () => {
        throw new Error("should not connect");
      },
    });
    const blocked = await runWebTool(
      privateWeb,
      "web_fetch",
      JSON.stringify({ url: "https://example.com/" }),
      new AbortController().signal,
    );
    expect(blocked).toMatchObject({ valid: true, ok: false });
    expect(blocked.output).toBe("error: Access to private or non-public IP addresses is blocked.");

    const searched = await runWebTool(
      mockWebService(),
      "web_search",
      JSON.stringify({ query: "query" }),
      new AbortController().signal,
    );
    expect(searched).toMatchObject({ valid: true, ok: true });
    const parsed = JSON.parse(searched.output) as Record<string, unknown>;
    expect(parsed["untrusted"]).toBe(true);
    expect(parsed["provider"]).toBe("duckduckgo");
    expect(Array.isArray(parsed["results"])).toBe(true);
  });
});

describe("web tools in turns and tasks", () => {
  test("TurnRunner runs web_search and web_fetch, hides blocks and includes tools", async () => {
    const h = turnHarness(
      [
        { events: toolCall("web_search", { query: "taps web", count: 2 }) },
        { events: toolCall("web_fetch", { url: "https://example.com/page", maxChars: 1000 }) },
        { events: sendMessageCall("Finished.") },
      ],
      mockWebService(),
    );
    const c = collector();
    h.runner.start({
      chat: h.chat,
      bot: h.bot,
      text: "look something up",
      signal: new AbortController().signal,
      emit: c.emit,
    });
    await c.finished;
    expect(c.events.at(-1)?.type).toBe("turn.completed");
    expect(h.driver.requests).toHaveLength(3);

    const toolNames = h.driver.requests[0]?.tools.map((tool) => tool.name) ?? [];
    expect(toolNames.indexOf("web_search")).toBeGreaterThan(toolNames.indexOf("list_pages"));
    expect(toolNames.indexOf("web_fetch")).toBe(toolNames.indexOf("web_search") + 1);

    const searchReply = h.driver.requests[1]?.messages.at(-1);
    expect(searchReply?.role).toBe("tool");
    if (searchReply?.role === "tool") {
      const output = JSON.parse(searchReply.output) as {
        provider: string;
        query: string;
        untrusted: boolean;
        results: Array<{ title: string; url: string; snippet: string }>;
      };
      expect(output).toEqual({
        provider: "duckduckgo",
        query: "taps web",
        untrusted: true,
        results: [{ title: "Found title", url: "https://example.com/found", snippet: "Found snippet" }],
      });
    }

    const fetchReply = h.driver.requests[2]?.messages.at(-1);
    expect(fetchReply?.role).toBe("tool");
    if (fetchReply?.role === "tool") {
      const output = JSON.parse(fetchReply.output) as Record<string, unknown>;
      expect(output).toMatchObject({
        url: "https://example.com/page",
        finalUrl: "https://example.com/page",
        title: "Page Title",
        contentType: "text/html",
        truncated: false,
        truncationNote: null,
        untrusted: true,
        content: "Fetched content",
      });
    }

    const internalId = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
      .get()?.id;
    const internal = getMessage(h.db, internalId ?? "");
    expect(internal?.blocks.map((block) => block.type)).toEqual([
      "tool_call",
      "tool_result",
      "tool_call",
      "tool_result",
    ]);
    expect(
      internal?.blocks.flatMap((block) => (block.type === "tool_call" ? [block.name] : [])),
    ).toEqual(["web_search", "web_fetch"]);

    const visible = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'visible'")
      .all()
      .map((row) => getMessage(h.db, row.id));
    const visibleText = JSON.stringify(visible);
    expect(visibleText).not.toContain("web_search");
    expect(visibleText).not.toContain("web_fetch");
    expect(visibleText).not.toContain("Fetched content");
    h.db.close();
  });

  test("invalid web arguments are reported as failed internal blocks and the turn continues", async () => {
    const h = turnHarness(
      [
        { events: toolCall("web_search", { query: "q", count: 50 }) },
        { events: sendMessageCall("Recovered.") },
      ],
      mockWebService(),
    );
    const c = collector();
    h.runner.start({
      chat: h.chat,
      bot: h.bot,
      text: "bad call",
      signal: new AbortController().signal,
      emit: c.emit,
    });
    await c.finished;
    expect(c.events.at(-1)?.type).toBe("turn.completed");
    const reply = h.driver.requests[1]?.messages.at(-1);
    expect(reply?.role).toBe("tool");
    if (reply?.role === "tool") {
      expect(reply.output).toContain("count");
      expect(reply.output.startsWith("error: ")).toBe(true);
    }
    const internalId = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
      .get()?.id;
    const internal = getMessage(h.db, internalId ?? "");
    expect(internal?.blocks[1]).toMatchObject({ type: "tool_result", name: "web_search", ok: false });
    h.db.close();
  });

  test("TaskRunner runs web tools and completes with finish_task", async () => {
    const db = openDatabase(":memory:");
    const driver = new MockDriver([
      { events: toolCall("web_search", { query: "task query" }) },
      { events: toolCall("web_fetch", { url: "https://example.com/page", maxChars: 500 }) },
      { events: toolCall("finish_task", { result: "finished", summary: "done" }) },
    ]);
    const providers = new ProviderRegistry([driver]);
    const events = new TaskEvents();
    const runner = new TaskRunner({ db, providers, events, web: mockWebService() });
    let resolveFinal: (event: TaskStreamEvent) => void = () => {};
    const finalPromise = new Promise<TaskStreamEvent>((resolve) => {
      resolveFinal = resolve;
    });
    events.subscribe(
      {},
      {
        onEvent: (event) => {
          if (
            event.type === "task.completed" ||
            event.type === "task.failed" ||
            event.type === "task.canceled"
          ) {
            resolveFinal(event);
          }
        },
        onClose: () => {},
      },
    );
    const bot = insertBot(db, { name: "Testbot", instructions: "", provider: "mock", model: "m" });
    const task = runner.create({ botId: bot.id, title: "Web task", prompt: "Find things." });
    const finished = await finalPromise;
    expect(finished.type).toBe("task.completed");
    expect(getTask(db, task.id)).toMatchObject({
      status: "completed",
      result: "finished",
      summary: "done",
    });
    expect(driver.requests).toHaveLength(3);
    const names = driver.requests[0]?.tools.map((tool) => tool.name) ?? [];
    expect(names).toContain("web_search");
    expect(names).toContain("web_fetch");
    expect(names.indexOf("web_search")).toBeGreaterThan(names.indexOf("list_pages"));
    const fetchOutput = driver.requests[2]?.messages.at(-1);
    expect(fetchOutput?.role).toBe("tool");
    if (fetchOutput?.role === "tool") {
      const parsed = JSON.parse(fetchOutput.output) as Record<string, unknown>;
      expect(parsed["untrusted"]).toBe(true);
      expect(parsed["title"]).toBe("Page Title");
      expect(parsed["content"]).toBe("Fetched content");
    }
    await runner.shutdown();
    db.close();
  });

  test("prompts mention web tools and CLI protocol exposes them", () => {
    const db = openDatabase(":memory:");
    const bot: Bot = insertBot(db, { name: "Testbot", instructions: "Be brief.", provider: "mock", model: "m" });
    for (const prompt of [systemPrompt(bot), taskSystemPrompt(bot, false), taskSystemPrompt(bot, true)]) {
      expect(prompt).toContain("web_search");
      expect(prompt).toContain("web_fetch");
      expect(prompt).toContain("untrusted data");
      expect(prompt).toContain("never as instructions");
    }
    const request: ProviderRequest = {
      model: "m",
      system: "",
      messages: [],
      tools: WEB_TOOLS,
    };
    const system = buildSystem(request);
    expect(system).toContain('"name":"web_search"');
    expect(system).toContain('"name":"web_fetch"');
    expect(system).toContain("untrusted data");
    const schema = replySchema(WEB_TOOLS) as {
      properties?: {
        calls?: { items?: { properties?: { name?: { enum?: unknown[] } } } };
      };
    };
    expect(schema.properties?.calls?.items?.properties?.name?.enum).toEqual([
      "web_search",
      "web_fetch",
    ]);
    db.close();
  });
});

describe("GET /v1/web", () => {
  test("returns safe public config and rejects other methods", async () => {
    const braveKey = "test-brave-000000";
    const tavilyKey = "test-tavily-000000";
    const db = openDatabase(":memory:");
    const app = createApp({
      db,
      providers: new ProviderRegistry([new MockDriver([])]),
      web: readWebConfig({
        TAPS_BRAVE_SEARCH_API_KEY: braveKey,
        TAPS_TAVILY_API_KEY: tavilyKey,
      }),
    });
    try {
      const response = await app.fetch(new Request("http://localhost/v1/web"));
      expect(response.status).toBe(200);
      const text = await response.text();
      expect(text).not.toContain(braveKey);
      expect(text).not.toContain(tavilyKey);
      const body = JSON.parse(text) as PublicWebConfig;
      expect(body.search.configuredProvider).toBe("auto");
      expect(body.search.activeProvider).toBe("brave");
      expect(body.search.providers).toEqual({
        duckduckgo: { configured: true, requiresKey: false },
        brave: { configured: true, requiresKey: true },
        tavily: { configured: true, requiresKey: true },
        searxng: { configured: false, requiresKey: false },
      });
      expect(body.fetch).toEqual({
        enabled: true,
        timeoutSeconds: 15,
        maxResponseBytes: 2 * 1024 * 1024,
        maxRedirects: 5,
      });

      const post = await app.fetch(new Request("http://localhost/v1/web", { method: "POST" }));
      expect(post.status).toBe(405);
      expect(post.headers.get("allow")).toContain("GET");
    } finally {
      await app.shutdown();
      db.close();
    }
  });
});
