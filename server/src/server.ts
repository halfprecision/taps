import type { Server } from "bun";
import { healthResponse } from "./api/health.ts";
import type { App } from "./app.ts";
import { maxAttachmentBytes, type Config } from "./config/config.ts";
import type { TakeoverSocketData } from "./sandbox/takeover.ts";

export function handleRequest(request: Request): Response {
  const url = new URL(request.url);
  if (url.pathname === "/health") {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", { status: 405, headers: { Allow: "GET, HEAD" } });
    }
    return healthResponse();
  }
  return Response.json({ error: "not_found", message: "Not found." }, { status: 404 });
}

export function startServer(config: Config, port: number = config.port, app?: App): Server<undefined> {
  // Handlers enforce their own body limits so a client gets a JSON error;
  // this is only the outer guard against unbounded buffering.
  const maxRequestBodySize = 2 * maxAttachmentBytes(config) + 1024 * 1024;
  const websocket = app?.websocket;
  if (websocket !== undefined) {
    const server = Bun.serve<TakeoverSocketData>({
      hostname: config.host,
      port,
      maxRequestBodySize,
      websocket,
      fetch: (request, server) => {
        if (app === undefined) return handleRequest(request);
        return app.fetch(request, server as unknown as Server<undefined>) as
          | Response
          | undefined
          | Promise<Response | undefined>;
      },
    });
    return server as unknown as Server<undefined>;
  }
  const server = Bun.serve({
    hostname: config.host,
    port,
    maxRequestBodySize,
    fetch: (request, server) => (app === undefined ? handleRequest(request) : app.fetch(request, server)),
  });
  return server;
}
