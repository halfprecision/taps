import { afterEach, describe, expect, spyOn, test } from "bun:test";
import { createHash } from "node:crypto";
import type { Database } from "bun:sqlite";
import type { Connector } from "../src/domain/connectors.ts";
import { openDatabase } from "../src/db/database.ts";
import { McpError } from "../src/mcp/errors.ts";
import { ConnectorManager, EMPTY_TOOLSET, MAX_REQUEST_TOOLS, parseConnectorToolArguments, type ConnectorLimits } from "../src/mcp/manager.ts";
import { offeredToolName } from "../src/mcp/names.ts";
import { formatToolResult } from "../src/mcp/results.ts";
import { insertConnector, updateConnector } from "../src/store/connectors.ts";
import { startMockMcp, type MockMcp, type MockMcpOptions } from "./support/mock-mcp.ts";

const mocks: MockMcp[] = [];
const managers: ConnectorManager[] = [];
const dbs: Database[] = [];

function mock(options: MockMcpOptions = {}): MockMcp {
  const started = startMockMcp(options);
  mocks.push(started);
  return started;
}

const signal = (): AbortSignal => new AbortController().signal;

const FAST_LIMITS: Partial<ConnectorLimits> = {
  connectTimeoutMs: 1000,
  callTimeoutMs: 1000,
  prepareWaitMs: 800,
  retryDelayMs: 100,
  maxResponseBytes: 4 * 1024 * 1024,
};

function makeManager(
  options: { db?: Database; config?: readonly Connector[]; allowStdio?: boolean; limits?: Partial<ConnectorLimits> } = {},
): ConnectorManager {
  const db = options.db ?? openDatabase(":memory:");
  if (options.db === undefined) dbs.push(db);
  const manager = new ConnectorManager({
    db,
    config: options.config,
    allowStdio: options.allowStdio,
    limits: { ...FAST_LIMITS, ...options.limits },
  });
  managers.push(manager);
  return manager;
}

function httpConfig(url: string, id = "mcp", name = "MCP"): Connector {
  return { id, name, enabled: true, transport: "streamable-http", url, headers: {} };
}

afterEach(async () => {
  for (const manager of managers.splice(0)) await manager.shutdown().catch(() => {});
  for (const db of dbs.splice(0)) db.close();
  for (const server of mocks.splice(0)) await server.stop();
});

describe("connector names and results", () => {
  test("offered tool names are sanitised, hashed and deterministic", () => {
    expect(offeredToolName("notes", "echo")).toBe("mcp__notes__echo");
    expect(offeredToolName("a_b-c", "under_score-1")).toBe("mcp__a_b-c__under_score-1");

    const changed = offeredToolName("notes", "a.b c/d");
    const hash = createHash("sha256").update("a.b c/d").digest("hex").slice(0, 8);
    expect(changed).toBe(`mcp__notes__a_b_c_d_${hash}`);
    expect(offeredToolName("notes", "a.b c/d")).toBe(changed);
    expect(offeredToolName("notes", "a.b c/e")).not.toBe(changed);

    const long = offeredToolName("notes", "t".repeat(100));
    expect(long).toHaveLength(64);
    expect(long.endsWith(`_${createHash("sha256").update("t".repeat(100)).digest("hex").slice(0, 8)}`)).toBe(true);

    const longId = offeredToolName("a".repeat(24), "x".repeat(100));
    expect(longId).toHaveLength(64);
    expect(longId.startsWith(`mcp__${"a".repeat(24)}__`)).toBe(true);

    expect(offeredToolName("notes", "tool.with.dot")).toBe(offeredToolName("notes", "tool.with.dot"));
  });

  test("formats tool results into model text", () => {
    expect(formatToolResult({ content: [{ type: "text", text: "hello" }] })).toEqual({ ok: true, output: "hello" });
    expect(
      formatToolResult({
        content: [
          { type: "text", text: "one" },
          { type: "image", mimeType: "image/png", data: "AAAA" },
          { type: "audio", mimeType: "audio/wav", data: "AAAA" },
          { type: "resource", resource: { uri: "file:///a", text: "resource text" } },
          { type: "resource", resource: { uri: "file:///b", blob: "BBBB" } },
          { type: "resource_link", name: "Link", uri: "https://example.com/x" },
          { type: "mystery" },
        ],
      }),
    ).toEqual({
      ok: true,
      output:
        "one\n[image, image/png, 3 bytes: not shown]\n[audio, audio/wav, 3 bytes: not shown]\nresource text\n[resource file:///b: not shown]\n[link Link: https://example.com/x]\n[mystery: not shown]",
    });
    expect(formatToolResult({ content: [], structuredContent: { a: 1 } })).toEqual({ ok: true, output: '{"a":1}' });
    expect(formatToolResult({ content: [{ type: "text", text: "x" }], structuredContent: { a: 1 } })).toEqual({
      ok: true,
      output: "x",
    });
    expect(formatToolResult({})).toEqual({ ok: true, output: "(no output)" });
    expect(formatToolResult({ isError: true, content: [{ type: "text", text: "bad" }] })).toEqual({
      ok: false,
      output: "error: bad",
    });
    const long = formatToolResult({ content: [{ type: "text", text: "x".repeat(60_000) }] }).output;
    expect(long.length).toBe(50_000 + "… [cut]".length);
    expect(long.endsWith("… [cut]")).toBe(true);
    expect(() => formatToolResult({ content: "not-an-array" })).toThrow(McpError);
    expect(parseConnectorToolArguments("  ")).toEqual({ ok: true, args: {} });
    expect(parseConnectorToolArguments("{bad")).toEqual({
      ok: false,
      message: "The arguments are not valid JSON.",
    });
    expect(parseConnectorToolArguments("[]")).toEqual({
      ok: false,
      message: "The arguments must be a JSON object.",
    });
  });
});

describe("ConnectorManager", () => {
  test("shares one connect attempt and one caller aborting does not cancel it", async () => {
    const server = mock({
      delayFor(message) {
        return message["method"] === "initialize" ? 120 : 0;
      },
    });
    const manager = makeManager({ config: [httpConfig(server.url)] });
    const controller = new AbortController();
    const first = manager.prepare(controller.signal);
    const second = manager.prepare(signal());
    await Bun.sleep(20);
    controller.abort();
    const started = Date.now();
    const firstToolset = await first;
    expect(firstToolset.definitions).toEqual([]);
    expect(Date.now() - started).toBeLessThan(200);
    const toolset = await second;
    expect(toolset.has("mcp__mcp__echo")).toBe(true);
    const result = await toolset.call("mcp__mcp__echo", JSON.stringify({ text: "hi" }), signal());
    expect(result).toEqual({ valid: true, ok: true, output: "hi" });
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);
  });

  test("start connects in the background and no manager with no connectors does no work", async () => {
    const empty = makeManager();
    expect(await empty.prepare(signal())).toBe(EMPTY_TOOLSET);
    expect(empty.list()).toEqual([]);

    const server = mock();
    const manager = makeManager({ config: [httpConfig(server.url)] });
    expect(manager.describe("mcp")?.status).toBe("disconnected");
    manager.start();
    const deadline = Date.now() + 1000;
    while (Date.now() < deadline && manager.describe("mcp")?.status !== "connected") {
      await Bun.sleep(10);
    }
    expect(manager.describe("mcp")?.status).toBe("connected");
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);
  });

  test("waits after a failed attempt, while a call ignores the delay", async () => {
    let down = false;
    const server = mock({
      override(message) {
        if (down && (message["method"] === "tools/call" || message["method"] === "initialize")) {
          return Response.json({ error: "boom" }, { status: 500 });
        }
        return undefined;
      },
    });
    const initializes = (): number =>
      server.requests.filter((request) => request.rpcMethod === "initialize").length;
    const manager = makeManager({ config: [httpConfig(server.url)], limits: { retryDelayMs: 60_000 } });
    const toolset = await manager.prepare(signal());
    expect(manager.describe("mcp")?.status).toBe("connected");
    down = true;
    const failed = await toolset.call("mcp__mcp__echo", JSON.stringify({ text: "x" }), signal());
    expect(failed).toMatchObject({ valid: true, ok: false });
    expect(failed.output).toStartWith("error: the connector could not be reached:");
    expect(manager.describe("mcp")).toMatchObject({ status: "error" });
    expect(initializes()).toBe(1);

    // The lost connection is tried again at once; that attempt fails and starts the delay.
    expect((await manager.prepare(signal())).definitions).toEqual([]);
    expect(initializes()).toBe(2);
    expect((await manager.prepare(signal())).definitions).toEqual([]);
    expect(initializes()).toBe(2);

    down = false;
    const called = await toolset.call("mcp__mcp__echo", JSON.stringify({ text: "again" }), signal());
    expect(called).toEqual({ valid: true, ok: true, output: "again" });
    expect(initializes()).toBe(3);
    expect(manager.describe("mcp")?.status).toBe("connected");
  });

  test("a connector that failed one call is offered again on the next prepare", async () => {
    let failCall = true;
    const server = mock({
      override(message) {
        if (failCall && message["method"] === "tools/call") return new Response("bad", { status: 400 });
        return undefined;
      },
    });
    const manager = makeManager({ config: [httpConfig(server.url)], limits: { retryDelayMs: 60_000 } });
    const toolset = await manager.prepare(signal());
    expect((await toolset.call("mcp__mcp__echo", "{}", signal())).ok).toBe(false);
    failCall = false;
    expect((await manager.prepare(signal())).has("mcp__mcp__echo")).toBe(true);
  });

  test("a late expired-session answer uses the session another call already opened", async () => {
    let expired = false;
    const server = mock({
      sessions: true,
      async override(message, record) {
        if (!expired || message["method"] !== "tools/call") return undefined;
        if (record.headers["mcp-session-id"] !== "session-1") return undefined;
        const params = message["params"] as { arguments?: { text?: string } };
        if (params.arguments?.text === "slow") await Bun.sleep(100);
        return new Response(null, { status: 404 });
      },
    });
    const manager = makeManager({ config: [httpConfig(server.url)] });
    const toolset = await manager.prepare(signal());
    expired = true;
    const results = await Promise.all(
      ["slow", "fast"].map((text) => toolset.call("mcp__mcp__echo", JSON.stringify({ text }), signal())),
    );
    expect(results.map((result) => result.output)).toEqual(["slow", "fast"]);
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(2);
    expect(manager.describe("mcp")?.status).toBe("connected");
  });

  test("a short call timeout does not shorten the handshake", async () => {
    const server = mock({ delayFor: (message) => (message["method"] === "tools/list" ? 150 : 0) });
    const manager = makeManager({
      config: [httpConfig(server.url)],
      limits: { callTimeoutMs: 50, connectTimeoutMs: 2000, prepareWaitMs: 2000 },
    });
    expect((await manager.prepare(signal())).has("mcp__mcp__echo")).toBe(true);
  });

  test("prepare is bounded by prepareWaitMs when the server hangs", async () => {
    const server = mock({
      delayFor(message) {
        return message["method"] === "initialize" ? 2000 : 0;
      },
    });
    const manager = makeManager({
      config: [httpConfig(server.url)],
      limits: { prepareWaitMs: 40, connectTimeoutMs: 1500 },
    });
    const started = Date.now();
    const toolset = await manager.prepare(signal());
    const elapsed = Date.now() - started;
    expect(elapsed).toBeGreaterThanOrEqual(30);
    expect(elapsed).toBeLessThan(500);
    expect(toolset.definitions).toEqual([]);
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);
  });

  test("caps tools and definition bytes with one warning of counts only", async () => {
    const tools = Array.from({ length: 70 }, (_, i) => ({
      name: `tool_${i}`,
      description: `description ${i}`,
      inputSchema: { type: "object", properties: {} },
    }));
    const server = mock({ tools });
    const manager = makeManager({ config: [httpConfig(server.url, "a", "Connector Name")] });
    const warn = spyOn(console, "warn").mockImplementation(() => {});
    try {
      const toolset = await manager.prepare(signal());
      expect(toolset.definitions).toHaveLength(MAX_REQUEST_TOOLS);
      expect(toolset.definitions[0]?.name).toBe("mcp__a__tool_0");
      expect(toolset.definitions[0]?.description).toBe("[Connector Name] description 0");
      expect(warn.mock.calls).toHaveLength(1);
      const warning = warn.mock.calls[0]?.map(String).join(" ") ?? "";
      expect(warning).toContain("64");
      expect(warning).toContain("6");
      expect(warning).not.toContain("tool_");
      expect(warning).not.toContain("Connector Name");
    } finally {
      warn.mockRestore();
    }

    const largeTools = Array.from({ length: 10 }, (_, i) => ({
      name: `big_${i}`,
      inputSchema: {
        type: "object",
        properties: { field: { type: "string", description: "d".repeat(15_000) } },
      },
    }));
    const largeServer = mock({ tools: largeTools });
    const largeManager = makeManager({ config: [httpConfig(largeServer.url, "b", "Big")] });
    const warn2 = spyOn(console, "warn").mockImplementation(() => {});
    try {
      const toolset = await largeManager.prepare(signal());
      expect(toolset.definitions.length).toBeGreaterThan(0);
      expect(toolset.definitions.length).toBeLessThan(10);
      expect(warn2.mock.calls).toHaveLength(1);
    } finally {
      warn2.mockRestore();
    }
  });

  test("replacement while connecting closes the old attempt and only the new connector wins", async () => {
    const oldServer = mock({
      tools: [{ name: "old_tool", inputSchema: { type: "object" } }],
      delayFor(message) {
        return message["method"] === "initialize" ? 120 : 0;
      },
    });
    const newServer = mock({ tools: [{ name: "new_tool", inputSchema: { type: "object" } }] });
    const db = openDatabase(":memory:");
    dbs.push(db);
    const row = insertConnector(db, {
      id: "swap",
      name: "Swap",
      transport: "streamable-http",
      url: oldServer.url,
      headers: {},
    });
    const manager = makeManager({
      db,
      limits: { prepareWaitMs: 20, connectTimeoutMs: 1000 },
    });
    const firstToolset = await manager.prepare(signal());
    expect(firstToolset.definitions).toEqual([]);
    const updated = updateConnector(db, row.id, { url: newServer.url });
    if (updated === null) throw new Error("row disappeared");
    manager.apply(updated);
    await manager.refresh(row.id);
    expect(manager.describe(row.id)?.tools.map((tool) => tool.name)).toEqual(["new_tool"]);
    await Bun.sleep(160);
    expect(oldServer.requests.filter((request) => request.rpcMethod === "tools/list")).toHaveLength(0);
    expect(newServer.requests.filter((request) => request.rpcMethod === "tools/list")).toHaveLength(1);
    const toolset = await manager.prepare(signal());
    expect(toolset.has("mcp__swap__new_tool")).toBe(true);
    expect(toolset.has("mcp__swap__old_tool")).toBe(false);
  });

  test("a name-only patch keeps the connection", async () => {
    const server = mock();
    const db = openDatabase(":memory:");
    dbs.push(db);
    const row = insertConnector(db, {
      id: "named",
      name: "Before",
      transport: "streamable-http",
      url: server.url,
      headers: {},
    });
    const manager = makeManager({ db });
    await manager.prepare(signal());
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);
    const renamed = updateConnector(db, row.id, { name: "After" });
    if (renamed === null) throw new Error("row disappeared");
    manager.apply(renamed);
    expect(manager.describe("named")).toMatchObject({ name: "After", status: "connected" });
    const toolset = await manager.prepare(signal());
    expect(toolset.definitions[0]?.description).toBe("[After] Echo text back.");
    const result = await toolset.call("mcp__named__echo", JSON.stringify({ text: "keep" }), signal());
    expect(result).toMatchObject({ ok: true, output: "keep" });
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);
  });

  test("reports removed and disabled connectors and never rejects", async () => {
    const server = mock();
    const db = openDatabase(":memory:");
    dbs.push(db);
    const row = insertConnector(db, {
      id: "gone",
      name: "Gone",
      transport: "streamable-http",
      url: server.url,
      headers: {},
    });
    const manager = makeManager({ db });
    const toolset = await manager.prepare(signal());
    const invalidJson = await toolset.call("mcp__gone__echo", "{", signal());
    expect(invalidJson).toEqual({ valid: false, ok: false, output: "error: The arguments are not valid JSON." });
    const nonObject = await toolset.call("mcp__gone__echo", "null", signal());
    expect(nonObject).toEqual({ valid: false, ok: false, output: "error: The arguments must be a JSON object." });
    const blank = await toolset.call("mcp__gone__echo", "   ", signal());
    expect(blank).toEqual({ valid: true, ok: true, output: "ok" });
    expect(await manager.drop("gone")).toBeUndefined();
    const removed = await toolset.call("mcp__gone__echo", "{}", signal());
    expect(removed).toEqual({ valid: true, ok: false, output: "error: this connector was removed" });

    const second = insertConnector(db, {
      id: "off",
      name: "Off",
      transport: "streamable-http",
      url: server.url,
      headers: {},
      enabled: true,
    });
    manager.apply(second);
    const toolset2 = await manager.prepare(signal());
    expect(toolset2.has("mcp__off__echo")).toBe(true);
    const disabled = updateConnector(db, "off", { enabled: false });
    if (disabled === null) throw new Error("row disappeared");
    manager.apply(disabled);
    const off = await toolset2.call("mcp__off__echo", "{}", signal());
    expect(off).toEqual({ valid: true, ok: false, output: "error: this connector is turned off" });
    expect(manager.describe("off")).toMatchObject({ status: "disabled", enabled: false, tools: [] });
    expect(row.id).toBe("gone");
  });

  test("keeps the connection on an rpc error and disables stdio when the gate is off", async () => {
    const server = mock({
      override(message) {
        if (message["method"] === "tools/call") {
          return Response.json({
            jsonrpc: "2.0",
            id: message["id"],
            error: { code: -32000, message: "tool said no" },
          });
        }
        return undefined;
      },
    });
    const manager = makeManager({ config: [httpConfig(server.url)] });
    const toolset = await manager.prepare(signal());
    const result = await toolset.call("mcp__mcp__echo", "{}", signal());
    expect(result).toEqual({
      valid: true,
      ok: false,
      output: "error: the connector answered with an error: tool said no",
    });
    expect(manager.describe("mcp")?.status).toBe("connected");
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);

    const stdio: Connector = {
      id: "local",
      name: "Local",
      enabled: true,
      transport: "stdio",
      command: "mcp",
      args: [],
      env: {},
    };
    const gated = makeManager({ config: [stdio], allowStdio: false });
    const described = gated.describe("local");
    expect(described).toMatchObject({
      status: "disabled",
      lastError: "Local command connectors are turned off on this server.",
      tools: [],
    });
    gated.start();
    const prepared = await gated.prepare(signal());
    expect(prepared.definitions).toEqual([]);
  });

  test("shutdown closes sessions, refuses new connects and is idempotent", async () => {
    const server = mock({ sessions: true });
    const manager = makeManager({ config: [httpConfig(server.url)] });
    const toolset = await manager.prepare(signal());
    expect(toolset.has("mcp__mcp__echo")).toBe(true);
    const first = manager.shutdown();
    const second = manager.shutdown();
    expect(first).toBe(second);
    await first;
    expect(server.requests.filter((request) => request.method === "DELETE")).toHaveLength(1);
    const prepares = server.requests.filter((request) => request.rpcMethod === "initialize");
    const after = await manager.prepare(signal());
    expect(after.definitions).toEqual([]);
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toEqual(prepares);
    const call = await toolset.call("mcp__mcp__echo", "{}", signal());
    expect(call.valid).toBe(true);
    expect(call.ok).toBe(false);
  });
});
