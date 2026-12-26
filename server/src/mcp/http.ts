import { isRecord } from "../domain/blocks.ts";
import { McpError, rpcError } from "./errors.ts";
import {
  parseIncomingMessage,
  serverRequestResponse,
  type JsonRpcNotification,
  type JsonRpcRequest,
  type JsonRpcServerResponse,
  type McpTransport,
} from "./session.ts";

export const DEFAULT_MAX_RESPONSE_BYTES = 4 * 1024 * 1024;
export const DELETE_TIMEOUT_MS = 2000;
const ONE_WAY_TIMEOUT_MS = 60_000;

export interface HttpTransportOptions {
  readonly url: string;
  readonly headers: Readonly<Record<string, string>>;
  readonly maxResponseBytes?: number | undefined;
}

type ConsumeResult = { readonly found: true; readonly result: unknown } | { readonly found: false };

function mediaType(header: string | null): string {
  return (header ?? "").split(";", 1)[0]?.trim().toLowerCase() ?? "";
}

async function cancelBody(response: Response): Promise<void> {
  if (response.body === null) return;
  try {
    await response.body.cancel();
  } catch {
    // Already closed or errored.
  }
}

/** Incremental Server-Sent Events parser: UTF-8 lines, multi-line data, comments and a BOM. */
class SseParser {
  private readonly decoder = new TextDecoder("utf-8");
  private atStart = true;
  private pendingLine = "";
  private skipLf = false;
  private dataLines: string[] = [];

  feed(chunk: Uint8Array): string[] {
    return this.push(this.decoder.decode(chunk, { stream: true }));
  }

  finish(): string[] {
    return this.push(this.decoder.decode());
  }

  private push(text: string): string[] {
    let value = text;
    if (this.atStart && value.length > 0) {
      this.atStart = false;
      if (value.startsWith("\uFEFF")) value = value.slice(1);
    }
    const events: string[] = [];
    for (const char of value) {
      if (this.skipLf) {
        this.skipLf = false;
        if (char === "\n") continue;
      }
      if (char === "\r") {
        const event = this.endLine();
        if (event !== null) events.push(event);
        this.skipLf = true;
      } else if (char === "\n") {
        const event = this.endLine();
        if (event !== null) events.push(event);
      } else {
        this.pendingLine += char;
      }
    }
    return events;
  }

  private endLine(): string | null {
    const line = this.pendingLine;
    this.pendingLine = "";
    if (line === "") {
      if (this.dataLines.length === 0) return null;
      const data = this.dataLines.join("\n");
      this.dataLines = [];
      return data === "" ? null : data;
    }
    if (line.startsWith(":")) return null;
    const colon = line.indexOf(":");
    const field = colon === -1 ? line : line.slice(0, colon);
    let value = colon === -1 ? "" : line.slice(colon + 1);
    if (value.startsWith(" ")) value = value.slice(1);
    if (field === "data") this.dataLines.push(value);
    return null;
  }
}

/** A Streamable HTTP MCP transport: one JSON-RPC message per POST. */
export class McpHttpTransport implements McpTransport {
  onClosed: (() => void) | undefined = undefined;
  private readonly url: string;
  private readonly connectorHeaders: Readonly<Record<string, string>>;
  private readonly maxResponseBytes: number;
  private protocolVersion: string | null = null;
  private sessionId: string | null = null;
  private closed = false;
  private closePromise: Promise<void> | null = null;
  private readonly inFlight = new Set<AbortController>();

  constructor(options: HttpTransportOptions) {
    this.url = options.url;
    this.connectorHeaders = options.headers;
    this.maxResponseBytes = options.maxResponseBytes ?? DEFAULT_MAX_RESPONSE_BYTES;
  }

  setProtocolVersion(version: string): void {
    this.protocolVersion = version;
  }

  async request(message: JsonRpcRequest, signal: AbortSignal): Promise<unknown> {
    if (this.closed) throw new McpError("closed");
    if (signal.aborted) throw new McpError("aborted");
    const sentSessionId = this.sessionId !== null;
    const controller = new AbortController();
    const onAbort = (): void => controller.abort();
    signal.addEventListener("abort", onAbort, { once: true });
    this.inFlight.add(controller);
    try {
      let response: Response;
      try {
        response = await fetch(this.url, {
          method: "POST",
          headers: this.buildHeaders(),
          body: JSON.stringify(message),
          redirect: "manual",
          // Bun ends quiet requests after five minutes on its own; tool calls may be allowed longer.
          timeout: false,
          signal: controller.signal,
        });
      } catch (error) {
        throw this.mapFetchError(error, controller.signal);
      }
      try {
        this.captureSessionId(response);
      } catch (error) {
        await cancelBody(response);
        throw error;
      }
      const status = response.status;
      if (status >= 300 && status < 400) {
        await cancelBody(response);
        throw new McpError("protocol");
      }
      if (status < 200 || status >= 300) {
        return await this.failResponse(response, status, sentSessionId, message.id, controller.signal);
      }
      const mime = mediaType(response.headers.get("content-type"));
      if (mime === "application/json") {
        return await this.readJsonResponse(response, message.id, controller.signal);
      }
      if (mime === "text/event-stream") {
        return await this.readSseResponse(response, message.id, controller.signal);
      }
      await cancelBody(response);
      throw new McpError("protocol");
    } catch (error) {
      if (error instanceof McpError) throw error;
      throw this.mapFetchError(error, controller.signal);
    } finally {
      signal.removeEventListener("abort", onAbort);
      this.inFlight.delete(controller);
    }
  }

  async notify(message: JsonRpcNotification, signal?: AbortSignal): Promise<void> {
    await this.sendOneWay(message, signal);
  }

  async respond(message: JsonRpcServerResponse): Promise<void> {
    await this.sendOneWay(message, undefined);
  }

  async close(): Promise<void> {
    if (this.closePromise !== null) return this.closePromise;
    this.closed = true;
    this.closePromise = this.doClose();
    return this.closePromise;
  }

  private async doClose(): Promise<void> {
    for (const controller of this.inFlight) controller.abort();
    const sessionId = this.sessionId;
    if (sessionId === null) return;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), DELETE_TIMEOUT_MS);
    try {
      const response = await fetch(this.url, {
        method: "DELETE",
        headers: this.buildHeaders(),
        redirect: "manual",
        signal: controller.signal,
      });
      await cancelBody(response);
    } catch {
      // Best effort only.
    } finally {
      clearTimeout(timer);
    }
  }

  private buildHeaders(): Headers {
    const headers = new Headers();
    for (const [name, value] of Object.entries(this.connectorHeaders)) {
      headers.set(name, value);
    }
    headers.set("Content-Type", "application/json");
    headers.set("Accept", "application/json, text/event-stream");
    if (this.protocolVersion !== null) headers.set("MCP-Protocol-Version", this.protocolVersion);
    if (this.sessionId !== null) headers.set("Mcp-Session-Id", this.sessionId);
    return headers;
  }

  private captureSessionId(response: Response): void {
    const raw = response.headers.get("mcp-session-id");
    if (raw === null) return;
    if (raw.length < 1 || raw.length > 1000 || !/^[\x21-\x7e]+$/.test(raw)) {
      throw new McpError("protocol");
    }
    this.sessionId = raw;
  }

  private mapFetchError(error: unknown, signal: AbortSignal): McpError {
    if (error instanceof McpError) return error;
    if (this.closed) return new McpError("closed");
    if (signal.aborted) return new McpError("aborted");
    return new McpError("unreachable");
  }

  private async failResponse(
    response: Response,
    status: number,
    sentSessionId: boolean,
    expectedId: number,
    signal: AbortSignal,
  ): Promise<never> {
    if (status === 401 || status === 403) {
      await cancelBody(response);
      throw new McpError("auth");
    }
    if (status === 408 || status === 504) {
      await cancelBody(response);
      throw new McpError("timeout");
    }
    if (status === 404 && sentSessionId) {
      await cancelBody(response);
      throw new McpError("session_expired");
    }
    if (this.isRedirect(status)) {
      await cancelBody(response);
      throw new McpError("protocol");
    }
    let bytes: Uint8Array | null = null;
    try {
      bytes = await this.readBytes(response, signal);
    } catch (error) {
      if (error instanceof McpError && (error.code === "too_large" || error.code === "aborted" || error.code === "closed")) {
        throw error;
      }
      bytes = null;
    }
    if (bytes !== null) {
      const rpc = findRpcError(bytes, expectedId);
      if (rpc !== null) throw rpcError(rpc.code, rpc.message);
    }
    if (status >= 500 || status === 429) throw new McpError("unreachable");
    throw new McpError("protocol");
  }

  private isRedirect(status: number): boolean {
    return status >= 300 && status < 400;
  }

  private async readBytes(response: Response, signal: AbortSignal): Promise<Uint8Array> {
    const declared = Number(response.headers.get("content-length") ?? "");
    if (Number.isFinite(declared) && declared > this.maxResponseBytes) {
      await cancelBody(response);
      throw new McpError("too_large");
    }
    if (response.body === null) return new Uint8Array(0);
    const reader = response.body.getReader();
    const chunks: Uint8Array[] = [];
    let total = 0;
    try {
      while (true) {
        if (signal.aborted) throw new McpError(this.closed ? "closed" : "aborted");
        const next = await reader.read();
        if (next.done) break;
        const value = next.value;
        total += value.byteLength;
        if (total > this.maxResponseBytes) throw new McpError("too_large");
        chunks.push(value);
      }
    } catch (error) {
      try {
        await reader.cancel();
      } catch {
        // Already closed.
      }
      if (error instanceof McpError) throw error;
      if (this.closed) throw new McpError("closed");
      if (signal.aborted) throw new McpError("aborted");
      throw new McpError("unreachable");
    }
    const bytes = new Uint8Array(total);
    let offset = 0;
    for (const chunk of chunks) {
      bytes.set(chunk, offset);
      offset += chunk.byteLength;
    }
    return bytes;
  }

  private consumeMessage(value: unknown, expectedId: number): ConsumeResult {
    if (Array.isArray(value)) {
      for (const item of value) {
        const found = this.consumeMessage(item, expectedId);
        if (found.found) return found;
      }
      return { found: false };
    }
    const parsed = parseIncomingMessage(value);
    if (parsed.kind === "invalid") throw new McpError("protocol");
    if (parsed.kind === "notification") return { found: false };
    if (parsed.kind === "server_request") {
      const reply = serverRequestResponse(parsed);
      void this.respond(reply).catch(() => {});
      return { found: false };
    }
    if (parsed.id !== expectedId) return { found: false };
    if (parsed.error !== null) throw rpcError(parsed.error.code, parsed.error.message);
    return { found: true, result: parsed.result };
  }

  private async readJsonResponse(response: Response, expectedId: number, signal: AbortSignal): Promise<unknown> {
    const bytes = await this.readBytes(response, signal);
    const text = new TextDecoder("utf-8").decode(bytes);
    let parsed: unknown;
    try {
      parsed = JSON.parse(text);
    } catch {
      throw new McpError("protocol");
    }
    const consumed = this.consumeMessage(parsed, expectedId);
    if (!consumed.found) throw new McpError("protocol");
    return consumed.result;
  }

  private async readSseResponse(response: Response, expectedId: number, signal: AbortSignal): Promise<unknown> {
    const declared = Number(response.headers.get("content-length") ?? "");
    if (Number.isFinite(declared) && declared > this.maxResponseBytes) {
      await cancelBody(response);
      throw new McpError("too_large");
    }
    if (response.body === null) throw new McpError("protocol");
    const reader = response.body.getReader();
    const parser = new SseParser();
    let total = 0;
    try {
      while (true) {
        if (signal.aborted) throw new McpError(this.closed ? "closed" : "aborted");
        const next = await reader.read();
        if (next.done) {
          for (const data of parser.finish()) {
            const result = this.handleSseData(data, expectedId);
            if (result !== null) {
              await reader.cancel().catch(() => {});
              return result.value;
            }
          }
          break;
        }
        const value = next.value;
        total += value.byteLength;
        if (total > this.maxResponseBytes) throw new McpError("too_large");
        for (const data of parser.feed(value)) {
          const result = this.handleSseData(data, expectedId);
          if (result !== null) {
            await reader.cancel().catch(() => {});
            return result.value;
          }
        }
      }
    } catch (error) {
      try {
        await reader.cancel();
      } catch {
        // Already closed.
      }
      if (error instanceof McpError) throw error;
      if (this.closed) throw new McpError("closed");
      if (signal.aborted) throw new McpError("aborted");
      throw new McpError("unreachable");
    }
    try {
      await reader.cancel();
    } catch {
      // Already finished.
    }
    throw new McpError("protocol");
  }

  private handleSseData(data: string, expectedId: number): { readonly value: unknown } | null {
    let parsed: unknown;
    try {
      parsed = JSON.parse(data);
    } catch {
      throw new McpError("protocol");
    }
    const consumed = this.consumeMessage(parsed, expectedId);
    return consumed.found ? { value: consumed.result } : null;
  }

  private async sendOneWay(
    message: JsonRpcRequest | JsonRpcNotification | JsonRpcServerResponse,
    signal: AbortSignal | undefined,
  ): Promise<void> {
    if (this.closed) throw new McpError("closed");
    if (signal?.aborted) throw new McpError("aborted");
    const sentSessionId = this.sessionId !== null;
    const controller = new AbortController();
    const onAbort = (): void => controller.abort();
    signal?.addEventListener("abort", onAbort, { once: true });
    const timer = setTimeout(() => controller.abort(), ONE_WAY_TIMEOUT_MS);
    this.inFlight.add(controller);
    try {
      let response: Response;
      try {
        response = await fetch(this.url, {
          method: "POST",
          headers: this.buildHeaders(),
          body: JSON.stringify(message),
          redirect: "manual",
          signal: controller.signal,
        });
      } catch (error) {
        throw this.mapSendError(error, signal, controller.signal);
      }
      try {
        this.captureSessionId(response);
      } catch (error) {
        await cancelBody(response);
        throw error;
      }
      const status = response.status;
      if (status >= 300 && status < 400) {
        await cancelBody(response);
        throw new McpError("protocol");
      }
      if (status < 200 || status >= 300) {
        await cancelBody(response);
        if (status === 401 || status === 403) throw new McpError("auth");
        if (status === 408 || status === 504) throw new McpError("timeout");
        if (status === 404 && sentSessionId) throw new McpError("session_expired");
        if (status >= 500 || status === 429) throw new McpError("unreachable");
        throw new McpError("protocol");
      }
      await cancelBody(response);
    } finally {
      clearTimeout(timer);
      signal?.removeEventListener("abort", onAbort);
      this.inFlight.delete(controller);
    }
  }

  private mapSendError(error: unknown, signal: AbortSignal | undefined, aborted: AbortSignal): McpError {
    if (error instanceof McpError) return error;
    if (this.closed) return new McpError("closed");
    if (signal?.aborted) return new McpError("aborted");
    if (aborted.aborted) return new McpError("timeout");
    return new McpError("unreachable");
  }
}

function findRpcError(bytes: Uint8Array, expectedId: number): { code: number; message: string } | null {
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder("utf-8").decode(bytes));
  } catch {
    return null;
  }
  const visit = (value: unknown): { code: number; message: string } | null => {
    if (Array.isArray(value)) {
      for (const item of value) {
        const found = visit(item);
        if (found !== null) return found;
      }
      return null;
    }
    const incoming = parseIncomingMessage(value);
    if (
      incoming.kind === "response" &&
      incoming.id === expectedId &&
      incoming.error !== null &&
      isRecord(value)
    ) {
      return incoming.error;
    }
    return null;
  };
  return visit(parsed);
}

