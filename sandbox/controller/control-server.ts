import type { Server } from "bun";
import type { EgressPolicy } from "./egress-policy.ts";
import type { IdleWatchdog } from "./idle-watchdog.ts";
import type { SandboxConfig } from "./sandbox-config.ts";

export interface ControlServerOptions {
  readonly host?: string;
  readonly port?: number;
  readonly config?: SandboxConfig;
  readonly watchdog: IdleWatchdog;
  readonly egressPolicy: EgressPolicy;
}

export interface ControlServerInfo {
  readonly host: string;
  readonly port: number;
  readonly url: string;
}

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

async function readJsonObject(request: Request): Promise<Record<string, unknown> | null> {
  const text = await request.text();
  if (text.trim() === "") return {};
  try {
    const parsed: unknown = JSON.parse(text);
    if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) return null;
    return parsed as Record<string, unknown>;
  } catch {
    return null;
  }
}

export class ControlServer {
  private readonly host: string;
  private readonly port: number;
  private readonly watchdog: IdleWatchdog;
  private readonly egressPolicy: EgressPolicy;
  private server: Server<undefined> | null = null;
  private startedAtMs = 0;

  constructor(options: ControlServerOptions) {
    const host = options.host ?? options.config?.controlHost;
    const port = options.port ?? options.config?.controlPort;
    if (host === undefined || port === undefined) {
      throw new Error("ControlServer requires host and port, or a SandboxConfig");
    }
    if (host !== "127.0.0.1" && host !== "::1") {
      throw new Error(`ControlServer host must be loopback (127.0.0.1 or ::1), got ${host}`);
    }
    this.host = host;
    this.port = port;
    this.watchdog = options.watchdog;
    this.egressPolicy = options.egressPolicy;
  }

  start(): ControlServerInfo {
    if (this.server === null) {
      this.startedAtMs = Date.now();
      this.server = Bun.serve({
        hostname: this.host,
        port: this.port,
        fetch: (request) => this.handle(request),
      });
    }
    return this.info();
  }

  async stop(): Promise<void> {
    const current = this.server;
    this.server = null;
    if (current !== null) {
      await current.stop(true);
    }
  }

  private info(): ControlServerInfo {
    const server = this.server;
    const port = server?.port ?? this.port;
    const authority = this.host.includes(":") ? `[${this.host}]` : this.host;
    return { host: this.host, port, url: `http://${authority}:${port}` };
  }

  private async handle(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const path = url.pathname;
    const method = request.method.toUpperCase();

    if (method === "GET" && path === "/health") {
      return jsonResponse(200, {
        ok: true,
        uptimeMs: Math.max(0, Date.now() - this.startedAtMs),
        watchdog: this.watchdog.status(),
      });
    }

    if (method === "POST" && path === "/activity") {
      const body = await readJsonObject(request);
      if (body === null) return jsonResponse(400, { ok: false, error: "invalid_json" });
      const rawSource = body["source"];
      const source =
        typeof rawSource === "string" && rawSource.trim() !== "" ? rawSource.trim() : "control_api";
      this.watchdog.recordActivity(source);
      return jsonResponse(200, { ok: true, watchdog: this.watchdog.status() });
    }

    if (method === "POST" && path === "/egress/check") {
      const body = await readJsonObject(request);
      if (body === null) return jsonResponse(400, { ok: false, error: "invalid_json" });
      const rawUrl = body["url"];
      const rawHost = body["host"];
      const rawIp = body["ip"];
      let decision;
      if (typeof rawUrl === "string" && rawUrl.trim() !== "") {
        decision = this.egressPolicy.checkUrl(rawUrl.trim());
      } else if (typeof rawHost === "string" && rawHost.trim() !== "") {
        decision = this.egressPolicy.checkHost(rawHost.trim());
      } else if (typeof rawIp === "string" && rawIp.trim() !== "") {
        decision = this.egressPolicy.checkIp(rawIp.trim());
      } else {
        return jsonResponse(400, { ok: false, error: "missing_target" });
      }
      return jsonResponse(200, { ok: true, decision });
    }

    if (method === "POST" && path === "/shutdown") {
      setTimeout(() => {
        void this.watchdog.shutdown("manual").catch(() => {
          // Shutdown failures are reported by the shutdown caller/logs, not the HTTP response.
        });
      }, 0);
      return jsonResponse(202, { ok: true, shuttingDown: true });
    }

    return jsonResponse(404, { ok: false, error: "not_found" });
  }
}
