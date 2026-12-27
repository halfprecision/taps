import type { Server, ServerWebSocket, WebSocketHandler } from "bun";
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import type { DetectedSandboxRuntime } from "../config/sandbox.ts";
import { isRecord } from "../domain/blocks.ts";
import { assertLoopbackHttpUrl } from "./client.ts";
import { SandboxRuntimeAdapter } from "./runtime.ts";
import { SandboxError } from "./types.ts";

export interface TakeoverVncStream {
  send(data: Uint8Array | string): void;
  close(): void;
}

export interface TakeoverUpstream {
  fetchHttp(
    subpath: string,
    method: "GET" | "HEAD",
    signal: AbortSignal,
  ): Promise<{ readonly status: number; readonly contentType: string; readonly body: Uint8Array }>;
  openVncStream(handlers: {
    onData: (data: Uint8Array) => void;
    onClose: (code?: number, reason?: string) => void;
  }): Promise<TakeoverVncStream>;
}

export interface TakeoverSocketData {
  readonly kind: "sandbox_takeover";
  readonly sessionId: string;
  readonly upstream: TakeoverUpstream;
}

interface TakeoverWebSocketHandle {
  readonly close: (code?: number, reason?: string) => void;
}

interface TakeoverSession {
  readonly id: string;
  readonly tokenHash: Buffer;
  readonly createdAtMs: number;
  readonly expiresAtMs: number;
  readonly ttlSeconds: number;
  revoked: boolean;
  readonly sockets: Set<TakeoverWebSocketHandle>;
}

export interface CreatedTakeoverSession {
  readonly id: string;
  readonly token: string;
  readonly createdAt: string;
  readonly expiresAt: string;
  readonly ttlSeconds: number;
  readonly proxyPath: string;
  readonly wsPath: string;
}

export interface TakeoverManagerOptions {
  readonly ttlSeconds?: number;
  readonly now?: () => number;
  readonly sweepIntervalMs?: number;
  readonly onActivity?: () => void;
  readonly onSessionsEmpty?: () => void;
}

export type TakeoverAuthResult =
  | { readonly ok: true; readonly sessionId: string; readonly setCookieHeader?: string }
  | { readonly ok: false; readonly status: 401; readonly code: string; readonly message: string };

const TAKEOVER_HTTP_LIMIT_BYTES = 5 * 1024 * 1024;
const TAKEOVER_HTTP_TIMEOUT_MS = 10_000;
const MAX_PENDING_SOCKET_BYTES = 1024 * 1024;
const DEFAULT_TAKEOVER_TTL_SECONDS = 300;
const DEFAULT_SWEEP_INTERVAL_MS = 1000;

const PY_FETCH_HTTP = [
  "import json,sys,urllib.error,urllib.request",
  "method = sys.argv[1]",
  "subpath = sys.argv[2]",
  "url = 'http://127.0.0.1:6080/' + subpath.lstrip('/')",
  "req = urllib.request.Request(url, method=method)",
  "try:",
  "    resp = urllib.request.urlopen(req, timeout=10)",
  "    status = resp.status",
  "    ctype = resp.headers.get('Content-Type', 'application/octet-stream')",
  "except urllib.error.HTTPError as err:",
  "    resp = err",
  "    status = err.code",
  "    ctype = err.headers.get('Content-Type', 'application/octet-stream') if err.headers else 'application/octet-stream'",
  "limit = 5 * 1024 * 1024",
  "data = b'' if method == 'HEAD' else resp.read(limit + 1)",
  "if len(data) > limit:",
  "    raise SystemExit(3)",
  "sys.stdout.buffer.write((json.dumps({'status': status, 'contentType': ctype}) + '\\n').encode('utf-8'))",
  "if data:",
  "    sys.stdout.buffer.write(data)",
].join("\n");

const PY_TCP_STDIO = [
  "import os,select,socket",
  "sock = socket.create_connection(('127.0.0.1', 5900))",
  "while True:",
  "    readable, _, _ = select.select([sock, 0], [], [])",
  "    if sock in readable:",
  "        data = sock.recv(65536)",
  "        if not data:",
  "            break",
  "        try:",
  "            os.write(1, data)",
  "        except OSError:",
  "            break",
  "    if 0 in readable:",
  "        data = os.read(0, 65536)",
  "        if not data:",
  "            break",
  "        try:",
  "            sock.sendall(data)",
  "        except OSError:",
  "            break",
  "sock.close()",
].join("\n");

async function readLimitedStream(
  response: Response,
  maxBytes: number,
): Promise<Uint8Array> {
  const stream = response.body;
  if (stream === null) return new Uint8Array(0);
  const reader = stream.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const next = await reader.read();
      if (next.done) break;
      const chunk = next.value;
      total += chunk.byteLength;
      if (total > maxBytes) {
        try {
          await reader.cancel();
        } catch {
          // The stream is already being torn down.
        }
        throw new SandboxError("sandbox_request_failed", "Takeover response exceeded size limit.");
      }
      chunks.push(chunk);
    }
  } finally {
    reader.releaseLock();
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return out;
}

export class LoopbackTakeoverUpstream implements TakeoverUpstream {
  private readonly baseUrl: string;
  private readonly wsUrl: string;

  constructor(baseUrl: string) {
    const parsed = assertLoopbackHttpUrl(baseUrl);
    this.baseUrl = baseUrl.replace(/\/+$/, "");
    const ws = new URL("/websockify", parsed.origin);
    ws.protocol = "ws:";
    this.wsUrl = ws.toString();
  }

  async fetchHttp(
    subpath: string,
    method: "GET" | "HEAD",
    signal: AbortSignal,
  ): Promise<{ readonly status: number; readonly contentType: string; readonly body: Uint8Array }> {
    const controller = new AbortController();
    let timedOut = false;
    const timer = setTimeout(() => {
      timedOut = true;
      controller.abort();
    }, TAKEOVER_HTTP_TIMEOUT_MS);
    timer.unref?.();
    const onAbort = (): void => controller.abort();
    if (signal.aborted) onAbort();
    else signal.addEventListener("abort", onAbort, { once: true });
    try {
      let response: Response;
      try {
        response = await fetch(`${this.baseUrl}/${subpath.replace(/^\/+/, "")}`, {
          method,
          redirect: "manual",
          signal: controller.signal,
        });
      } catch {
        if (timedOut) {
          throw new SandboxError("sandbox_request_failed", "The takeover upstream request timed out.");
        }
        throw new SandboxError("sandbox_request_failed", "The takeover upstream request failed.");
      }
      if (response.status >= 300 && response.status < 400) {
        try {
          await response.body?.cancel();
        } catch {
          // The body is being discarded.
        }
        throw new SandboxError(
          "sandbox_request_failed",
          "Redirects are not allowed on the sandbox loopback client.",
        );
      }
      const body = await readLimitedStream(response, TAKEOVER_HTTP_LIMIT_BYTES);
      return {
        status: response.status,
        contentType: response.headers.get("content-type") ?? "application/octet-stream",
        body,
      };
    } finally {
      clearTimeout(timer);
      signal.removeEventListener("abort", onAbort);
    }
  }

  openVncStream(handlers: {
    onData: (data: Uint8Array) => void;
    onClose: (code?: number, reason?: string) => void;
  }): Promise<TakeoverVncStream> {
    return new Promise((resolve, reject) => {
      let socket: WebSocket;
      try {
        socket = new WebSocket(this.wsUrl);
        socket.binaryType = "arraybuffer";
      } catch {
        reject(new SandboxError("sandbox_request_failed", "The VNC WebSocket connection failed."));
        return;
      }
      let opened = false;
      let closedByCaller = false;
      let settled = false;
      socket.onopen = () => {
        opened = true;
        settled = true;
        resolve({
          send: (data) => {
            if (socket.readyState !== WebSocket.OPEN) return;
            try {
              socket.send(data);
            } catch {
              // The socket is closing.
            }
          },
          close: () => {
            closedByCaller = true;
            try {
              socket.close();
            } catch {
              // Already closed.
            }
          },
        });
      };
      socket.onmessage = (event) => {
        if (!opened) return;
        const data = event.data;
        if (typeof data === "string") {
          handlers.onData(new TextEncoder().encode(data));
        } else if (data instanceof ArrayBuffer) {
          handlers.onData(new Uint8Array(data));
        } else if (ArrayBuffer.isView(data)) {
          handlers.onData(new Uint8Array(data.buffer, data.byteOffset, data.byteLength).slice());
        } else if (typeof Blob !== "undefined" && data instanceof Blob) {
          void data.arrayBuffer().then((buffer) => {
            if (opened) handlers.onData(new Uint8Array(buffer));
          });
        }
      };
      socket.onerror = () => {
        if (!settled) {
          settled = true;
          reject(new SandboxError("sandbox_request_failed", "The VNC WebSocket connection failed."));
        }
      };
      socket.onclose = (event) => {
        if (!settled) {
          settled = true;
          reject(new SandboxError("sandbox_request_failed", "The VNC WebSocket connection failed."));
          return;
        }
        if (!closedByCaller) {
          handlers.onClose(event.code, event.reason);
        }
      };
    });
  }
}

export interface ContainerExecTakeoverUpstreamOptions {
  readonly adapter?: SandboxRuntimeAdapter;
}

export class ContainerExecTakeoverUpstream implements TakeoverUpstream {
  private readonly runtime: DetectedSandboxRuntime;
  private readonly containerName: string;
  private readonly adapter: SandboxRuntimeAdapter;

  constructor(
    runtime: DetectedSandboxRuntime,
    containerName: string,
    options: ContainerExecTakeoverUpstreamOptions = {},
  ) {
    this.runtime = runtime;
    this.containerName = containerName;
    this.adapter = options.adapter ?? new SandboxRuntimeAdapter();
  }

  async fetchHttp(
    subpath: string,
    method: "GET" | "HEAD",
    signal: AbortSignal,
  ): Promise<{ readonly status: number; readonly contentType: string; readonly body: Uint8Array }> {
    let result;
    try {
      result = await this.adapter.execInContainer(
        this.runtime,
        this.containerName,
        ["python3", "-c", PY_FETCH_HTTP, method, subpath],
        {
          timeoutMs: 15_000,
          maxOutputBytes: TAKEOVER_HTTP_LIMIT_BYTES + 4096,
          signal,
        },
      );
    } catch (error) {
      if (error instanceof SandboxError) throw error;
      throw new SandboxError("sandbox_request_failed", "The takeover upstream request failed.");
    }
    if (result.exitCode !== 0) {
      throw new SandboxError("sandbox_request_failed", "The takeover upstream request failed.");
    }
    const bytes = result.stdout;
    let newline = -1;
    for (let index = 0; index < bytes.length; index += 1) {
      if (bytes[index] === 0x0a) {
        newline = index;
        break;
      }
    }
    if (newline < 0) {
      throw new SandboxError("sandbox_request_failed", "The takeover upstream returned an unexpected response.");
    }
    let header: unknown;
    try {
      header = JSON.parse(new TextDecoder().decode(bytes.subarray(0, newline)));
    } catch {
      throw new SandboxError("sandbox_request_failed", "The takeover upstream returned an unexpected response.");
    }
    if (
      !isRecord(header) ||
      typeof header["status"] !== "number" ||
      typeof header["contentType"] !== "string"
    ) {
      throw new SandboxError("sandbox_request_failed", "The takeover upstream returned an unexpected response.");
    }
    const body = new Uint8Array(bytes.subarray(newline + 1));
    if (body.byteLength > TAKEOVER_HTTP_LIMIT_BYTES) {
      throw new SandboxError("sandbox_request_failed", "Takeover response exceeded size limit.");
    }
    return {
      status: header["status"],
      contentType: header["contentType"],
      body,
    };
  }

  openVncStream(handlers: {
    onData: (data: Uint8Array) => void;
    onClose: (code?: number, reason?: string) => void;
  }): Promise<TakeoverVncStream> {
    return new Promise((resolve, reject) => {
      let proc: Bun.Subprocess;
      try {
        proc = Bun.spawn(
          [this.runtime, "exec", "-i", this.containerName, "python3", "-u", "-c", PY_TCP_STDIO],
          { stdin: "pipe", stdout: "pipe", stderr: "pipe" },
        );
      } catch {
        reject(new SandboxError("sandbox_request_failed", "The VNC stream could not be started."));
        return;
      }
      let disposed = false;
      let closeNotified = false;
      const stdin = proc.stdin;
      const stdout = proc.stdout as ReadableStream<Uint8Array> | undefined;
      const stderr = proc.stderr as ReadableStream<Uint8Array> | undefined;

      const dispose = (): void => {
        if (disposed) return;
        disposed = true;
        try {
          proc.kill();
        } catch {
          // Already exited.
        }
        const hardKill = setTimeout(() => {
          try {
            proc.kill(9);
          } catch {
            // Already exited.
          }
        }, 250);
        hardKill.unref?.();
        if (stdin !== undefined && typeof stdin !== "number") {
          try {
            void stdin.end();
          } catch {
            // Already closed.
          }
        }
      };

      if (stderr !== undefined) {
        const stderrReader = stderr.getReader();
        void (async () => {
          try {
            while (true) {
              const next = await stderrReader.read();
              if (next.done) break;
            }
          } catch {
            // Ignore stderr drain errors.
          } finally {
            stderrReader.releaseLock();
          }
        })();
      }

      void (async () => {
        if (stdout !== undefined) {
          const reader = stdout.getReader();
          try {
            while (true) {
              const next = await reader.read();
              if (next.done) break;
              if (!disposed) handlers.onData(next.value);
            }
          } catch {
            // The stream ended.
          } finally {
            reader.releaseLock();
          }
        }
        try {
          await proc.exited;
        } catch {
          // Ignore exit errors.
        }
        if (!disposed && !closeNotified) {
          closeNotified = true;
          handlers.onClose();
        }
      })();

      resolve({
        send: (data) => {
          if (disposed || stdin === undefined || typeof stdin === "number") return;
          try {
            if (typeof data === "string") stdin.write(data);
            else stdin.write(data);
            void stdin.flush();
          } catch {
            // The stream is closing.
          }
        },
        close: () => {
          dispose();
        },
      });
    });
  }
}

interface SocketBinding {
  readonly sessionId: string;
  readonly ws: ServerWebSocket<TakeoverSocketData>;
  readonly handle: TakeoverWebSocketHandle;
  stream: TakeoverVncStream | null;
  pending: (Uint8Array | string)[];
  pendingBytes: number;
  closed: boolean;
}

export class TakeoverManager {
  private readonly defaultTtlSeconds: number;
  private readonly now: () => number;
  private readonly sweepIntervalMs: number;
  private readonly onActivity: (() => void) | undefined;
  private readonly onSessionsEmpty: (() => void) | undefined;
  private readonly sessions = new Map<string, TakeoverSession>();
  private readonly bindings = new WeakMap<ServerWebSocket<TakeoverSocketData>, SocketBinding>();
  private sweepTimer: ReturnType<typeof setInterval> | null = null;
  readonly websocketHandler: WebSocketHandler<TakeoverSocketData>;

  constructor(options: TakeoverManagerOptions = {}) {
    this.defaultTtlSeconds = options.ttlSeconds ?? DEFAULT_TAKEOVER_TTL_SECONDS;
    this.now = options.now ?? Date.now;
    this.sweepIntervalMs = options.sweepIntervalMs ?? DEFAULT_SWEEP_INTERVAL_MS;
    this.onActivity = options.onActivity;
    this.onSessionsEmpty = options.onSessionsEmpty;
    this.websocketHandler = {
      open: (ws) => {
        this.handleOpen(ws);
      },
      message: (ws, message) => {
        this.handleMessage(ws, message);
      },
      close: (ws, code, reason) => {
        this.handleSocketClose(ws, code, reason);
      },
    };
  }

  create(options?: { readonly ttlSeconds?: number }): CreatedTakeoverSession {
    const ttlSeconds = options?.ttlSeconds ?? this.defaultTtlSeconds;
    if (!Number.isFinite(ttlSeconds) || ttlSeconds <= 0) {
      throw new SandboxError("sandbox_request_failed", "The takeover TTL is invalid.");
    }
    const id = `tko_${randomBytes(8).toString("hex")}`;
    const token = randomBytes(32).toString("hex");
    const tokenHash = createHash("sha256").update(token).digest();
    const createdAtMs = this.now();
    const expiresAtMs = createdAtMs + ttlSeconds * 1000;
    const session: TakeoverSession = {
      id,
      tokenHash,
      createdAtMs,
      expiresAtMs,
      ttlSeconds,
      revoked: false,
      sockets: new Set(),
    };
    this.sessions.set(id, session);
    this.ensureTimer();
    const wsRelativePath = `v1/sandbox/takeover/${id}/novnc/websockify`;
    return {
      id,
      token,
      createdAt: new Date(createdAtMs).toISOString(),
      expiresAt: new Date(expiresAtMs).toISOString(),
      ttlSeconds,
      proxyPath: `/v1/sandbox/takeover/${id}/novnc/vnc.html?path=${encodeURIComponent(wsRelativePath)}&autoconnect=1`,
      wsPath: `/v1/sandbox/takeover/${id}/novnc/websockify`,
    };
  }

  activeCount(): number {
    this.sweepExpired();
    return this.sessions.size;
  }

  hasActive(): boolean {
    this.sweepExpired();
    return this.sessions.size > 0;
  }

  authenticate(id: string, request: Request): TakeoverAuthResult {
    this.sweepExpired();
    const session = this.sessions.get(id);
    const nowMs = this.now();
    if (session === undefined || session.revoked || nowMs >= session.expiresAtMs) {
      return {
        ok: false,
        status: 401,
        code: "takeover_unauthorized",
        message: "The takeover session is missing or unauthorized.",
      };
    }
    const candidates: { readonly value: string; readonly source: "header" | "query" }[] = [];
    const authorization = request.headers.get("authorization");
    if (authorization !== null) {
      const match = /^bearer[ \t]+(.+)$/i.exec(authorization.trim());
      const value = match?.[1];
      if (value !== undefined && value !== "") candidates.push({ value, source: "header" });
    }
    const tokenHeader = request.headers.get("x-taps-takeover-token");
    if (tokenHeader !== null) {
      const value = tokenHeader.trim();
      if (value !== "") candidates.push({ value, source: "header" });
    }
    const cookieHeader = request.headers.get("cookie");
    if (cookieHeader !== null) {
      const cookieName = `taps_takeover_${id}`;
      for (const part of cookieHeader.split(";")) {
        const trimmed = part.trim();
        const eq = trimmed.indexOf("=");
        if (eq <= 0) continue;
        const name = trimmed.slice(0, eq).trim();
        if (name !== cookieName) continue;
        let value = trimmed.slice(eq + 1).trim();
        if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
          value = value.slice(1, -1);
        }
        if (value !== "") candidates.push({ value, source: "header" });
        break;
      }
    }
    try {
      const queryToken = new URL(request.url).searchParams.get("token");
      if (queryToken !== null && queryToken !== "") {
        candidates.push({ value: queryToken, source: "query" });
      }
    } catch {
      // A malformed request URL simply has no query token.
    }
    for (const candidate of candidates) {
      const digest = createHash("sha256").update(candidate.value).digest();
      if (digest.length === session.tokenHash.length && timingSafeEqual(digest, session.tokenHash)) {
        if (candidate.source === "query") {
          const remainingSeconds = Math.max(0, Math.floor((session.expiresAtMs - nowMs) / 1000));
          return {
            ok: true,
            sessionId: id,
            setCookieHeader:
              `taps_takeover_${id}=${candidate.value}; HttpOnly; SameSite=Strict; ` +
              `Path=/v1/sandbox/takeover/${id}/novnc; Max-Age=${remainingSeconds}`,
          };
        }
        return { ok: true, sessionId: id };
      }
    }
    return {
      ok: false,
      status: 401,
      code: "takeover_unauthorized",
      message: "The takeover session is missing or unauthorized.",
    };
  }

  revoke(id: string): boolean {
    this.sweepExpired();
    const session = this.sessions.get(id);
    if (session === undefined) return false;
    session.revoked = true;
    for (const handle of Array.from(session.sockets)) {
      session.sockets.delete(handle);
      try {
        handle.close(4001, "Takeover session revoked");
      } catch {
        // The socket may already be closed.
      }
    }
    session.sockets.clear();
    this.sessions.delete(id);
    this.clearTimerIfEmpty();
    return true;
  }

  revokeAll(): void {
    for (const session of this.sessions.values()) {
      session.revoked = true;
      for (const handle of Array.from(session.sockets)) {
        session.sockets.delete(handle);
        try {
          handle.close(4001, "Takeover session revoked");
        } catch {
          // The socket may already be closed.
        }
      }
      session.sockets.clear();
    }
    this.sessions.clear();
    this.clearTimerIfEmpty();
  }

  sweepExpired(): void {
    const nowMs = this.now();
    for (const [id, session] of Array.from(this.sessions.entries())) {
      if (!session.revoked && nowMs < session.expiresAtMs) continue;
      const expired = nowMs >= session.expiresAtMs;
      for (const handle of Array.from(session.sockets)) {
        session.sockets.delete(handle);
        try {
          if (expired) handle.close(4002, "Takeover session expired");
          else handle.close(4001, "Takeover session revoked");
        } catch {
          // The socket may already be closed.
        }
      }
      session.sockets.clear();
      this.sessions.delete(id);
    }
    this.clearTimerIfEmpty();
  }

  sanitizeSubpath(raw: string): string | null {
    let value = raw;
    if (value === "") return "vnc.html";
    while (value.startsWith("/")) value = value.slice(1);
    if (value === "") return "vnc.html";
    let current = value;
    for (let pass = 0; pass < 5; pass += 1) {
      if (current.includes("..") || current.includes("\\") || current.includes("\0")) return null;
      for (let index = 0; index < current.length; index += 1) {
        const code = current.charCodeAt(index);
        if (code < 0x20 || code === 0x7f) return null;
      }
      if (current.startsWith("/")) return null;
      let next: string;
      try {
        next = decodeURIComponent(current);
      } catch {
        return null;
      }
      if (next === current) return value;
      current = next;
    }
    return null;
  }

  handleProxyRequest(
    id: string,
    subpath: string,
    request: Request,
    server: Server<undefined> | undefined,
    upstream: TakeoverUpstream,
  ): Response | undefined | Promise<Response | undefined> {
    const auth = this.authenticate(id, request);
    if (!auth.ok) {
      return Response.json(
        { error: auth.code, message: auth.message },
        { status: auth.status, headers: { "Cache-Control": "no-store" } },
      );
    }
    if (request.headers.get("upgrade")?.toLowerCase() === "websocket") {
      if (server === undefined) {
        return Response.json(
          { error: "sandbox_request_failed", message: "WebSocket upgrade is not available." },
          { status: 500, headers: { "Cache-Control": "no-store" } },
        );
      }
      const typedServer = server as unknown as Server<TakeoverSocketData>;
      const data: TakeoverSocketData = { kind: "sandbox_takeover", sessionId: id, upstream };
      const options: { data: TakeoverSocketData; headers?: Record<string, string> } = { data };
      const upgradeHeaders: Record<string, string> = {};
      if (auth.setCookieHeader !== undefined) {
        upgradeHeaders["Set-Cookie"] = auth.setCookieHeader;
      }
      const rawProtocols = request.headers.get("sec-websocket-protocol");
      if (rawProtocols !== null) {
        const offered = rawProtocols
          .split(",")
          .map((item) => item.trim())
          .filter((item) => item.length > 0);
        if (offered.some((item) => item.toLowerCase() === "binary")) {
          upgradeHeaders["Sec-WebSocket-Protocol"] = "binary";
        }
      }
      if (Object.keys(upgradeHeaders).length > 0) {
        options.headers = upgradeHeaders;
      }
      const upgraded = typedServer.upgrade(request, options);
      if (upgraded) return undefined;
      return Response.json(
        { error: "sandbox_request_failed", message: "WebSocket upgrade failed." },
        { status: 400, headers: { "Cache-Control": "no-store" } },
      );
    }
    const method = request.method.toUpperCase();
    if (method !== "GET" && method !== "HEAD") {
      return Response.json(
        { error: "method_not_allowed", message: "Method not allowed." },
        { status: 405, headers: { Allow: "GET, HEAD", "Cache-Control": "no-store" } },
      );
    }
    const sanitized = this.sanitizeSubpath(subpath);
    if (sanitized === null) {
      return Response.json(
        { error: "invalid_request", message: "Invalid takeover path." },
        { status: 400, headers: { "Cache-Control": "no-store" } },
      );
    }
    return this.proxyHttp(auth, sanitized, method as "GET" | "HEAD", request, upstream);
  }

  private async proxyHttp(
    auth: { readonly setCookieHeader?: string },
    subpath: string,
    method: "GET" | "HEAD",
    request: Request,
    upstream: TakeoverUpstream,
  ): Promise<Response> {
    let result: { readonly status: number; readonly contentType: string; readonly body: Uint8Array };
    try {
      result = await upstream.fetchHttp(subpath, method, request.signal);
    } catch (error) {
      const message =
        error instanceof SandboxError ? error.message : "The takeover upstream request failed.";
      return Response.json(
        { error: "sandbox_request_failed", message },
        { status: 502, headers: { "Cache-Control": "no-store" } },
      );
    }
    const headers: Record<string, string> = {
      "Content-Type": result.contentType || "application/octet-stream",
      "Cache-Control": "no-store",
    };
    if (auth.setCookieHeader !== undefined) headers["Set-Cookie"] = auth.setCookieHeader;
    const noBody = method === "HEAD" || result.status === 204 || result.status === 304;
    return new Response(noBody ? null : result.body, { status: result.status, headers });
  }

  private ensureTimer(): void {
    if (this.sweepTimer !== null) return;
    const timer = setInterval(() => {
      this.sweepExpired();
    }, this.sweepIntervalMs) as ReturnType<typeof setInterval> & { unref?: () => void };
    timer.unref?.();
    this.sweepTimer = timer;
  }

  private clearTimerIfEmpty(): void {
    if (this.sessions.size > 0) return;
    if (this.sweepTimer !== null) {
      clearInterval(this.sweepTimer);
      this.sweepTimer = null;
    }
    this.onSessionsEmpty?.();
  }

  private liveSession(id: string): TakeoverSession | undefined {
    this.sweepExpired();
    const session = this.sessions.get(id);
    if (session === undefined || session.revoked) return undefined;
    if (this.now() >= session.expiresAtMs) return undefined;
    return session;
  }

  private handleOpen(ws: ServerWebSocket<TakeoverSocketData>): void {
    const dataset = ws.data;
    let binding: SocketBinding;
    const handle: TakeoverWebSocketHandle = {
      close: (code, reason) => {
        this.closeBinding(binding, code, reason);
      },
    };
    binding = {
      sessionId: dataset.sessionId,
      ws,
      handle,
      stream: null,
      pending: [],
      pendingBytes: 0,
      closed: false,
    };
    this.bindings.set(ws, binding);
    const session = this.liveSession(dataset.sessionId);
    if (session === undefined) {
      binding.closed = true;
      try {
        ws.close(4001, "Takeover session is not active");
      } catch {
        // Already closed.
      }
      return;
    }
    session.sockets.add(handle);
    this.onActivity?.();
    void dataset.upstream
      .openVncStream({
        onData: (chunk) => {
          if (binding.closed) return;
          try {
            ws.send(chunk);
          } catch {
            this.closeBinding(binding, 1011, "WebSocket send failed");
          }
        },
        onClose: (code, reason) => {
          if (binding.closed) return;
          this.closeBinding(binding, code ?? 1000, reason ?? "");
        },
      })
      .then(
        (stream) => {
          if (binding.closed) {
            try {
              stream.close();
            } catch {
              // Already closed.
            }
            return;
          }
          binding.stream = stream;
          for (const item of binding.pending) {
            if (binding.closed) break;
            stream.send(item);
          }
          binding.pending = [];
          binding.pendingBytes = 0;
        },
        () => {
          if (binding.closed) return;
          this.closeBinding(binding, 1011, "Upstream connection failed");
        },
      );
  }

  private handleMessage(ws: ServerWebSocket<TakeoverSocketData>, message: string | Buffer): void {
    const binding = this.bindings.get(ws);
    if (binding === undefined || binding.closed) return;
    if (this.liveSession(binding.sessionId) === undefined) {
      this.closeBinding(binding, 4001, "Takeover session is not active");
      return;
    }
    this.onActivity?.();
    const data: Uint8Array | string =
      typeof message === "string" ? message : new Uint8Array(message);
    if (binding.stream !== null) {
      binding.stream.send(data);
      return;
    }
    const size =
      typeof data === "string" ? new TextEncoder().encode(data).byteLength : data.byteLength;
    if (binding.pendingBytes + size > MAX_PENDING_SOCKET_BYTES) {
      this.closeBinding(binding, 1009, "Message buffer exceeded");
      return;
    }
    binding.pending.push(data);
    binding.pendingBytes += size;
  }

  private handleSocketClose(
    ws: ServerWebSocket<TakeoverSocketData>,
    code: number,
    reason: string,
  ): void {
    const binding = this.bindings.get(ws);
    if (binding === undefined) return;
    this.closeBinding(binding, code, reason);
  }

  private closeBinding(binding: SocketBinding, code?: number, reason?: string): void {
    if (binding.closed) return;
    binding.closed = true;
    this.bindings.delete(binding.ws);
    const session = this.sessions.get(binding.sessionId);
    if (session !== undefined) session.sockets.delete(binding.handle);
    const stream = binding.stream;
    binding.stream = null;
    binding.pending = [];
    binding.pendingBytes = 0;
    if (stream !== null) {
      try {
        stream.close();
      } catch {
        // Already closed.
      }
    }
    try {
      binding.ws.close(code ?? 1000, reason ?? "");
    } catch {
      // Already closed.
    }
  }
}
