import type { Server } from "bun";
import { healthResponse } from "./api/health.ts";
import type { App } from "./app.ts";
import type { Config } from "./config/config.ts";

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
  return Bun.serve({
    hostname: config.host,
    port,
    maxRequestBodySize: 1024 * 1024,
    fetch: (request, server) => (app === undefined ? handleRequest(request) : app.fetch(request, server)),
  });
}
