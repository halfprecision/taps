import { afterEach, describe, expect, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { openDatabase } from "../src/db/database.ts";
import { McpError, type McpErrorCode } from "../src/mcp/errors.ts";
import { McpHttpTransport } from "../src/mcp/http.ts";
import { ConnectorManager } from "../src/mcp/manager.ts";
import { McpSession } from "../src/mcp/session.ts";
import { startMockMcp, type MockMcp, type MockMcpOptions } from "./support/mock-mcp.ts";

const mocks: MockMcp[] = [];
const sessions: McpSession[] = [];
const transports: McpHttpTransport[] = [];
const managers: ConnectorManager[] = [];
const dbs: Database[] = [];

function mock(options: MockMcpOptions = {}): MockMcp {
  const started = startMockMcp(options);
  mocks.push(started);
  return started;
}

function makeSession(
  url: string,
  options: { headers?: Record<string, string>; maxResponseBytes?: number; timeoutMs?: number } = {},
): McpSession {
  const transport = new McpHttpTransport({
    url,
    headers: options.headers ?? {},
    maxResponseBytes: options.maxResponseBytes,
  });
  transports.push(transport);
  const session = new McpSession(transport, { timeoutMs: options.timeoutMs });
  sessions.push(session);
  return session;
}

function makeManager(url: string, options: { headers?: Record<string, string>; timeoutMs?: number } = {}): ConnectorManager {
  const db = openDatabase(":memory:");
  dbs.push(db);
  const manager = new ConnectorManager({
    db,
    config: [
      {
        id: "mcp",
        name: "MCP",
        enabled: true,
        transport: "streamable-http",
        url,
        headers: options.headers ?? {},
      },
    ],
    limits: {
      connectTimeoutMs: 3000,
      callTimeoutMs: options.timeoutMs ?? 2000,
      prepareWaitMs: 2000,
      retryDelayMs: 1000,
      maxResponseBytes: 4 * 1024 * 1024,
    },
  });
  managers.push(manager);
  return manager;
}

const signal = (): AbortSignal => new AbortController().signal;

afterEach(async () => {
  for (const manager of managers.splice(0)) await manager.shutdown().catch(() => {});
  for (const session of sessions.splice(0)) await session.close().catch(() => {});
  for (const transport of transports.splice(0)) await transport.close().catch(() => {});
  for (const db of dbs.splice(0)) db.close();
  for (const server of mocks.splice(0)) await server.stop();
});

async function expectMcpError(promise: Promise<unknown>, code: McpErrorCode): Promise<McpError> {
  try {
    await promise;
  } catch (error) {
    expect(error).toBeInstanceOf(McpError);
    const mcp = error as McpError;
    expect(mcp.code).toBe(code);
    return mcp;
  }
  throw new Error("expected McpError");
}

describe("MCP HTTP transport and session", () => {
  test("performs the handshake, sends headers and calls a tool over JSON", async () => {
    const server = mock({
      requiredHeader: { name: "x-workspace", value: "ws-1" },
    });
    const session = makeSession(server.url, {
      headers: { Authorization: "Bearer test-token", "X-Workspace": "ws-1", "Content-Type": "text/plain" },
    });
    await session.initialize(signal());
    const tools = await session.listTools(signal());
    expect(tools).toEqual([
      {
        name: "echo",
        description: "Echo text back.",
        title: null,
        annotations: { readOnly: true, destructive: null },
        inputSchema: {
          type: "object",
          properties: { text: { type: "string" } },
          required: ["text"],
          additionalProperties: false,
        },
      },
    ]);
    const result = await session.callTool("echo", { text: "hello" }, signal());
    expect(result).toEqual({ content: [{ type: "text", text: "hello" }] });
    await session.close();

    const posts = server.requests.filter((request) => request.method === "POST");
    expect(posts.map((request) => request.rpcMethod ?? "response")).toEqual([
      "initialize",
      "notifications/initialized",
      "tools/list",
      "tools/call",
    ]);
    const initialize = posts[0];
    expect(initialize?.headers["authorization"]).toBe("Bearer test-token");
    expect(initialize?.headers["x-workspace"]).toBe("ws-1");
    expect(initialize?.headers["content-type"]).toBe("application/json");
    expect(initialize?.headers["accept"]).toBe("application/json, text/event-stream");
    expect(initialize?.headers["mcp-protocol-version"]).toBeUndefined();
    expect(initialize?.headers["mcp-session-id"]).toBeUndefined();
    expect(initialize?.body).toMatchObject({
      jsonrpc: "2.0",
      method: "initialize",
      params: {
        protocolVersion: "2025-11-25",
        capabilities: {},
        clientInfo: { name: "taps", version: "0.0.1" },
      },
    });
    for (const later of posts.slice(1)) {
      expect(later.headers["mcp-protocol-version"]).toBe("2025-11-25");
    }
    expect(posts[3]?.body).toMatchObject({
      method: "tools/call",
      params: { name: "echo", arguments: { text: "hello" } },
    });
  });

  test("uses the negotiated version and skips tools/list when capabilities.tools is absent", async () => {
    const server = mock({ protocolVersion: "2024-11-05", capabilitiesTools: false });
    const session = makeSession(server.url);
    await session.initialize(signal());
    expect(await session.listTools(signal())).toEqual([]);
    const posts = server.requests.filter((request) => request.method === "POST");
    expect(posts.map((request) => request.rpcMethod)).toEqual(["initialize", "notifications/initialized"]);
    expect(posts[1]?.headers["mcp-protocol-version"]).toBe("2024-11-05");
  });

  test("rejects an unsupported protocol version as a protocol error", async () => {
    const server = mock({ protocolVersion: "2026-07-28" });
    const session = makeSession(server.url);
    await expectMcpError(session.initialize(signal()), "protocol");
  });

  test("reads split SSE streams with CRLF, comments, notifications, ping and multi-line data", async () => {
    const server = mock({
      mode: "sse",
      sessions: true,
      sse: {
        chunked: true,
        crlf: true,
        comment: true,
        notification: true,
        ping: true,
        multiLine: true,
      },
    });
    const session = makeSession(server.url);
    await session.initialize(signal());
    expect(await session.listTools(signal())).toHaveLength(1);
    const result = await session.callTool("echo", { text: "sse" }, signal());
    expect(result).toEqual({ content: [{ type: "text", text: "sse" }] });
    const posts = server.requests.filter((request) => request.method === "POST");
    const initialize = posts.find((request) => request.rpcMethod === "initialize");
    expect(initialize?.headers["mcp-session-id"]).toBeUndefined();
    for (const later of posts.filter((request) => request.rpcMethod !== "initialize")) {
      if (later.rpcMethod === "notifications/initialized" || later.rpcMethod === "tools/list" || later.rpcMethod === "tools/call") {
        expect(later.headers["mcp-session-id"]).toBe("session-1");
        expect(later.headers["mcp-protocol-version"]).toBe("2025-11-25");
      }
    }
    const replies = posts.filter((request) => request.rpcMethod === undefined && typeof request.body === "object" && request.body !== null && "id" in request.body);
    const pingReply = replies.find((request) => (request.body as Record<string, unknown>)["id"] === "server-ping");
    expect(pingReply?.body).toEqual({ jsonrpc: "2.0", id: "server-ping", result: {} });
  });

  test("follows pagination, stops at the page and tool limits and refuses a repeated cursor", async () => {
    const tools = Array.from({ length: 5 }, (_, i) => ({
      name: `t${i + 1}`,
      description: `Tool ${i + 1}`,
      inputSchema: { type: "object", properties: {} },
    }));
    const server = mock({ tools, pageSize: 2 });
    const session = makeSession(server.url);
    await session.initialize(signal());
    expect((await session.listTools(signal())).map((tool) => tool.name)).toEqual(["t1", "t2", "t3", "t4", "t5"]);
    const listRequests = server.requests.filter((request) => request.rpcMethod === "tools/list");
    expect(listRequests).toHaveLength(3);
    expect(listRequests.map((request) => (request.body as { params?: { cursor?: string } }).params?.cursor)).toEqual([
      undefined,
      "2",
      "4",
    ]);

    const repeated = mock({ repeatCursor: true });
    const badSession = makeSession(repeated.url);
    await badSession.initialize(signal());
    await expectMcpError(badSession.listTools(signal()), "protocol");

    const manyTools = Array.from({ length: 140 }, (_, i) => ({ name: `tool_${i}`, inputSchema: { type: "object" } }));
    const many = mock({ tools: manyTools, pageSize: 50 });
    const capped = makeSession(many.url);
    await capped.initialize(signal());
    expect(await capped.listTools(signal())).toHaveLength(128);
  });

  test("skips invalid tools, duplicate names and oversized or missing schemas", async () => {
    const server = mock({
      tools: [
        { name: "", inputSchema: { type: "object" } },
        { name: "good", description: "ok", inputSchema: { type: "object" } },
        { name: "good", description: "duplicate", inputSchema: { type: "object" } },
        { name: "missingSchema" },
        { name: "wrongSchema", inputSchema: { type: "array" } },
        { name: "hugeSchema", inputSchema: { type: "object", padding: "x".repeat(17000) } },
        { name: "x".repeat(201), inputSchema: { type: "object" } },
        { name: "longDescription", description: "d".repeat(2000), inputSchema: { type: "object" } },
      ],
    });
    const session = makeSession(server.url);
    await session.initialize(signal());
    const tools = await session.listTools(signal());
    expect(tools.map((tool) => tool.name)).toEqual(["good", "missingSchema", "longDescription"]);
    expect(tools[1]?.inputSchema).toEqual({ type: "object", properties: {} });
    expect(tools[2]?.description).toHaveLength(1024);
  });

  test("maps 401 to auth and a 500 on tools/call to one unreachable attempt", async () => {
    const unauthorized = mock({ requiredHeader: { name: "x-key", value: "right" } });
    const session = makeSession(unauthorized.url, { headers: { "X-Key": "wrong" } });
    await expectMcpError(session.initialize(signal()), "auth");

    const server = mock({
      override(message) {
        if (message["method"] === "tools/call") {
          return Response.json({ error: "server failed" }, { status: 500 });
        }
        return undefined;
      },
    });
    const working = makeSession(server.url);
    await working.initialize(signal());
    await expectMcpError(working.callTool("echo", { text: "x" }, signal()), "unreachable");
    expect(server.requests.filter((request) => request.rpcMethod === "tools/call")).toHaveLength(1);

    const rpcServer = mock({
      override(message) {
        if (message["method"] === "tools/call") {
          return Response.json(
            { jsonrpc: "2.0", id: message["id"], error: { code: -32001, message: "bad tool" } },
            { status: 500 },
          );
        }
        return undefined;
      },
    });
    const rpcSession = makeSession(rpcServer.url);
    await rpcSession.initialize(signal());
    const rpc = await expectMcpError(rpcSession.callTool("echo", { text: "x" }, signal()), "rpc");
    expect(rpc.rpcCode).toBe(-32001);
    expect(rpc.detail).toBe("bad tool");
  });

  test("does not follow redirects", async () => {
    const second = mock();
    const first = mock({
      override(message) {
        if (message["method"] === "initialize") {
          return new Response(null, { status: 302, headers: { Location: second.url } });
        }
        return undefined;
      },
    });
    const session = makeSession(first.url);
    await expectMcpError(session.initialize(signal()), "protocol");
    expect(first.requests).toHaveLength(1);
    expect(second.requests).toHaveLength(0);
  });

  test("refuses oversized JSON and SSE responses and oversized declared lengths", async () => {
    const big = "x".repeat(3000);
    const jsonServer = mock({
      callTool: () => ({ content: [{ type: "text", text: big }] }),
    });
    const jsonSession = makeSession(jsonServer.url, { maxResponseBytes: 600 });
    await jsonSession.initialize(signal());
    await expectMcpError(jsonSession.callTool("echo", { text: "big" }, signal()), "too_large");

    const declaredServer = mock({
      override(message) {
        if (message["method"] === "tools/call") {
          const text = JSON.stringify({ jsonrpc: "2.0", id: message["id"], result: { content: [] } });
          return new Response(text.padEnd(5000, " "), {
            headers: { "Content-Type": "application/json", "Content-Length": "5000" },
          });
        }
        return undefined;
      },
    });
    const declaredSession = makeSession(declaredServer.url, { maxResponseBytes: 600 });
    await declaredSession.initialize(signal());
    await expectMcpError(declaredSession.callTool("echo", { text: "x" }, signal()), "too_large");

    const sseServer = mock({
      mode: "sse",
      sse: { chunked: true },
      callTool: () => ({ content: [{ type: "text", text: big }] }),
    });
    const sseSession = makeSession(sseServer.url, { maxResponseBytes: 600 });
    await sseSession.initialize(signal());
    await expectMcpError(sseSession.callTool("echo", { text: "big" }, signal()), "too_large");
  });

  test("times out a tools/call and sends notifications/cancelled", async () => {
    const server = mock({
      delayFor(message) {
        return message["method"] === "tools/call" ? 500 : 0;
      },
    });
    const session = makeSession(server.url, { timeoutMs: 80 });
    await session.initialize(signal());
    await session.listTools(signal());
    await expectMcpError(session.callTool("echo", { text: "slow" }, signal()), "timeout");
    await Bun.sleep(50);
    const call = server.requests.find((request) => request.rpcMethod === "tools/call");
    const callId = (call?.body as { id?: number } | null)?.id;
    expect(typeof callId).toBe("number");
    const cancelled = server.requests.find((request) => request.rpcMethod === "notifications/cancelled");
    expect(cancelled?.body).toMatchObject({
      params: { requestId: callId },
    });
    expect(typeof (cancelled?.body as { params?: { reason?: string } } | null)?.params?.reason).toBe("string");
  });

  test("sends DELETE with the session id on close", async () => {
    const server = mock({ sessions: true });
    const session = makeSession(server.url);
    await session.initialize(signal());
    await session.close();
    await session.close();
    const deletes = server.requests.filter((request) => request.method === "DELETE");
    expect(deletes).toHaveLength(1);
    expect(deletes[0]?.headers["mcp-session-id"]).toBe("session-1");
    expect(deletes[0]?.headers["mcp-protocol-version"]).toBe("2025-11-25");
  });

  test("reconnects once on an expired session and repeats the call once", async () => {
    const server = mock({ sessions: true });
    const manager = makeManager(server.url);
    const toolset = await manager.prepare(signal());
    expect(toolset.has("mcp__mcp__echo")).toBe(true);
    const first = await toolset.call("mcp__mcp__echo", JSON.stringify({ text: "one" }), signal());
    expect(first).toMatchObject({ valid: true, ok: true, output: "one" });

    server.expireSession();
    const second = await toolset.call("mcp__mcp__echo", JSON.stringify({ text: "two" }), signal());
    expect(second).toMatchObject({ valid: true, ok: true, output: "two" });
    const posts = server.requests.filter((request) => request.method === "POST");
    expect(posts.filter((request) => request.rpcMethod === "initialize")).toHaveLength(2);
    expect(posts.filter((request) => request.rpcMethod === "tools/call")).toHaveLength(3);
    const calls = posts.filter((request) => request.rpcMethod === "tools/call");
    expect(calls.at(-1)?.headers["mcp-session-id"]).toBe("session-2");
  });
});
