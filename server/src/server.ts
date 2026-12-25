import type { Server } from "bun";
import { healthResponse } from "./api/health.ts";
import type { Config } from "./config/config.ts";

export function handleRequest(request: Request): Response {
  const url = new URL(request.url);
  if (url.pathname === "/health") {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", { status: 405, headers: { Allow: "GET, HEAD" } });
    }
    return healthResponse();
  }
  return Response.json({ error: "not_found" }, { status: 404 });
}

export function startServer(config: Config, port: number = config.port): Server<undefined> {
  return Bun.serve({
    hostname: config.host,
    port,
    fetch: handleRequest,
  });
}
