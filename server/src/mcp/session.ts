import { SERVER_VERSION } from "../api/health.ts";
import { isRecord, parseJsonObject, type JsonObject } from "../domain/blocks.ts";
import { McpError, wellFormedSlice } from "./errors.ts";

export const MCP_PROTOCOL_VERSION = "2025-11-25";
export const SUPPORTED_PROTOCOL_VERSIONS: readonly string[] = [
  "2025-11-25",
  "2025-06-18",
  "2025-03-26",
  "2024-11-05",
];
export const MAX_TOOL_PAGES = 20;
export const MAX_TOOLS = 128;
export const MAX_TOOL_DESCRIPTION = 1024;
export const MAX_TOOL_SCHEMA_BYTES = 16 * 1024;
export const MAX_TOOL_NAME_LENGTH = 200;
export const DEFAULT_REQUEST_TIMEOUT_MS = 60_000;

export interface JsonRpcRequest {
  readonly jsonrpc: "2.0";
  readonly id: number;
  readonly method: string;
  readonly params?: JsonObject;
}

export interface JsonRpcNotification {
  readonly jsonrpc: "2.0";
  readonly method: string;
  readonly params?: JsonObject;
}

export interface JsonRpcErrorShape {
  readonly code: number;
  readonly message: string;
}

export interface JsonRpcServerResponse {
  readonly jsonrpc: "2.0";
  readonly id: number | string;
  readonly result?: JsonObject;
  readonly error?: JsonRpcErrorShape;
}

export interface McpTransport {
  request(message: JsonRpcRequest, signal: AbortSignal): Promise<unknown>;
  notify(message: JsonRpcNotification, signal?: AbortSignal): Promise<void>;
  respond(message: JsonRpcServerResponse): Promise<void>;
  setProtocolVersion(version: string): void;
  close(): Promise<void>;
  onClosed: (() => void) | undefined;
}

export interface McpTool {
  readonly name: string;
  readonly description: string;
  readonly inputSchema: JsonObject;
  readonly title: string | null;
  readonly annotations: {
    readonly readOnly: boolean | null;
    readonly destructive: boolean | null;
  };
}

export interface McpSessionOptions {
  readonly timeoutMs?: number | undefined;
  /** Limit for each request that is not a tool call; defaults to timeoutMs. */
  readonly handshakeTimeoutMs?: number | undefined;
  readonly onClosed?: (() => void) | undefined;
}

export type IncomingMessage =
  | { readonly kind: "response"; readonly id: number | string; readonly result: unknown; readonly hasResult: boolean; readonly error: JsonRpcErrorShape | null }
  | { readonly kind: "server_request"; readonly id: number | string; readonly method: string }
  | { readonly kind: "notification" }
  | { readonly kind: "invalid" };

/** Validates one parsed JSON value as a JSON-RPC message from the server. */
export function parseIncomingMessage(value: unknown): IncomingMessage {
  if (!isRecord(value) || value["jsonrpc"] !== "2.0") return { kind: "invalid" };
  const method = value["method"];
  if (typeof method === "string") {
    const id = value["id"];
    if (id === undefined) return { kind: "notification" };
    if (typeof id === "string" || (typeof id === "number" && Number.isFinite(id))) {
      return { kind: "server_request", id, method };
    }
    return { kind: "invalid" };
  }
  const id = value["id"];
  if (typeof id !== "string" && !(typeof id === "number" && Number.isFinite(id))) return { kind: "invalid" };
  const hasError = Object.prototype.hasOwnProperty.call(value, "error");
  const hasResult = Object.prototype.hasOwnProperty.call(value, "result");
  if (hasError === hasResult) return { kind: "invalid" };
  if (hasError) {
    const error = value["error"];
    if (!isRecord(error)) return { kind: "invalid" };
    const code = error["code"];
    const message = error["message"];
    if (typeof code !== "number" || !Number.isFinite(code) || typeof message !== "string") {
      return { kind: "invalid" };
    }
    return { kind: "response", id, result: undefined, hasResult: false, error: { code, message } };
  }
  return { kind: "response", id, result: value["result"], hasResult: true, error: null };
}

/** The reply to a request started by the server: ping gets {}, everything else -32601. */
export function serverRequestResponse(request: { readonly id: number | string; readonly method: string }): JsonRpcServerResponse {
  if (request.method === "ping") {
    return { jsonrpc: "2.0", id: request.id, result: {} };
  }
  return {
    jsonrpc: "2.0",
    id: request.id,
    error: { code: -32601, message: "Method not found." },
  };
}

function isToolsCapability(value: unknown): boolean {
  return isRecord(value) && Object.prototype.hasOwnProperty.call(value, "tools");
}

/**
 * One MCP session over a transport: initialize, tools/list and tools/call.
 * Request ids, timeouts, cancellation and JSON-RPC envelope checks live here.
 */
export class McpSession {
  private readonly transport: McpTransport;
  private readonly timeoutMs: number;
  private readonly handshakeTimeoutMs: number;
  private readonly onClosed: (() => void) | undefined;
  private nextId = 1;
  private closed = false;
  private closePromise: Promise<void> | null = null;
  private toolsSupported = false;
  private initialized = false;
  private activeRequests = 0;
  private idleCallback: (() => void) | null = null;

  constructor(transport: McpTransport, options: McpSessionOptions = {}) {
    this.transport = transport;
    this.timeoutMs = options.timeoutMs ?? DEFAULT_REQUEST_TIMEOUT_MS;
    this.handshakeTimeoutMs = options.handshakeTimeoutMs ?? this.timeoutMs;
    this.onClosed = options.onClosed;
    transport.onClosed = () => {
      if (this.closed) return;
      this.closed = true;
      this.onClosed?.();
    };
  }

  async initialize(signal: AbortSignal): Promise<void> {
    if (this.closed) throw new McpError("closed");
    const result = await this.request(
      "initialize",
      {
        protocolVersion: MCP_PROTOCOL_VERSION,
        capabilities: {},
        clientInfo: { name: "taps", version: SERVER_VERSION },
      },
      signal,
      false,
    );
    if (!isRecord(result)) throw new McpError("protocol");
    const version = result["protocolVersion"];
    if (typeof version !== "string" || !SUPPORTED_PROTOCOL_VERSIONS.includes(version)) {
      throw new McpError("protocol");
    }
    const capabilities = result["capabilities"];
    if (capabilities !== undefined && !isRecord(capabilities)) throw new McpError("protocol");
    this.toolsSupported = isToolsCapability(capabilities);
    this.transport.setProtocolVersion(version);
    await this.sendNotification("notifications/initialized", undefined, signal);
    this.initialized = true;
  }

  async listTools(signal: AbortSignal): Promise<McpTool[]> {
    if (this.closed) throw new McpError("closed");
    if (!this.initialized) throw new McpError("protocol");
    if (!this.toolsSupported) return [];
    const tools: McpTool[] = [];
    const seenNames = new Set<string>();
    const seenCursors = new Set<string>();
    let cursor: string | undefined;
    for (let page = 0; page < MAX_TOOL_PAGES && tools.length < MAX_TOOLS; page += 1) {
      const params: JsonObject = cursor === undefined ? {} : { cursor };
      const result = await this.request("tools/list", params, signal, false);
      if (!isRecord(result)) throw new McpError("protocol");
      const rawTools = result["tools"];
      if (!Array.isArray(rawTools)) throw new McpError("protocol");
      for (const raw of rawTools) {
        if (tools.length >= MAX_TOOLS) break;
        const tool = parseTool(raw, seenNames);
        if (tool !== null) {
          tools.push(tool);
          seenNames.add(tool.name);
        }
      }
      const rawNext = result["nextCursor"];
      if (rawNext === undefined || rawNext === null || rawNext === "") break;
      if (typeof rawNext !== "string") throw new McpError("protocol");
      if (seenCursors.has(rawNext)) throw new McpError("protocol");
      seenCursors.add(rawNext);
      cursor = rawNext;
    }
    return tools;
  }

  async callTool(name: string, args: JsonObject, signal: AbortSignal): Promise<JsonObject> {
    if (this.closed) throw new McpError("closed");
    const result = await this.request("tools/call", { name, arguments: args }, signal, true);
    if (!isRecord(result)) throw new McpError("protocol");
    return result as unknown as JsonObject;
  }

  async close(): Promise<void> {
    if (this.closePromise !== null) return this.closePromise;
    this.closed = true;
    this.closePromise = this.transport.close().catch(() => {});
    return this.closePromise;
  }

  /** Runs the callback once no request is waiting for an answer. */
  whenIdle(callback: () => void): void {
    if (this.activeRequests === 0) callback();
    else this.idleCallback = callback;
  }

  private sendCancelled(requestId: number, reason: string): void {
    // Best effort: never wait and never fail the caller because of it.
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 1000);
    void this.transport
      .notify(
        {
          jsonrpc: "2.0",
          method: "notifications/cancelled",
          params: { requestId, reason },
        },
        controller.signal,
      )
      .catch(() => {})
      .finally(() => clearTimeout(timer));
  }

  private async sendNotification(
    method: string,
    params: JsonObject | undefined,
    signal: AbortSignal,
  ): Promise<void> {
    if (this.closed) throw new McpError("closed");
    if (signal.aborted) throw new McpError("aborted");
    const message: JsonRpcNotification =
      params === undefined ? { jsonrpc: "2.0", method } : { jsonrpc: "2.0", method, params };
    const controller = new AbortController();
    let fired = false;
    let stoppedBy: "timeout" | "aborted" | null = null;
    let rejectStop: (error: McpError) => void = () => {};
    const stop = new Promise<never>((_, reject) => {
      rejectStop = reject;
    });
    const fire = (kind: "timeout" | "aborted"): void => {
      if (fired) return;
      fired = true;
      stoppedBy = kind;
      controller.abort();
      rejectStop(new McpError(kind));
    };
    const onAbort = (): void => fire("aborted");
    signal.addEventListener("abort", onAbort, { once: true });
    const timer =
      this.handshakeTimeoutMs > 0 ? setTimeout(() => fire("timeout"), this.handshakeTimeoutMs) : undefined;
    try {
      const sent = this.transport.notify(message, controller.signal);
      await Promise.race([sent, stop]);
    } catch (error) {
      if (stoppedBy !== null) throw new McpError(stoppedBy);
      throw error;
    } finally {
      if (timer !== undefined) clearTimeout(timer);
      signal.removeEventListener("abort", onAbort);
    }
  }

  private async request(
    method: string,
    params: JsonObject,
    signal: AbortSignal,
    cancelOnStop: boolean,
  ): Promise<unknown> {
    if (this.closed) throw new McpError("closed");
    const id = this.nextId;
    this.nextId += 1;
    const message: JsonRpcRequest = { jsonrpc: "2.0", id, method, params };
    if (signal.aborted) {
      if (cancelOnStop) this.sendCancelled(id, "The call was stopped.");
      throw new McpError("aborted");
    }
    const controller = new AbortController();
    let fired = false;
    let stoppedBy: "timeout" | "aborted" | null = null;
    let rejectStop: (error: McpError) => void = () => {};
    const stop = new Promise<never>((_, reject) => {
      rejectStop = reject;
    });
    const fire = (kind: "timeout" | "aborted"): void => {
      if (fired) return;
      fired = true;
      stoppedBy = kind;
      controller.abort();
      rejectStop(new McpError(kind));
    };
    const onAbort = (): void => fire("aborted");
    signal.addEventListener("abort", onAbort, { once: true });
    const timeoutMs = cancelOnStop ? this.timeoutMs : this.handshakeTimeoutMs;
    const timer = timeoutMs > 0 ? setTimeout(() => fire("timeout"), timeoutMs) : undefined;
    this.activeRequests += 1;
    try {
      const pending = this.transport.request(message, controller.signal);
      const result = await Promise.race([pending, stop]);
      return result;
    } catch (error) {
      if (stoppedBy === "timeout") {
        if (cancelOnStop) this.sendCancelled(id, "The connector did not answer in time.");
        throw new McpError("timeout");
      }
      if (stoppedBy === "aborted" || signal.aborted) {
        if (cancelOnStop) this.sendCancelled(id, "The call was stopped.");
        throw new McpError("aborted");
      }
      if (cancelOnStop && error instanceof McpError) {
        if (error.code === "timeout") this.sendCancelled(id, "The connector did not answer in time.");
        else if (error.code === "aborted") this.sendCancelled(id, "The call was stopped.");
      }
      throw error;
    } finally {
      if (timer !== undefined) clearTimeout(timer);
      signal.removeEventListener("abort", onAbort);
      this.activeRequests -= 1;
      if (this.activeRequests === 0 && this.idleCallback !== null) {
        const callback = this.idleCallback;
        this.idleCallback = null;
        callback();
      }
    }
  }
}

function parseTool(raw: unknown, seenNames: ReadonlySet<string>): McpTool | null {
  if (!isRecord(raw)) return null;
  const name = raw["name"];
  if (typeof name !== "string" || name.length < 1 || name.length > MAX_TOOL_NAME_LENGTH) return null;
  if (seenNames.has(name)) return null;
  const rawDescription = raw["description"];
  const description = typeof rawDescription === "string" ? wellFormedSlice(rawDescription, MAX_TOOL_DESCRIPTION) : "";
  const rawSchema = raw["inputSchema"];
  let inputSchema: JsonObject;
  if (rawSchema === undefined || rawSchema === null) {
    inputSchema = { type: "object", properties: {} };
  } else {
    if (!isRecord(rawSchema) || rawSchema["type"] !== "object") return null;
    try {
      inputSchema = parseJsonObject(rawSchema);
    } catch {
      return null;
    }
    const size = new TextEncoder().encode(JSON.stringify(inputSchema)).byteLength;
    if (size > MAX_TOOL_SCHEMA_BYTES) return null;
  }
  return { name, description, inputSchema, title: parseToolTitle(raw), annotations: parseToolAnnotations(raw) };
}

const MAX_TOOL_TITLE = 100;

function cleanToolTitle(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  if (trimmed === "") return null;
  return wellFormedSlice(trimmed, MAX_TOOL_TITLE).trimEnd();
}

function parseToolTitle(raw: Record<string, unknown>): string | null {
  const direct = cleanToolTitle(raw["title"]);
  if (direct !== null) return direct;
  const annotations = raw["annotations"];
  if (!isRecord(annotations)) return null;
  return cleanToolTitle(annotations["title"]);
}

function parseToolAnnotations(raw: Record<string, unknown>): {
  readonly readOnly: boolean | null;
  readonly destructive: boolean | null;
} {
  const annotations = raw["annotations"];
  if (!isRecord(annotations)) return { readOnly: null, destructive: null };
  const readOnly = annotations["readOnlyHint"];
  const destructive = annotations["destructiveHint"];
  return {
    readOnly: typeof readOnly === "boolean" ? readOnly : null,
    destructive: typeof destructive === "boolean" ? destructive : null,
  };
}
