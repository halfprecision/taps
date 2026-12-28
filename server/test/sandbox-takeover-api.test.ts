import { describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createApp, type App } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { DEFAULT_SANDBOX_CONFIG, type SandboxConfig } from "../src/config/sandbox.ts";
import { openDatabase } from "../src/db/database.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { SandboxManager } from "../src/sandbox/manager.ts";
import { LoopbackTakeoverUpstream } from "../src/sandbox/takeover.ts";
import { startServer } from "../src/server.ts";
import { runBrowserTool } from "../src/turns/browser-tools.ts";
import { MockDriver } from "./support/mock-driver.ts";

interface ControllerState {
  healthOk: boolean;
  healthCalls: number;
  activitySources: string[];
  snapshots: number;
  shutdownCalls: number;
  opened: string[];
  acts: unknown[];
}

interface FakeController {
  readonly server: ReturnType<typeof Bun.serve>;
  readonly baseUrl: string;
  readonly state: ControllerState;
}

function startController(): FakeController {
  const state: ControllerState = {
    healthOk: true,
    healthCalls: 0,
    activitySources: [],
    snapshots: 0,
    shutdownCalls: 0,
    opened: [],
    acts: [],
  };
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request) {
      const url = new URL(request.url);
      if (url.pathname === "/health") {
        state.healthCalls += 1;
        if (!state.healthOk) {
          return Response.json({ ok: false }, { status: 503 });
        }
        return Response.json({
          ok: true,
          uptimeMs: 100,
          watchdog: {
            state: "running",
            idleTimeoutSeconds: 300,
            lastActivityAt: null,
            activityCount: 0,
            lastActivitySource: null,
            idleForSeconds: 0,
            remainingSeconds: 280,
          },
        });
      }
      if (url.pathname === "/activity") {
        const body = (await request.json()) as { source?: string };
        state.activitySources.push(body.source ?? "");
        return Response.json({ ok: true });
      }
      if (url.pathname === "/shutdown") {
        state.shutdownCalls += 1;
        return Response.json({ ok: true, shuttingDown: true }, { status: 202 });
      }
      if (url.pathname === "/browser/open") {
        const body = (await request.json()) as { url: string };
        state.opened.push(body.url);
        return Response.json({ ok: true, url: body.url });
      }
      if (url.pathname === "/browser/snapshot") {
        state.snapshots += 1;
        return Response.json({
          snapshot: {
            version: 1,
            capturedAt: "2026-01-01T00:00:00.000Z",
            app: "chromium",
            nodes: [],
          },
          summary: 'n1 button "Go" (10,5) [visible]',
          screenshot: null,
        });
      }
      if (url.pathname === "/browser/act") {
        const body = (await request.json()) as unknown;
        state.acts.push(body);
        return Response.json({ ok: true, action: (body as { action: string }).action });
      }
      return new Response("not found", { status: 404 });
    },
  });
  return { server, baseUrl: `http://127.0.0.1:${server.port}`, state };
}

interface FakeNoVncState {
  readonly sockets: Set<unknown>;
  readonly httpPaths: string[];
}

interface FakeNoVnc {
  readonly server: ReturnType<typeof Bun.serve>;
  readonly baseUrl: string;
  readonly state: FakeNoVncState;
}

function startFakeNoVnc(): FakeNoVnc {
  const state: FakeNoVncState = { sockets: new Set(), httpPaths: [] };
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    fetch(request, serverInstance) {
      const url = new URL(request.url);
      if (url.pathname === "/websockify") {
        if (serverInstance.upgrade(request)) return;
        return new Response("upgrade failed", { status: 400 });
      }
      state.httpPaths.push(url.pathname);
      if (url.pathname === "/vnc.html") {
        return new Response("<html>noVNC</html>", {
          headers: { "Content-Type": "text/html; charset=utf-8" },
        });
      }
      if (url.pathname === "/app.js") {
        return new Response("console.log('novnc');", {
          headers: { "Content-Type": "application/javascript" },
        });
      }
      return new Response("missing", { status: 404 });
    },
    websocket: {
      open(ws) {
        state.sockets.add(ws);
      },
      message(ws, message) {
        if (typeof message === "string") ws.send(`echo:${message}`);
        else ws.send(message);
      },
      close(ws) {
        state.sockets.delete(ws);
      },
    },
  });
  return { server, baseUrl: `http://127.0.0.1:${server.port}`, state };
}

interface Harness {
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly db: Database;
  readonly manager: SandboxManager;
  readonly controller: FakeController;
  readonly novnc: FakeNoVnc;
  readonly adminToken: string;
  readonly close: () => Promise<void>;
}

async function makeHarness(
  options: {
    readonly adminToken?: string;
    readonly now?: () => number;
    readonly config?: Partial<SandboxConfig>;
    readonly takeoverKeepaliveIntervalMs?: number;
  } = {},
): Promise<Harness> {
  const controller = startController();
  const novnc = startFakeNoVnc();
  const adminToken = options.adminToken ?? "admin-secret-123";
  const db = openDatabase(":memory:");
  const manager = new SandboxManager({
    config: {
      ...DEFAULT_SANDBOX_CONFIG,
      enabled: true,
      takeoverTtlSeconds: 300,
      controllerUrl: controller.baseUrl,
      ...options.config,
    },
    takeoverUpstream: new LoopbackTakeoverUpstream(novnc.baseUrl),
    ...(options.takeoverKeepaliveIntervalMs === undefined
      ? {}
      : { takeoverKeepaliveIntervalMs: options.takeoverKeepaliveIntervalMs }),
    ...(options.now === undefined ? {} : { now: options.now }),
  });
  const app = createApp({
    db,
    providers: new ProviderRegistry([new MockDriver([])]),
    sandbox: manager,
    providerManagement: { adminToken },
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const base = `http://127.0.0.1:${server.port}`;
  return {
    app,
    server,
    base,
    db,
    manager,
    controller,
    novnc,
    adminToken,
    close: async () => {
      await app.shutdown().catch(() => {});
      await server.stop(true).catch(() => {});
      db.close();
      await controller.server.stop(true);
      await novnc.server.stop(true);
    },
  };
}

function adminHeaders(token: string, extra: Record<string, string> = {}): Record<string, string> {
  return { Authorization: `Bearer ${token}`, ...extra };
}

async function createTakeover(
  h: Harness,
  body?: unknown,
): Promise<{ readonly id: string; readonly token: string; readonly ttlSeconds: number; readonly raw: Record<string, unknown> }> {
  const headers: Record<string, string> = adminHeaders(h.adminToken);
  if (body !== undefined) headers["Content-Type"] = "application/json";
  const response = await fetch(`${h.base}/v1/sandbox/takeover`, {
    method: "POST",
    headers,
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  expect(response.status).toBe(201);
  expect(response.headers.get("cache-control")).toBe("no-store");
  const parsed = (await response.json()) as { takeover: Record<string, unknown> };
  return {
    id: parsed.takeover["id"] as string,
    token: parsed.takeover["token"] as string,
    ttlSeconds: parsed.takeover["ttlSeconds"] as number,
    raw: parsed.takeover,
  };
}

function waitForOpen(ws: WebSocket): Promise<void> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error("WebSocket open timed out.")), 2000);
    ws.onopen = () => {
      clearTimeout(timer);
      resolve();
    };
    ws.onerror = () => {
      clearTimeout(timer);
      reject(new Error("WebSocket failed to open."));
    };
  });
}

function waitForMessage(ws: WebSocket): Promise<string> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error("WebSocket message timed out.")), 2000);
    ws.onmessage = (event) => {
      clearTimeout(timer);
      const data = event.data;
      if (typeof data === "string") resolve(data);
      else if (data instanceof ArrayBuffer) resolve(new TextDecoder().decode(new Uint8Array(data)));
      else if (ArrayBuffer.isView(data)) {
        resolve(new TextDecoder().decode(new Uint8Array(data.buffer, data.byteOffset, data.byteLength)));
      } else resolve("");
    };
    ws.onerror = () => {
      clearTimeout(timer);
      reject(new Error("WebSocket error while waiting for message."));
    };
  });
}

function waitForClose(ws: WebSocket): Promise<{ readonly code: number; readonly reason: string }> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error("WebSocket close timed out.")), 2500);
    ws.onclose = (event) => {
      clearTimeout(timer);
      resolve({ code: event.code, reason: event.reason });
    };
    ws.onerror = () => {
      clearTimeout(timer);
      reject(new Error("WebSocket error while waiting for close."));
    };
  });
}

describe("sandbox status API", () => {
  test("requires admin auth, returns no secrets and rejects other methods", async () => {
    const h = await makeHarness();
    try {
      const unauth = await fetch(`${h.base}/v1/sandbox/status`);
      expect(unauth.status).toBe(401);
      const wrong = await fetch(`${h.base}/v1/sandbox/status`, {
        headers: adminHeaders("wrong-token"),
      });
      expect(wrong.status).toBe(401);
      const takeover = await createTakeover(h);
      const response = await fetch(`${h.base}/v1/sandbox/status`, {
        headers: adminHeaders(h.adminToken),
      });
      expect(response.status).toBe(200);
      expect(response.headers.get("cache-control")).toBe("no-store");
      const text = await response.text();
      expect(text).not.toContain(h.adminToken);
      expect(text).not.toContain(takeover.token);
      expect(text).not.toContain(takeover.id);
      const body = JSON.parse(text) as {
        sandbox: {
          enabled: boolean;
          state: string;
          activeTakeoverCount: number;
          takeoverActive: boolean;
          runtime: string | null;
          available: boolean;
        };
      };
      expect(body.sandbox).toMatchObject({
        enabled: true,
        state: "running",
        activeTakeoverCount: 1,
        takeoverActive: true,
        runtime: null,
        available: true,
      });
      const post = await fetch(`${h.base}/v1/sandbox/status`, {
        method: "POST",
        headers: adminHeaders(h.adminToken),
      });
      expect(post.status).toBe(405);
      expect(post.headers.get("allow")).toContain("GET");
    } finally {
      await h.close();
    }
  });
});

describe("sandbox takeover creation and revocation API", () => {
  test("requires admin auth, validates TTL and empty body handling", async () => {
    const h = await makeHarness();
    try {
      const unauth = await fetch(`${h.base}/v1/sandbox/takeover`, { method: "POST" });
      expect(unauth.status).toBe(401);
      const wrong = await fetch(`${h.base}/v1/sandbox/takeover`, {
        method: "POST",
        headers: adminHeaders("wrong-token"),
      });
      expect(wrong.status).toBe(401);

      const empty = await fetch(`${h.base}/v1/sandbox/takeover`, {
        method: "POST",
        headers: adminHeaders(h.adminToken),
      });
      expect(empty.status).toBe(201);
      expect(empty.headers.get("cache-control")).toBe("no-store");
      const emptyBody = (await empty.json()) as { takeover: Record<string, unknown> };
      const takeover = emptyBody.takeover;
      expect(takeover["id"]).toMatch(/^tko_[0-9a-f]{16}$/);
      expect(takeover["token"]).toMatch(/^[0-9a-f]{64}$/);
      expect(takeover["ttlSeconds"]).toBe(300);
      const proxyPath = String(takeover["proxyPath"]);
      const proxyUrl = new URL(proxyPath, "http://127.0.0.1");
      expect(proxyUrl.pathname).toBe(`/v1/sandbox/takeover/${String(takeover["id"])}/novnc/vnc.html`);
      expect(proxyUrl.searchParams.get("path")).toBe(
        `v1/sandbox/takeover/${String(takeover["id"])}/novnc/websockify`,
      );
      expect(proxyUrl.searchParams.get("autoconnect")).toBe("1");
      expect(proxyPath).not.toContain(String(takeover["token"]));
      expect(String(takeover["wsPath"])).toBe(
        `/v1/sandbox/takeover/${String(takeover["id"])}/novnc/websockify`,
      );
      expect(Number.isNaN(Date.parse(String(takeover["createdAt"])))).toBe(false);
      expect(Number.isNaN(Date.parse(String(takeover["expiresAt"])))).toBe(false);
      expect(
        Date.parse(String(takeover["expiresAt"])) - Date.parse(String(takeover["createdAt"])),
      ).toBe(300_000);

      const custom = await createTakeover(h, { ttlSeconds: 60 });
      expect(custom.ttlSeconds).toBe(60);

      for (const badBody of [
        { ttlSeconds: 29 },
        { ttlSeconds: 3601 },
        { ttlSeconds: 1.5 },
        { ttlSeconds: "60" },
        { ttlSeconds: null },
        { extra: true },
      ]) {
        const response = await fetch(`${h.base}/v1/sandbox/takeover`, {
          method: "POST",
          headers: adminHeaders(h.adminToken, { "Content-Type": "application/json" }),
          body: JSON.stringify(badBody),
        });
        expect(response.status, JSON.stringify(badBody)).toBe(400);
      }
      const badJson = await fetch(`${h.base}/v1/sandbox/takeover`, {
        method: "POST",
        headers: adminHeaders(h.adminToken, { "Content-Type": "application/json" }),
        body: "{not json",
      });
      expect(badJson.status).toBe(400);
      const wrongType = await fetch(`${h.base}/v1/sandbox/takeover`, {
        method: "POST",
        headers: adminHeaders(h.adminToken, { "Content-Type": "text/plain" }),
        body: "{\"ttlSeconds\":60}",
      });
      expect(wrongType.status).toBe(415);

      const getTakeover = await fetch(`${h.base}/v1/sandbox/takeover`, {
        method: "GET",
        headers: adminHeaders(h.adminToken),
      });
      expect(getTakeover.status).toBe(405);
    } finally {
      await h.close();
    }
  });

  test("maps disabled and unavailable sandboxes to 409 and 503", async () => {
    const db = openDatabase(":memory:");
    const disabledManager = new SandboxManager({ config: DEFAULT_SANDBOX_CONFIG });
    const disabledApp = createApp({
      db,
      providers: new ProviderRegistry([new MockDriver([])]),
      sandbox: disabledManager,
    });
    try {
      const response = await disabledApp.fetch(
        new Request("http://localhost/v1/sandbox/takeover", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: "{}",
        }),
      );
      expect(response.status).toBe(409);
      expect(((await response.json()) as { error: string }).error).toBe("sandbox_disabled");
    } finally {
      await disabledApp.shutdown();
      db.close();
    }

    const h = await makeHarness();
    try {
      h.controller.state.healthOk = false;
      const unavailable = await fetch(`${h.base}/v1/sandbox/takeover`, {
        method: "POST",
        headers: adminHeaders(h.adminToken),
      });
      expect(unavailable.status).toBe(503);
      expect(((await unavailable.json()) as { error: string }).error).toBe("sandbox_unavailable");
      h.controller.state.healthOk = true;
      const recovered = await createTakeover(h);
      expect(recovered.id.startsWith("tko_")).toBe(true);
    } finally {
      await h.close();
    }
  });

  test("DELETE revokes a takeover and returns 404 for unknown ids", async () => {
    const h = await makeHarness();
    try {
      const takeover = await createTakeover(h);
      const unauth = await fetch(`${h.base}/v1/sandbox/takeover/${takeover.id}`, {
        method: "DELETE",
      });
      expect(unauth.status).toBe(401);
      const revoked = await fetch(`${h.base}/v1/sandbox/takeover/${takeover.id}`, {
        method: "DELETE",
        headers: adminHeaders(h.adminToken),
      });
      expect(revoked.status).toBe(204);
      expect(revoked.headers.get("cache-control")).toBe("no-store");
      const missing = await fetch(`${h.base}/v1/sandbox/takeover/${takeover.id}`, {
        method: "DELETE",
        headers: adminHeaders(h.adminToken),
      });
      expect(missing.status).toBe(404);
      const proxyAfter = await fetch(
        `${h.base}/v1/sandbox/takeover/${takeover.id}/novnc/vnc.html`,
        { headers: adminHeaders(h.adminToken, { "X-Taps-Takeover-Token": takeover.token }) },
      );
      expect(proxyAfter.status).toBe(401);
      const wrongMethod = await fetch(`${h.base}/v1/sandbox/takeover/${takeover.id}`, {
        method: "GET",
        headers: adminHeaders(h.adminToken),
      });
      expect(wrongMethod.status).toBe(405);
    } finally {
      await h.close();
    }
  });
});

describe("takeover HTTP proxy", () => {
  test("authenticates by header, query cookie and cookie and rejects cross-session or traversal", async () => {
    const h = await makeHarness();
    try {
      const sessionA = await createTakeover(h);
      const sessionB = await createTakeover(h);
      const basePathA = `${h.base}/v1/sandbox/takeover/${sessionA.id}/novnc`;

      const unauth = await fetch(`${basePathA}/vnc.html`);
      expect(unauth.status).toBe(401);
      expect(unauth.headers.get("cache-control")).toBe("no-store");

      const adminNotTakeover = await fetch(`${basePathA}/vnc.html`, {
        headers: { Authorization: `Bearer ${h.adminToken}` },
      });
      expect(adminNotTakeover.status).toBe(401);

      const viaBearer = await fetch(`${basePathA}/vnc.html`, {
        headers: { Authorization: `Bearer ${sessionA.token}` },
      });
      expect(viaBearer.status).toBe(200);
      expect(await viaBearer.text()).toBe("<html>noVNC</html>");
      expect(viaBearer.headers.get("cache-control")).toBe("no-store");
      expect(viaBearer.headers.get("set-cookie")).toBeNull();

      const viaHeader = await fetch(`${basePathA}/app.js`, {
        headers: { "X-Taps-Takeover-Token": sessionA.token },
      });
      expect(viaHeader.status).toBe(200);
      expect(await viaHeader.text()).toBe("console.log('novnc');");
      expect(viaHeader.headers.get("cache-control")).toBe("no-store");
      expect(viaHeader.headers.get("set-cookie")).toBeNull();

      const viaQuery = await fetch(`${basePathA}/vnc.html?token=${sessionA.token}`);
      expect(viaQuery.status).toBe(200);
      expect(viaQuery.headers.get("cache-control")).toBe("no-store");
      const setCookie = viaQuery.headers.get("set-cookie") ?? "";
      expect(setCookie).toContain(`taps_takeover_${sessionA.id}=${sessionA.token}`);
      expect(setCookie).toContain("HttpOnly");
      expect(setCookie).toContain("SameSite=Strict");
      expect(setCookie).toContain(`Path=/v1/sandbox/takeover/${sessionA.id}/novnc`);
      expect(setCookie).toMatch(/Max-Age=\d+/);

      const viaCookie = await fetch(`${basePathA}/vnc.html`, {
        headers: { Cookie: `other=1; taps_takeover_${sessionA.id}=${sessionA.token}` },
      });
      expect(viaCookie.status).toBe(200);
      expect(viaCookie.headers.get("set-cookie")).toBeNull();

      const wrongToken = await fetch(`${basePathA}/vnc.html`, {
        headers: { "X-Taps-Takeover-Token": "wrong-token" },
      });
      expect(wrongToken.status).toBe(401);

      const crossSession = await fetch(
        `${h.base}/v1/sandbox/takeover/${sessionB.id}/novnc/vnc.html`,
        { headers: { "X-Taps-Takeover-Token": sessionA.token } },
      );
      expect(crossSession.status).toBe(401);
      const ownSession = await fetch(
        `${h.base}/v1/sandbox/takeover/${sessionB.id}/novnc/vnc.html`,
        { headers: { "X-Taps-Takeover-Token": sessionB.token } },
      );
      expect(ownSession.status).toBe(200);

      const root = await fetch(
        `${h.base}/v1/sandbox/takeover/${sessionA.id}/novnc?token=${sessionA.token}`,
      );
      expect(root.status).toBe(200);
      expect(await root.text()).toBe("<html>noVNC</html>");

      const head = await fetch(`${basePathA}/vnc.html`, {
        method: "HEAD",
        headers: { "X-Taps-Takeover-Token": sessionA.token },
      });
      expect(head.status).toBe(200);
      expect(head.headers.get("cache-control")).toBe("no-store");
      expect(await head.text()).toBe("");

      const missingAsset = await fetch(`${basePathA}/missing.txt`, {
        headers: { "X-Taps-Takeover-Token": sessionA.token },
      });
      expect(missingAsset.status).toBe(404);
      expect(missingAsset.headers.get("cache-control")).toBe("no-store");

      for (const path of [
        "%2e%2e%2fetc%2fpasswd",
        "..%2fsecret",
        "%252e%252e%252fsecret",
        "%5c..%5csecret",
        "bad%00name",
      ]) {
        const response = await fetch(`${basePathA}/${path}`, {
          headers: { "X-Taps-Takeover-Token": sessionA.token },
        });
        expect(response.status, path).toBe(400);
        expect(response.headers.get("cache-control")).toBe("no-store");
      }
      for (const requested of h.novnc.state.httpPaths) {
        expect(requested).not.toContain("..");
        expect(requested).not.toContain("passwd");
        expect(requested).not.toContain("secret");
      }

      const post = await fetch(`${basePathA}/vnc.html`, {
        method: "POST",
        headers: { "X-Taps-Takeover-Token": sessionA.token },
      });
      expect(post.status).toBe(405);
      expect(post.headers.get("allow")).toContain("GET");
    } finally {
      await h.close();
    }
  });
});

describe("takeover WebSocket proxy", () => {
  test("negotiates the binary subprotocol requested by noVNC", async () => {
    const h = await makeHarness();
    try {
      const takeover = await createTakeover(h);
      const wsUrl =
        `ws://127.0.0.1:${h.server.port}/v1/sandbox/takeover/${takeover.id}/novnc/websockify` +
        `?token=${takeover.token}`;
      const ws = new WebSocket(wsUrl, ["binary"]);
      ws.binaryType = "arraybuffer";
      await waitForOpen(ws);
      expect(ws.protocol).toBe("binary");
      const echoPromise = waitForMessage(ws);
      ws.send("rfb");
      expect(await echoPromise).toBe("echo:rfb");
      ws.close();
    } finally {
      await h.close();
    }
  });

  test("relays frames and closes immediately on revocation with 4001", async () => {
    const h = await makeHarness();
    try {
      const takeover = await createTakeover(h);
      const wsUrl =
        `ws://127.0.0.1:${h.server.port}/v1/sandbox/takeover/${takeover.id}/novnc/websockify` +
        `?token=${takeover.token}`;
      const ws = new WebSocket(wsUrl);
      ws.binaryType = "arraybuffer";
      await waitForOpen(ws);
      const echoPromise = waitForMessage(ws);
      ws.send("ping");
      expect(await echoPromise).toBe("echo:ping");

      const closePromise = waitForClose(ws);
      const revoke = await fetch(`${h.base}/v1/sandbox/takeover/${takeover.id}`, {
        method: "DELETE",
        headers: adminHeaders(h.adminToken),
      });
      expect(revoke.status).toBe(204);
      const closed = await closePromise;
      expect(closed.code).toBe(4001);
      expect(closed.reason).toBe("Takeover session revoked");
    } finally {
      await h.close();
    }
  });

  test("closes active WebSockets on expiry with 4002", async () => {
    let fakeNow = Date.now();
    const h = await makeHarness({ now: () => fakeNow });
    try {
      const takeover = await createTakeover(h);
      const ws = new WebSocket(
        `ws://127.0.0.1:${h.server.port}/v1/sandbox/takeover/${takeover.id}/novnc/websockify` +
          `?token=${takeover.token}`,
      );
      ws.binaryType = "arraybuffer";
      await waitForOpen(ws);
      const echoPromise = waitForMessage(ws);
      ws.send("hello");
      expect(await echoPromise).toBe("echo:hello");

      const closePromise = waitForClose(ws);
      fakeNow += 301_000;
      const statusResponse = await fetch(`${h.base}/v1/sandbox/status`, {
        headers: adminHeaders(h.adminToken),
      });
      expect(statusResponse.status).toBe(200);
      const statusBody = (await statusResponse.json()) as {
        sandbox: { activeTakeoverCount: number; takeoverActive: boolean };
      };
      expect(statusBody.sandbox.activeTakeoverCount).toBe(0);
      expect(statusBody.sandbox.takeoverActive).toBe(false);
      const closed = await closePromise;
      expect(closed.code).toBe(4002);
      expect(closed.reason).toBe("Takeover session expired");
    } finally {
      await h.close();
    }
  });

  test("records human_takeover activity while active and stops after revoke", async () => {
    const h = await makeHarness({ takeoverKeepaliveIntervalMs: 30 });
    try {
      expect(h.controller.state.activitySources).toEqual([]);
      const takeover = await createTakeover(h);
      await new Promise((resolve) => setTimeout(resolve, 110));
      const countWhileActive = h.controller.state.activitySources.length;
      expect(countWhileActive).toBeGreaterThanOrEqual(2);
      expect(
        h.controller.state.activitySources.every((source) => source === "human_takeover"),
      ).toBe(true);

      const revoke = await fetch(`${h.base}/v1/sandbox/takeover/${takeover.id}`, {
        method: "DELETE",
        headers: adminHeaders(h.adminToken),
      });
      expect(revoke.status).toBe(204);
      await new Promise((resolve) => setTimeout(resolve, 40));
      const countAfterRevoke = h.controller.state.activitySources.length;
      await new Promise((resolve) => setTimeout(resolve, 110));
      expect(h.controller.state.activitySources.length).toBe(countAfterRevoke);
    } finally {
      await h.close();
    }
  });
});

describe("agent browser tools during takeover", () => {
  test("pauses browser tools while takeover is active and resumes after revoke", async () => {
    const h = await makeHarness();
    try {
      const takeover = await createTakeover(h);
      const paused = await runBrowserTool(
        h.manager,
        "browser_snapshot",
        "{}",
        new AbortController().signal,
      );
      expect(paused).toMatchObject({ valid: true, ok: false });
      expect(paused.output).toContain("paused");
      expect(h.controller.state.snapshots).toBe(0);

      const pausedClose = await runBrowserTool(
        h.manager,
        "browser_close",
        "{}",
        new AbortController().signal,
      );
      expect(pausedClose).toMatchObject({ valid: true, ok: false });
      expect(pausedClose.output).toContain("paused");
      expect(h.controller.state.shutdownCalls).toBe(0);

      const revoke = await fetch(`${h.base}/v1/sandbox/takeover/${takeover.id}`, {
        method: "DELETE",
        headers: adminHeaders(h.adminToken),
      });
      expect(revoke.status).toBe(204);

      const resumed = await runBrowserTool(
        h.manager,
        "browser_snapshot",
        "{}",
        new AbortController().signal,
      );
      expect(resumed).toMatchObject({ valid: true, ok: true });
      expect(h.controller.state.snapshots).toBe(1);
      expect(JSON.parse(resumed.output)["untrusted"]).toBe(true);
    } finally {
      await h.close();
    }
  });
});
