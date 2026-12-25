import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { handleRequest, startServer } from "../src/server.ts";

describe("routes", () => {
  test("GET /health reports ok", async () => {
    const response = handleRequest(new Request("http://localhost/health"));
    expect(response.status).toBe(200);
    const body = (await response.json()) as { status: string; version: string; uptimeSeconds: number };
    expect(body.status).toBe("ok");
    expect(body.version).toBe("0.0.1");
    expect(body.uptimeSeconds).toBeGreaterThanOrEqual(0);
  });

  test("POST /health is rejected", () => {
    const response = handleRequest(new Request("http://localhost/health", { method: "POST" }));
    expect(response.status).toBe(405);
  });

  test("unknown paths return 404", () => {
    const response = handleRequest(new Request("http://localhost/nope"));
    expect(response.status).toBe(404);
  });
});

describe("HTTP server", () => {
  let server: Server<undefined>;

  beforeAll(() => {
    server = startServer(DEFAULT_CONFIG, 0);
  });

  afterAll(() => {
    void server.stop(true);
  });

  test("answers /health over HTTP", async () => {
    const response = await fetch(`http://127.0.0.1:${server.port}/health`);
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ status: "ok" });
  });
});
