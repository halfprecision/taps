import type { Server } from "bun";
import { join } from "node:path";
import { writeBunScript } from "./fake-cli.ts";

export interface RecordedMcpRequest {
  readonly method: string;
  readonly path: string;
  readonly headers: Record<string, string>;
  readonly body: unknown;
  readonly rpcMethod?: string;
  readonly rpcId?: unknown;
  readonly toolName?: string;
}

export interface MockSseOptions {
  readonly chunked?: boolean;
  readonly crlf?: boolean;
  readonly comment?: boolean;
  readonly notification?: boolean;
  readonly ping?: boolean;
  readonly multiLine?: boolean;
}

export interface MockMcpOptions {
  readonly mode?: "json" | "sse";
  readonly sessions?: boolean;
  readonly requiredHeader?: { readonly name: string; readonly value: string };
  readonly tools?: readonly unknown[];
  readonly pageSize?: number;
  readonly repeatCursor?: boolean;
  readonly capabilitiesTools?: boolean;
  readonly protocolVersion?: string;
  readonly initializeResult?: Record<string, unknown>;
  readonly sse?: MockSseOptions;
  readonly delayMs?: number;
  readonly delayFor?: (message: Record<string, unknown>) => number;
  readonly callTool?: (name: string, args: Record<string, unknown>, request: RecordedMcpRequest) => unknown;
  readonly override?: (
    message: Record<string, unknown>,
    request: RecordedMcpRequest,
  ) => Response | undefined | Promise<Response | undefined>;
}

export interface MockMcp {
  readonly server: Server<undefined>;
  readonly url: string;
  readonly requests: RecordedMcpRequest[];
  expireSession(): void;
  stop(): Promise<void>;
}

const DEFAULT_TOOLS: readonly unknown[] = [
  {
    name: "echo",
    description: "Echo text back.",
    annotations: { readOnlyHint: true },
    inputSchema: {
      type: "object",
      properties: { text: { type: "string" } },
      required: ["text"],
      additionalProperties: false,
    },
  },
];

function sseResponse(
  response: Record<string, unknown>,
  sse: MockSseOptions,
): Response {
  const encoder = new TextEncoder();
  const lineEnd = sse.crlf === true ? "\r\n" : "\n";
  const events: string[] = [];
  if (sse.comment === true) events.push(`: hello${lineEnd}${lineEnd}`);
  if (sse.notification === true) {
    events.push(
      `data: ${JSON.stringify({ jsonrpc: "2.0", method: "notifications/message", params: { level: "info" } })}${lineEnd}${lineEnd}`,
    );
  }
  if (sse.ping === true) {
    events.push(`data: ${JSON.stringify({ jsonrpc: "2.0", id: "server-ping", method: "ping" })}${lineEnd}${lineEnd}`);
  }
  events.push(`event: message${lineEnd}`);
  if (sse.multiLine === true) {
    const text = JSON.stringify(response);
    events.push(`data: ${text.slice(0, 1)}${lineEnd}`);
    events.push(`data: ${text.slice(1)}${lineEnd}${lineEnd}`);
  } else {
    events.push(`data: ${JSON.stringify(response)}${lineEnd}${lineEnd}`);
  }
  if (sse.chunked !== true) {
    return new Response(events.join(""), {
      headers: { "Content-Type": "text/event-stream; charset=utf-8" },
    });
  }
  const full = `\uFEFF${events.join("")}`;
  const stream = new ReadableStream<Uint8Array>({
    async start(controller) {
      const step = 7;
      for (let index = 0; index < full.length; index += step) {
        controller.enqueue(encoder.encode(full.slice(index, index + step)));
        await Bun.sleep(1);
      }
      controller.close();
    },
  });
  return new Response(stream, {
    headers: { "Content-Type": "text/event-stream" },
  });
}

export function startMockMcp(options: MockMcpOptions = {}): MockMcp {
  const requests: RecordedMcpRequest[] = [];
  const tools = options.tools ?? DEFAULT_TOOLS;
  let sessionCounter = 0;
  let validSessionId: string | null = null;
  const delay = async (message: Record<string, unknown>, request: Request): Promise<void> => {
    const ms = options.delayFor !== undefined ? options.delayFor(message) : (options.delayMs ?? 0);
    if (ms <= 0) return;
    await new Promise<void>((resolve) => {
      const timer = setTimeout(resolve, ms);
      request.signal.addEventListener(
        "abort",
        () => {
          clearTimeout(timer);
          resolve();
        },
        { once: true },
      );
    });
  };

  const responseFor = (message: Record<string, unknown>): Record<string, unknown> | null => {
    const id = message["id"];
    const method = message["method"];
    if (typeof method !== "string" || id === undefined) return null;
    const params = typeof message["params"] === "object" && message["params"] !== null
      ? (message["params"] as Record<string, unknown>)
      : {};
    if (method === "initialize") {
      const capabilities = options.capabilitiesTools === false ? {} : { tools: {} };
      return {
        jsonrpc: "2.0",
        id,
        result: options.initializeResult ?? {
          protocolVersion: options.protocolVersion ?? "2025-11-25",
          capabilities,
          serverInfo: { name: "mock-mcp", version: "1.0" },
        },
      };
    }
    if (method === "tools/list") {
      const cursor = typeof params["cursor"] === "string" ? params["cursor"] : null;
      if (options.repeatCursor === true) {
        return {
          jsonrpc: "2.0",
          id,
          result: { tools: tools.slice(0, 1), nextCursor: "same" },
        };
      }
      if (options.pageSize !== undefined) {
        const start = cursor === null ? 0 : Number(cursor);
        const page = tools.slice(start, start + options.pageSize);
        const next = start + options.pageSize < tools.length ? String(start + options.pageSize) : undefined;
        return {
          jsonrpc: "2.0",
          id,
          result: next === undefined ? { tools: page } : { tools: page, nextCursor: next },
        };
      }
      return { jsonrpc: "2.0", id, result: { tools: [...tools] } };
    }
    if (method === "tools/call") {
      const name = typeof params["name"] === "string" ? params["name"] : "";
      const args = typeof params["arguments"] === "object" && params["arguments"] !== null
        ? (params["arguments"] as Record<string, unknown>)
        : {};
      const result = options.callTool === undefined
        ? { content: [{ type: "text", text: typeof args["text"] === "string" ? args["text"] : "ok" }] }
        : options.callTool(name, args, {
            method: "POST",
            path: "/mcp",
            headers: {},
            body: message,
          });
      return { jsonrpc: "2.0", id, result };
    }
    return {
      jsonrpc: "2.0",
      id,
      error: { code: -32601, message: "Method not found." },
    };
  };

  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request) {
      const url = new URL(request.url);
      const headers: Record<string, string> = {};
      for (const [key, value] of request.headers.entries()) headers[key.toLowerCase()] = value;
      let body: unknown = null;
      if (request.method === "POST") {
        try {
          body = await request.json();
        } catch {
          body = null;
        }
      }
      const record: RecordedMcpRequest = {
        method: request.method,
        path: url.pathname,
        headers,
        body,
        ...(typeof body === "object" &&
        body !== null &&
        typeof (body as Record<string, unknown>)["method"] === "string"
          ? { rpcMethod: (body as Record<string, unknown>)["method"] as string }
          : {}),
        ...(typeof body === "object" && body !== null && "id" in body
          ? { rpcId: (body as Record<string, unknown>)["id"] }
          : {}),
        ...(typeof body === "object" &&
        body !== null &&
        (body as Record<string, unknown>)["method"] === "tools/call"
          ? {
              toolName:
                typeof (((body as Record<string, unknown>)["params"] as Record<string, unknown> | undefined)?.["name"]) ===
                "string"
                  ? ((((body as Record<string, unknown>)["params"] as Record<string, unknown>)["name"]) as string)
                  : "",
            }
          : {}),
      };
      requests.push(record);

      if (options.requiredHeader !== undefined) {
        const value = request.headers.get(options.requiredHeader.name);
        if (value !== options.requiredHeader.value) {
          return Response.json({ error: "unauthorized" }, { status: 401 });
        }
      }
      if (request.method === "DELETE") {
        if (options.sessions === true) {
          const sid = request.headers.get("mcp-session-id");
          if (sid !== validSessionId) return new Response(null, { status: 404 });
        }
        return new Response(null, { status: 204 });
      }
      if (request.method !== "POST") return new Response(null, { status: 405 });

      if (typeof body !== "object" || body === null || Array.isArray(body)) {
        return new Response(null, { status: 400 });
      }
      const message = body as Record<string, unknown>;
      if (options.override !== undefined) {
        const custom = await options.override(message, record);
        if (custom !== undefined) return custom;
      }
      const method = message["method"];
      const hasId = message["id"] !== undefined;
      if (typeof method !== "string" || !hasId) {
        return new Response(null, { status: 202 });
      }

      if (options.sessions === true) {
        if (method === "initialize") {
          sessionCounter += 1;
          validSessionId = `session-${sessionCounter}`;
        } else {
          const sent = request.headers.get("mcp-session-id");
          if (sent === null) return new Response(null, { status: 400 });
          if (sent !== validSessionId) return new Response(null, { status: 404 });
        }
      }

      await delay(message, request);
      if (request.signal.aborted) return new Response(null, { status: 499 });
      const response = responseFor(message);
      if (response === null) return new Response(null, { status: 202 });
      const responseHeaders: Record<string, string> = {};
      if (options.sessions === true && method === "initialize" && validSessionId !== null) {
        responseHeaders["Mcp-Session-Id"] = validSessionId;
      }
      if (options.mode === "sse") {
        const sse = sseResponse(response, options.sse ?? {});
        for (const [key, value] of Object.entries(responseHeaders)) sse.headers.set(key, value);
        return sse;
      }
      return Response.json(response, { headers: responseHeaders });
    },
  });
  return {
    server,
    url: `http://127.0.0.1:${server.port}/mcp`,
    requests,
    expireSession() {
      validSessionId = null;
    },
    stop() {
      return server.stop(true).then(() => {});
    },
  };
}

export interface FakeStdioMcpOptions {
  readonly dir: string;
  readonly name?: string;
  readonly pidFile: string;
  readonly grandchildPidFile?: string;
  readonly banner?: string;
  readonly ignoreSigterm?: boolean;
  readonly ignoreStdinEnd?: boolean;
  readonly pingAfterInitialize?: boolean;
  readonly exitOnCall?: boolean;
  readonly callDelayMs?: number;
  readonly callText?: string;
  readonly envDumpFile?: string;
  readonly requestLogFile?: string;
  readonly tools?: readonly unknown[];
}

/** Writes a Bun script that speaks newline-delimited JSON MCP over stdio. */
export function writeFakeMcpStdio(options: FakeStdioMcpOptions): string {
  const tools = options.tools ?? [
    {
      name: "echo",
      description: "Echo text back.",
      annotations: { readOnlyHint: true },
      inputSchema: {
        type: "object",
        properties: { text: { type: "string" } },
        required: ["text"],
        additionalProperties: false,
      },
    },
  ];
  const body = `
import { appendFileSync, writeFileSync } from "node:fs";
const pidFile = ${JSON.stringify(options.pidFile)};
const grandchildPidFile = ${JSON.stringify(options.grandchildPidFile ?? "")};
const banner = ${JSON.stringify(options.banner ?? "")};
const ignoreSigterm = ${options.ignoreSigterm === true ? "true" : "false"};
const ignoreStdinEnd = ${options.ignoreStdinEnd === true ? "true" : "false"};
const pingAfterInitialize = ${options.pingAfterInitialize === true ? "true" : "false"};
const exitOnCall = ${options.exitOnCall === true ? "true" : "false"};
const callDelayMs = ${options.callDelayMs ?? 0};
const callText = ${JSON.stringify(options.callText ?? "stdio-ok")};
const envDumpFile = ${JSON.stringify(options.envDumpFile ?? "")};
const requestLogFile = ${JSON.stringify(options.requestLogFile ?? "")};
const tools = ${JSON.stringify(tools)};

writeFileSync(pidFile, String(process.pid));
${options.envDumpFile === undefined ? "" : `writeFileSync(envDumpFile, JSON.stringify(process.env));`}
${options.grandchildPidFile === undefined ? "" : `Bun.spawn([process.execPath, "-e", ${JSON.stringify(
    `const fs = require("node:fs"); fs.writeFileSync(${JSON.stringify(options.grandchildPidFile)}, String(process.pid)); ${options.ignoreSigterm === true ? 'process.on("SIGTERM", () => {});' : ""} setInterval(() => {}, 1000);`,
  )}], { stdin: "ignore", stdout: "ignore", stderr: "ignore" });`}
if (ignoreSigterm) process.on("SIGTERM", () => {});
if (banner !== "") process.stdout.write(banner + "\\n");

function send(message) {
  process.stdout.write(JSON.stringify(message) + "\\n");
}

let buffer = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buffer += chunk;
  let index;
  while ((index = buffer.indexOf("\\n")) !== -1) {
    const line = buffer.slice(0, index);
    buffer = buffer.slice(index + 1);
    if (requestLogFile !== "") appendFileSync(requestLogFile, line + "\\n");
    if (line.trim() === "") continue;
    let message;
    try { message = JSON.parse(line); } catch { continue; }
    void handle(message);
  }
});
if (!ignoreStdinEnd) process.stdin.on("end", () => process.exit(0));
else setInterval(() => {}, 1000);
process.stdin.on("error", () => {});

async function handle(message) {
  const id = message.id;
  const method = message.method;
  if (typeof method !== "string" || id === undefined) return;
  if (method === "initialize") {
    send({ jsonrpc: "2.0", id, result: { protocolVersion: message.params?.protocolVersion ?? "2025-11-25", capabilities: { tools: {} }, serverInfo: { name: "fake-mcp", version: "1.0" } } });
    if (pingAfterInitialize) send({ jsonrpc: "2.0", id: "srv-ping", method: "ping" });
    return;
  }
  if (method === "tools/list") {
    send({ jsonrpc: "2.0", id, result: { tools } });
    return;
  }
  if (method === "tools/call") {
    if (exitOnCall) {
      process.exit(1);
    }
    if (callDelayMs > 0) await new Promise((resolve) => setTimeout(resolve, callDelayMs));
    send({ jsonrpc: "2.0", id, result: { content: [{ type: "text", text: callText }] } });
    return;
  }
  if (method === "ping") {
    send({ jsonrpc: "2.0", id, result: {} });
    return;
  }
  send({ jsonrpc: "2.0", id, error: { code: -32601, message: "Method not found." } });
}
`;
  return writeBunScript(options.dir, options.name ?? "fake-mcp.ts", body);
}

export function processExists(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return (error as NodeJS.ErrnoException).code !== "ESRCH";
  }
}

export async function waitForFile(path: string, timeoutMs = 3000): Promise<string> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      return await Bun.file(path).text();
    } catch {
      await Bun.sleep(10);
    }
  }
  throw new Error(`file did not appear: ${path}`);
}

export async function waitForGone(pid: number, timeoutMs = 3000): Promise<boolean> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (!processExists(pid)) return true;
    await Bun.sleep(20);
  }
  return !processExists(pid);
}

export function joinPath(...parts: readonly string[]): string {
  return join(...parts);
}
