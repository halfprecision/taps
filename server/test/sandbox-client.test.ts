import { describe, expect, test } from "bun:test";
import { SandboxLoopbackBridge, TYPE_DELAY_MS, typingTimeoutMs } from "../src/sandbox/bridge.ts";
import { assertLoopbackHttpUrl, SandboxClient } from "../src/sandbox/client.ts";
import type {
  CommandResult,
  ExecInContainerOptions,
  SandboxRuntimeAdapter,
} from "../src/sandbox/runtime.ts";
import { SandboxError } from "../src/sandbox/types.ts";

function isSandboxError(error: unknown, code?: string): boolean {
  return error instanceof SandboxError && (code === undefined || error.code === code);
}

describe("assertLoopbackHttpUrl", () => {
  test("accepts loopback http URLs and rejects everything else", () => {
    expect(assertLoopbackHttpUrl("http://127.0.0.1:8910").hostname).toBe("127.0.0.1");
    expect(assertLoopbackHttpUrl("http://[::1]:8910").hostname).toBe("[::1]");
    for (const bad of [
      "http://example.com/",
      "http://10.0.0.2/",
      "http://127.0.0.2/",
      "http://localhost/",
      "https://127.0.0.1/",
      "http://user:pass@127.0.0.1/",
      "ftp://127.0.0.1/",
      "not a url",
    ]) {
      expect(() => assertLoopbackHttpUrl(bad), bad).toThrow(SandboxError);
      try {
        assertLoopbackHttpUrl(bad);
      } catch (error) {
        expect(isSandboxError(error, "sandbox_invalid_url")).toBe(true);
      }
    }
    expect(() => new SandboxClient({ baseUrl: "http://example.com" })).toThrow(SandboxError);
  });
});

describe("SandboxClient", () => {
  test("calls every typed method with bearer auth, JSON bodies and binary headers", async () => {
    const requests: Array<{ method: string; path: string; auth: string | null; body: unknown }> = [];
    const png = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3, 4]);
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      async fetch(request) {
        const url = new URL(request.url);
        const text = await request.text();
        requests.push({
          method: request.method,
          path: url.pathname,
          auth: request.headers.get("authorization"),
          body: text === "" ? null : JSON.parse(text),
        });
        switch (url.pathname) {
          case "/health":
            return Response.json({
              ok: true,
              uptimeMs: 987,
              watchdog: {
                state: "running",
                idleTimeoutSeconds: 300,
                lastActivityAt: null,
                activityCount: 2,
                lastActivitySource: "egress_proxy",
                idleForSeconds: 5,
                remainingSeconds: 295,
              },
            });
          case "/activity":
            return Response.json({ ok: true });
          case "/egress/check":
            return Response.json({ ok: true, decision: { allowed: false, reason: "blocked by policy" } });
          case "/shutdown":
            return Response.json({ ok: true, shuttingDown: true }, { status: 202 });
          case "/browser/open":
            return Response.json({ ok: true, url: (JSON.parse(text) as { url: string }).url });
          case "/browser/snapshot":
            return Response.json({
              snapshot: {
                version: 1,
                capturedAt: "2026-01-01T00:00:00.000Z",
                app: "chromium",
                nodes: [
                  {
                    id: "n1",
                    role: "button",
                    name: "Go",
                    bounds: { x: 0, y: 0, width: 20, height: 10 },
                    center: { x: 10, y: 5 },
                    states: ["visible"],
                  },
                ],
              },
              summary: 'n1 button "Go" (10,5) [visible]',
              screenshot: { mimeType: "image/png", width: 1280, height: 800, sizeBytes: 1234 },
            });
          case "/browser/screenshot":
            return new Response(png, {
              headers: {
                "Content-Type": "image/png",
                "X-Taps-Image-Width": "1280",
                "X-Taps-Image-Height": "800",
              },
            });
          case "/browser/act":
            return Response.json({ ok: true, action: "click" });
          default:
            return new Response("not found", { status: 404 });
        }
      },
    });
    try {
      const client = new SandboxClient({
        baseUrl: `http://127.0.0.1:${server.port}/`,
        authToken: "secret-bridge-token",
        timeoutMs: 2000,
      });
      const health = await client.health();
      expect(health.uptimeMs).toBe(987);
      expect(health.watchdog.remainingSeconds).toBe(295);
      await client.recordActivity("browser_open");
      expect(await client.checkEgress({ url: "https://example.com/" })).toEqual({
        allowed: false,
        reason: "blocked by policy",
      });
      await client.shutdown();
      expect(await client.openUrl("https://example.com/")).toEqual({
        ok: true,
        url: "https://example.com/",
      });
      const snapshot = await client.snapshot({ maxNodes: 10, maxDepth: 4, includeScreenshot: true });
      expect(snapshot.summary).toContain("button");
      expect(snapshot.screenshot).toEqual({
        mimeType: "image/png",
        width: 1280,
        height: 800,
        sizeBytes: 1234,
      });
      const screenshot = await client.screenshot();
      expect(screenshot.width).toBe(1280);
      expect(screenshot.height).toBe(800);
      expect(screenshot.sizeBytes).toBe(png.byteLength);
      expect([...screenshot.data]).toEqual([...png]);
      const acted = await client.act({ action: "click", x: 10, y: 20 });
      expect(acted).toEqual({ ok: true, action: "click" });
      expect(requests.map((item) => item.path)).toEqual([
        "/health",
        "/activity",
        "/egress/check",
        "/shutdown",
        "/browser/open",
        "/browser/snapshot",
        "/browser/screenshot",
        "/browser/act",
      ]);
      for (const item of requests) {
        expect(item.auth).toBe("Bearer secret-bridge-token");
      }
      expect(requests[1]?.body).toEqual({ source: "browser_open" });
      expect(requests[5]?.body).toEqual({ maxNodes: 10, maxDepth: 4, includeScreenshot: true });
      expect(requests[7]?.body).toEqual({ action: "click", x: 10, y: 20 });
    } finally {
      await server.stop(true);
    }
  });

  test("rejects non-2xx responses and oversized bodies", async () => {
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      fetch(request) {
        const url = new URL(request.url);
        if (url.pathname === "/error" || url.pathname === "/error/health") {
          return new Response("nope", { status: 503 });
        }
        if (url.pathname === "/large" || url.pathname === "/large/health") {
          return Response.json({
            ok: true,
            uptimeMs: 1,
            watchdog: {
              state: "running",
              idleTimeoutSeconds: 300,
              lastActivityAt: null,
              activityCount: 0,
              lastActivitySource: null,
              idleForSeconds: 0,
              remainingSeconds: 300,
            },
            padding: "x".repeat(500),
          });
        }
        return Response.json({ ok: true, uptimeMs: 1, watchdog: { state: "running" } });
      },
    });
    try {
      const errorClient = new SandboxClient({ baseUrl: `http://127.0.0.1:${server.port}/error` });
      await expect(errorClient.health()).rejects.toMatchObject({ code: "sandbox_request_failed" });

      const largeClient = new SandboxClient({
        baseUrl: `http://127.0.0.1:${server.port}/large`,
        maxJsonBytes: 64,
      });
      await expect(largeClient.health()).rejects.toThrow("size limit");
    } finally {
      await server.stop(true);
    }
  });

  test("rejects redirect responses without following them", async () => {
    let hitRedirectTarget = false;
    let serverPort = 0;
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      fetch(request) {
        const url = new URL(request.url);
        if (url.pathname === "/other") {
          hitRedirectTarget = true;
          return Response.json({ ok: true, uptimeMs: 1, watchdog: {} });
        }
        return new Response(null, {
          status: 302,
          headers: { Location: `http://127.0.0.1:${serverPort}/other` },
        });
      },
    });
    serverPort = server.port ?? 0;
    try {
      const client = new SandboxClient({ baseUrl: `http://127.0.0.1:${server.port}` });
      let caught: unknown;
      try {
        await client.health();
      } catch (error) {
        caught = error;
      }
      expect(isSandboxError(caught, "sandbox_request_failed")).toBe(true);
      expect((caught as Error).message).toBe("Redirects are not allowed on the sandbox loopback client.");
      expect(hitRedirectTarget).toBe(false);
    } finally {
      await server.stop(true);
    }
  });

  test("times out slow requests", async () => {
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      async fetch() {
        await new Promise((resolve) => setTimeout(resolve, 250));
        return Response.json({ ok: true, uptimeMs: 1, watchdog: {} });
      },
    });
    try {
      const client = new SandboxClient({
        baseUrl: `http://127.0.0.1:${server.port}`,
        timeoutMs: 40,
      });
      await expect(client.health()).rejects.toThrow("timed out");
    } finally {
      await server.stop(true);
    }
  });

  test("wraps connection failures safely", async () => {
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      fetch() {
        return new Response("ok");
      },
    });
    const port = server.port;
    await server.stop(true);
    const client = new SandboxClient({ baseUrl: `http://127.0.0.1:${port}`, timeoutMs: 200 });
    await expect(client.health()).rejects.toThrow("The sandbox request failed.");
  });

  test("scales bridge and client timeouts for maximum-length typing inputs", async () => {
    expect(typingTimeoutMs(2048)).toBeGreaterThan(2048 * TYPE_DELAY_MS);
    expect(typingTimeoutMs(1000)).toBeGreaterThan(1000 * TYPE_DELAY_MS);

    const execCalls: Array<{ argv: readonly string[]; timeoutMs: number | undefined }> = [];
    const fakeAdapter = {
      execInContainer: async (
        _runtime: string,
        _container: string,
        argv: readonly string[],
        options?: ExecInContainerOptions,
      ): Promise<CommandResult> => {
        execCalls.push({ argv, timeoutMs: options?.timeoutMs });
        if (argv[0] === "xdotool" && argv[1] === "search") {
          return {
            exitCode: 0,
            stdout: new TextEncoder().encode("12345\n"),
            stderr: new Uint8Array(0),
          };
        }
        return {
          exitCode: 0,
          stdout: new TextEncoder().encode('{"ok":true}'),
          stderr: new Uint8Array(0),
        };
      },
    } as unknown as SandboxRuntimeAdapter;

    const bridge = new SandboxLoopbackBridge({
      runtime: "docker",
      containerName: "taps-sandbox",
      adapter: fakeAdapter,
    });
    try {
      const client = new SandboxClient({
        baseUrl: bridge.url,
        authToken: bridge.token,
        timeoutMs: 2000,
      });
      const longUrl = `https://example.com/${"a".repeat(2020)}`;
      expect(longUrl.length).toBe(2040);
      await client.openUrl(longUrl);
      const longText = "x".repeat(1000);
      await client.act({ action: "type", text: longText });

      const typeCalls = execCalls.filter((call) => call.argv[0] === "xdotool" && call.argv[1] === "type");
      expect(typeCalls).toHaveLength(2);
      expect(typeCalls[0]?.argv).toContain(String(TYPE_DELAY_MS));
      expect(typeCalls[0]?.timeoutMs).toBe(typingTimeoutMs(longUrl.length));
      expect(typeCalls[1]?.argv).toContain(String(TYPE_DELAY_MS));
      expect(typeCalls[1]?.timeoutMs).toBe(typingTimeoutMs(longText.length));
    } finally {
      await bridge.stop();
    }

    const slowServer = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      async fetch(request) {
        const url = new URL(request.url);
        await new Promise((resolve) => setTimeout(resolve, 80));
        if (url.pathname === "/browser/open") {
          const body = (await request.json()) as { url: string };
          return Response.json({ ok: true, url: body.url });
        }
        return Response.json({ ok: true, action: "type" });
      },
    });
    try {
      const shortClient = new SandboxClient({
        baseUrl: `http://127.0.0.1:${slowServer.port}`,
        timeoutMs: 30,
      });
      await expect(shortClient.openUrl("https://example.com/slow")).resolves.toEqual({
        ok: true,
        url: "https://example.com/slow",
      });
      await expect(shortClient.act({ action: "type", text: "hello" })).resolves.toEqual({
        ok: true,
        action: "type",
      });
    } finally {
      await slowServer.stop(true);
    }
  });
});
