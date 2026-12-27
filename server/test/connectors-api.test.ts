import { afterEach, describe, expect, spyOn, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { join } from "node:path";
import { createApp, type App, type ConnectorManagementOptions, type ProviderManagementOptions } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Connector } from "../src/domain/connectors.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { insertConnector } from "../src/store/connectors.ts";
import { createTempDir, type TempDir } from "./support/fake-cli.ts";
import { startMockMcp, waitForFile, waitForGone, writeFakeMcpStdio, type MockMcp, type MockMcpOptions } from "./support/mock-mcp.ts";

interface Harness {
  readonly db: Database;
  readonly app: App & { startConnectors(): void };
  readonly server: Server<undefined>;
  readonly base: string;
}

const harnesses: Harness[] = [];
const mocks: MockMcp[] = [];
const temps: TempDir[] = [];

function temp(): TempDir {
  const t = createTempDir();
  temps.push(t);
  return t;
}

function mock(options: MockMcpOptions = {}): MockMcp {
  const started = startMockMcp(options);
  mocks.push(started);
  return started;
}

async function startHarness(
  options: {
    dbPath?: string;
    connectors?: ConnectorManagementOptions;
    management?: ProviderManagementOptions;
    beforeApp?: (db: Database) => void;
  } = {},
): Promise<Harness> {
  const db = openDatabase(options.dbPath ?? ":memory:");
  options.beforeApp?.(db);
  const app = createApp({
    db,
    providers: new ProviderRegistry([]),
    providerManagement: options.management,
    connectors: options.connectors,
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const h: Harness = { db, app, server, base: `http://127.0.0.1:${server.port}` };
  harnesses.push(h);
  return h;
}

async function stopHarness(h: Harness): Promise<void> {
  const index = harnesses.indexOf(h);
  if (index >= 0) harnesses.splice(index, 1);
  await h.app.shutdown().catch(() => {});
  await h.server.stop(true);
  h.db.close();
}

afterEach(async () => {
  for (const h of harnesses.splice(0)) {
    await h.app.shutdown().catch(() => {});
    await h.server.stop(true);
    try {
      h.db.close();
    } catch {
      // Already closed.
    }
  }
  for (const server of mocks.splice(0)) await server.stop();
  for (const t of temps.splice(0)) t.cleanup();
});

function secret(prefix: string, suffix = "9f2a"): string {
  return `${prefix}-` + "value-".repeat(3) + suffix;
}

function jsonRequest(base: string, path: string, method: string, body?: unknown, headers: Record<string, string> = {}): Promise<Response> {
  const init: RequestInit = {
    method,
    headers: body === undefined ? headers : { "Content-Type": "application/json", ...headers },
  };
  if (body !== undefined) init.body = JSON.stringify(body);
  return fetch(`${base}${path}`, init);
}

async function listConnectors(base: string, headers: Record<string, string> = {}): Promise<Record<string, unknown>> {
  const response = await fetch(`${base}/v1/connectors`, { headers });
  expect(response.status).toBe(200);
  return (await response.json()) as Record<string, unknown>;
}

async function refresh(base: string, id: string, headers: Record<string, string> = {}): Promise<Response> {
  return fetch(`${base}/v1/connectors/${id}/refresh`, { method: "POST", headers });
}

function preview(value: string): string {
  if (value.length >= 16) return `${value.slice(0, 3)}...${value.slice(-4)}`;
  return "...";
}

describe("connectors API", () => {
  test("lists config connectors without exposing their connection fields", async () => {
    const configSecrets = { Authorization: `Bearer ${secret("config", "1111")}`, "X-Config": secret("header", "2222") };
    const config: readonly Connector[] = [
      {
        id: "cfg-http",
        name: "Config HTTP",
        enabled: true,
        transport: "streamable-http",
        url: "https://mcp.example.com/secret-path",
        headers: configSecrets,
      },
      {
        id: "cfg-stdio",
        name: "Config Stdio",
        enabled: true,
        transport: "stdio",
        command: "/opt/private/command",
        args: ["--secret-arg"],
        env: { SECRET_ENV: secret("env", "3333") },
        passEnv: ["SECRET_PASS"],
      },
    ];
    const h = await startHarness({ connectors: { config } });
    const response = await fetch(`${h.base}/v1/connectors`);
    expect(response.status).toBe(200);
    const text = await response.text();
    expect(text).not.toContain("mcp.example.com");
    expect(text).not.toContain("/opt/private/command");
    expect(text).not.toContain("--secret-arg");
    expect(text).not.toContain("Authorization");
    expect(text).not.toContain("X-Config");
    expect(text).not.toContain("SECRET_ENV");
    expect(text).not.toContain("SECRET_PASS");
    for (const value of [...Object.values(configSecrets), secret("env", "3333")]) {
      expect(text).not.toContain(value);
    }
    const body = JSON.parse(text) as {
      connectors: Array<Record<string, unknown>>;
      canManageConnectors: boolean;
      requiresAdminToken: boolean;
      stdioConnectorsAllowed: boolean;
    };
    expect(body.canManageConnectors).toBe(true);
    expect(body.requiresAdminToken).toBe(false);
    expect(body.stdioConnectorsAllowed).toBe(false);
    expect(body.connectors).toEqual([
      {
        id: "cfg-http",
        name: "Config HTTP",
        transport: "streamable-http",
        enabled: true,
        approval: "changes",
        source: "config",
        status: "disconnected",
        lastError: null,
        tools: [],
      },
      {
        id: "cfg-stdio",
        name: "Config Stdio",
        transport: "stdio",
        enabled: true,
        approval: "changes",
        source: "config",
        status: "disabled",
        lastError: "Local command connectors are turned off on this server.",
        tools: [],
      },
    ]);
    expect(body.connectors[0]).not.toHaveProperty("url");
    expect(body.connectors[0]).not.toHaveProperty("headers");
    expect(body.connectors[0]).not.toHaveProperty("createdAt");
  });

  test("creates, patches, refreshes and deletes managed HTTP connectors", async () => {
    const server = mock({ sessions: true });
    const server2 = mock({ sessions: true });
    const h = await startHarness();
    const authValue = `Bearer ${secret("auth", "aaaa")}`;
    const workspace = secret("workspace", "bbbb");
    const secondHeader = secret("second", "cccc");
    const created = await jsonRequest(h.base, "/v1/connectors", "POST", {
      name: "My Notes",
      transport: "streamable-http",
      url: server.url,
      headers: { Authorization: authValue, "X-Workspace": workspace },
    });
    expect(created.status).toBe(201);
    const createdText = await created.text();
    expect(createdText).not.toContain(authValue);
    expect(createdText).not.toContain(workspace);
    const connector = (JSON.parse(createdText) as { connector: Record<string, unknown> }).connector;
    expect(connector).toMatchObject({
      id: "my-notes",
      name: "My Notes",
      transport: "streamable-http",
      enabled: true,
      source: "managed",
      status: "connected",
      lastError: null,
      url: server.url,
      tools: [{ name: "echo", description: "Echo text back.", offeredAs: "mcp__my-notes__echo" }],
      headers: [
        { name: "Authorization", preview: preview(authValue) },
        { name: "X-Workspace", preview: preview(workspace) },
      ],
    });
    expect(typeof connector["createdAt"]).toBe("string");
    expect(typeof connector["updatedAt"]).toBe("string");
    expect(connector).not.toHaveProperty("env");
    expect(server.requests[0]?.headers["authorization"]).toBe(authValue);

    const listed = await fetch(`${h.base}/v1/connectors`);
    const listedText = await listed.text();
    expect(listedText).not.toContain(authValue);
    expect(listedText).not.toContain(workspace);
    expect(listedText).toContain(preview(workspace));

    const patchName = await jsonRequest(h.base, "/v1/connectors/my-notes", "PATCH", { name: "Renamed Notes" });
    expect(patchName.status).toBe(200);
    const patchedName = (await patchName.json()) as { connector: Record<string, unknown> };
    expect(patchedName.connector).toMatchObject({ id: "my-notes", name: "Renamed Notes", status: "connected" });
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);

    const patchMerge = await jsonRequest(h.base, "/v1/connectors/my-notes", "PATCH", {
      headers: { "x-workspace": secondHeader, Authorization: null },
    });
    expect(patchMerge.status).toBe(200);
    const mergedText = await patchMerge.text();
    expect(mergedText).not.toContain(secondHeader);
    expect(mergedText).not.toContain(workspace);
    const merged = (JSON.parse(mergedText) as { connector: Record<string, unknown> }).connector;
    expect(merged["headers"]).toEqual([{ name: "x-workspace", preview: preview(secondHeader) }]);
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(2);
    expect(server.requests.some((request) => request.headers["x-workspace"] === secondHeader)).toBe(true);

    const sameOriginPath = await jsonRequest(h.base, "/v1/connectors/my-notes", "PATCH", {
      url: server.url.replace("/mcp", "/other"),
    });
    expect(sameOriginPath.status).toBe(200);
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(3);
    expect(server.requests.some((request) => request.rpcMethod === "tools/list" && request.path === "/other")).toBe(true);

    const patchNoHeaders = await jsonRequest(h.base, "/v1/connectors/my-notes", "PATCH", { headers: null });
    expect(patchNoHeaders.status).toBe(200);
    expect(((await patchNoHeaders.json()) as { connector: Record<string, unknown> }).connector["headers"]).toEqual([]);
    const moved = await jsonRequest(h.base, "/v1/connectors/my-notes", "PATCH", { url: server2.url });
    expect(moved.status).toBe(200);
    const movedBody = (await moved.json()) as { connector: Record<string, unknown> };
    expect(movedBody.connector).toMatchObject({ url: server2.url, status: "connected" });
    expect(server2.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);

    const refreshResponse = await fetch(`${h.base}/v1/connectors/my-notes/refresh`, {
      method: "POST",
      body: "not json at all",
      headers: { "Content-Type": "text/plain" },
    });
    expect(refreshResponse.status).toBe(200);
    const refreshedText = await refreshResponse.text();
    expect(refreshedText).not.toContain(authValue);
    expect(refreshedText).not.toContain(workspace);
    expect(((JSON.parse(refreshedText) as { connector: Record<string, unknown> }).connector)["status"]).toBe("connected");
    expect(server2.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(2);

    const missingRefresh = await refresh(h.base, "missing");
    expect(missingRefresh.status).toBe(404);
    const deletesBefore = server2.requests.filter((request) => request.method === "DELETE").length;
    const del = await jsonRequest(h.base, "/v1/connectors/my-notes", "DELETE");
    expect(del.status).toBe(204);
    expect(await del.text()).toBe("");
    expect(server2.requests.filter((request) => request.method === "DELETE").length).toBe(deletesBefore + 1);
    expect((await listConnectors(h.base))["connectors"]).toEqual([]);
    expect((await jsonRequest(h.base, "/v1/connectors/my-notes", "DELETE")).status).toBe(404);
  });

  test("requires headers again when changing origin while keeping stored headers", async () => {
    const one = mock();
    const two = mock();
    const h = await startHarness();
    const value = secret("header", "dddd");
    const created = await jsonRequest(h.base, "/v1/connectors", "POST", {
      id: "moved",
      name: "Moved",
      transport: "streamable-http",
      url: one.url,
      headers: { "X-Secret": value },
    });
    expect(created.status).toBe(201);

    const refused = await jsonRequest(h.base, "/v1/connectors/moved", "PATCH", { url: two.url, name: "Nope" });
    expect(refused.status).toBe(400);
    expect(await refused.json()).toEqual({
      error: "headers_required",
      message: "Enter the headers again when you change the server of a connector.",
    });
    expect(await (await fetch(`${h.base}/v1/connectors`)).text()).not.toContain("Nope");
    expect(two.requests).toHaveLength(0);

    const allowedNamed = await jsonRequest(h.base, "/v1/connectors/moved", "PATCH", {
      url: two.url,
      headers: { "x-secret": value },
    });
    expect(allowedNamed.status).toBe(200);
    const allowedText = await allowedNamed.text();
    expect(allowedText).not.toContain(value);
    expect(two.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);

    const three = mock();
    const refusedAgain = await jsonRequest(h.base, "/v1/connectors/moved", "PATCH", { url: three.url });
    expect(refusedAgain.status).toBe(400);
    const removed = await jsonRequest(h.base, "/v1/connectors/moved", "PATCH", { url: three.url, headers: null });
    expect(removed.status).toBe(200);
    expect(three.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);
  });

  test("validates creates, fields, unknown fields, limits and id conflicts", async () => {
    const server = mock();
    const h = await startHarness();
    const cases: Array<{ name: string; body: unknown; status: number; code: string }> = [
      { name: "missing name", body: { transport: "streamable-http", url: server.url }, status: 400, code: "invalid_request" },
      { name: "missing transport", body: { name: "X", url: server.url }, status: 400, code: "invalid_request" },
      { name: "bad transport", body: { name: "X", transport: "sse" }, status: 400, code: "invalid_request" },
      { name: "other transport field", body: { name: "X", transport: "streamable-http", url: server.url, command: "/bin/x" }, status: 400, code: "invalid_request" },
      { name: "no url", body: { name: "X", transport: "streamable-http" }, status: 400, code: "invalid_request" },
      { name: "bad url", body: { name: "X", transport: "streamable-http", url: "ftp://example.com" }, status: 400, code: "invalid_request" },
      { name: "headers not object", body: { name: "X", transport: "streamable-http", url: server.url, headers: [] }, status: 400, code: "invalid_request" },
      { name: "headers non-string", body: { name: "X", transport: "streamable-http", url: server.url, headers: { "X-A": 1 } }, status: 400, code: "invalid_request" },
      { name: "headers refused", body: { name: "X", transport: "streamable-http", url: server.url, headers: { Host: "example.com" } }, status: 400, code: "invalid_request" },
      { name: "headers duplicate case", body: { name: "X", transport: "streamable-http", url: server.url, headers: { "X-A": "1", "x-a": "2" } }, status: 400, code: "invalid_request" },
      { name: "headers empty value", body: { name: "X", transport: "streamable-http", url: server.url, headers: { "X-A": "   " } }, status: 400, code: "invalid_request" },
      { name: "headers newline value", body: { name: "X", transport: "streamable-http", url: server.url, headers: { "X-A": "a\nb" } }, status: 400, code: "invalid_request" },
      { name: "bad id", body: { id: "Bad Id", name: "X", transport: "streamable-http", url: server.url }, status: 400, code: "invalid_request" },
      { name: "non-string id", body: { id: 5, name: "X", transport: "streamable-http", url: server.url }, status: 400, code: "invalid_request" },
      { name: "bad enabled", body: { name: "X", transport: "streamable-http", url: server.url, enabled: "yes" }, status: 400, code: "invalid_request" },
    ];
    for (const item of cases) {
      const response = await jsonRequest(h.base, "/v1/connectors", "POST", item.body);
      expect(response.status, item.name).toBe(item.status);
      expect(((await response.json()) as { error: string }).error, item.name).toBe(item.code);
    }

    const created = await jsonRequest(h.base, "/v1/connectors", "POST", {
      name: "Notes",
      transport: "streamable-http",
      url: server.url,
    });
    expect(created.status).toBe(201);
    expect(((await created.json()) as { connector: { id: string } }).connector.id).toBe("notes");
    const duplicate = await jsonRequest(h.base, "/v1/connectors", "POST", {
      id: "notes",
      name: "Other",
      transport: "streamable-http",
      url: server.url,
    });
    expect(duplicate.status).toBe(409);
    expect(((await duplicate.json()) as { error: string }).error).toBe("connector_exists");

    const duplicateName = await jsonRequest(h.base, "/v1/connectors", "POST", {
      name: "Notes",
      transport: "streamable-http",
      url: server.url,
      enabled: false,
    });
    expect(duplicateName.status).toBe(201);
    expect(((await duplicateName.json()) as { connector: { id: string } }).connector.id).toBe("notes-2");
    const emptyName = await jsonRequest(h.base, "/v1/connectors", "POST", {
      name: "!!!",
      transport: "streamable-http",
      url: server.url,
      enabled: false,
    });
    expect(((await emptyName.json()) as { connector: { id: string } }).connector.id).toBe("connector");

    const config: Connector = {
      id: "cfg",
      name: "Config",
      enabled: false,
      transport: "streamable-http",
      url: "https://example.com/mcp",
      headers: {},
    };
    const withConfig = await startHarness({ connectors: { config: [config] } });
    const conflict = await jsonRequest(withConfig.base, "/v1/connectors", "POST", {
      id: "cfg",
      name: "Clash",
      transport: "streamable-http",
      url: server.url,
    });
    expect(conflict.status).toBe(409);
    const configPatch = await jsonRequest(withConfig.base, "/v1/connectors/cfg", "PATCH", { name: "Nope" });
    expect(configPatch.status).toBe(403);
    expect(await configPatch.json()).toEqual({
      error: "connector_read_only",
      message: "This connector is set in the server's configuration and can only be changed there.",
    });
    const configDelete = await jsonRequest(withConfig.base, "/v1/connectors/cfg", "DELETE");
    expect(configDelete.status).toBe(403);
    const configRefresh = await refresh(withConfig.base, "cfg");
    expect(configRefresh.status).toBe(409);
    expect(await configRefresh.json()).toEqual({
      error: "connector_disabled",
      message: "This connector is turned off.",
    });

    const limited = await startHarness();
    for (let i = 0; i < 32; i += 1) {
      const response = await jsonRequest(limited.base, "/v1/connectors", "POST", {
        id: `c${i}`,
        name: `C${i}`,
        transport: "streamable-http",
        url: "https://example.com/mcp",
        enabled: false,
      });
      expect(response.status).toBe(201);
    }
    const tooMany = await jsonRequest(limited.base, "/v1/connectors", "POST", {
      id: "c32",
      name: "C32",
      transport: "streamable-http",
      url: "https://example.com/mcp",
      enabled: false,
    });
    expect(tooMany.status).toBe(409);
    expect(((await tooMany.json()) as { error: string }).error).toBe("too_many_connectors");
  });

  test("PATCH validation and field rules", async () => {
    const server = mock();
    const h = await startHarness();
    const created = await jsonRequest(h.base, "/v1/connectors", "POST", {
      id: "rules",
      name: "Rules",
      transport: "streamable-http",
      url: server.url,
    });
    expect(created.status).toBe(201);
    expect((await jsonRequest(h.base, "/v1/connectors/rules", "PATCH", {})).status).toBe(400);
    expect((await jsonRequest(h.base, "/v1/connectors/rules", "PATCH", { id: "other" })).status).toBe(400);
    expect((await jsonRequest(h.base, "/v1/connectors/rules", "PATCH", { transport: "stdio" })).status).toBe(400);
    expect((await jsonRequest(h.base, "/v1/connectors/rules", "PATCH", { command: "/bin/x" })).status).toBe(400);
    expect((await jsonRequest(h.base, "/v1/connectors/rules", "PATCH", { url: "not a url" })).status).toBe(400);
    expect((await jsonRequest(h.base, "/v1/connectors/rules", "PATCH", { headers: [] })).status).toBe(400);
    expect((await jsonRequest(h.base, "/v1/connectors/rules", "PATCH", { headers: { "X-A": 4 } })).status).toBe(400);
    expect((await jsonRequest(h.base, "/v1/connectors/missing", "PATCH", { name: "X" })).status).toBe(404);

    const stdioServer = mock();
    const fakeDir = temp();
    const pidFile = join(fakeDir.dir, "server.pid");
    const command = writeFakeMcpStdio({ dir: fakeDir.dir, pidFile });
    const gateOn = await startHarness({ connectors: { allowStdio: true } });
    const envSecret = secret("env", "eeee");
    const createdStdio = await jsonRequest(gateOn.base, "/v1/connectors", "POST", {
      id: "local",
      name: "Local",
      transport: "stdio",
      command,
      args: ["--one"],
      env: { LOCAL_TOKEN: envSecret },
    });
    expect(createdStdio.status).toBe(201);
    const createdText = await createdStdio.text();
    expect(createdText).not.toContain(envSecret);
    const stdio = (JSON.parse(createdText) as { connector: Record<string, unknown> }).connector;
    expect(stdio).toMatchObject({
      id: "local",
      transport: "stdio",
      status: "connected",
      command,
      args: ["--one"],
      env: [{ name: "LOCAL_TOKEN", preview: preview(envSecret) }],
    });
    expect(stdio["tools"]).toEqual([
      { name: "echo", description: "Echo text back.", offeredAs: "mcp__local__echo", access: "read" },
    ]);
    expect((await jsonRequest(gateOn.base, "/v1/connectors/local", "PATCH", { url: server.url })).status).toBe(400);
    expect((await jsonRequest(gateOn.base, "/v1/connectors/local", "PATCH", { headers: {} })).status).toBe(400);
    expect((await jsonRequest(gateOn.base, "/v1/connectors/local", "PATCH", { env: [] })).status).toBe(400);
    const secondEnv = secret("other", "ffff");
    const mergedEnv = await jsonRequest(gateOn.base, "/v1/connectors/local", "PATCH", {
      env: { LOCAL_TOKEN: null, SECOND: secondEnv },
      args: ["--two"],
    });
    expect(mergedEnv.status).toBe(200);
    const mergedEnvText = await mergedEnv.text();
    expect(mergedEnvText).not.toContain(secondEnv);
    expect(((JSON.parse(mergedEnvText) as { connector: Record<string, unknown> }).connector)["env"]).toEqual([
      { name: "SECOND", preview: preview(secondEnv) },
    ]);
    expect(((JSON.parse(mergedEnvText) as { connector: Record<string, unknown> }).connector)["args"]).toEqual(["--two"]);
    const envNull = await jsonRequest(gateOn.base, "/v1/connectors/local", "PATCH", { env: null });
    expect(envNull.status).toBe(200);
    expect(((await envNull.json()) as { connector: Record<string, unknown> }).connector["env"]).toEqual([]);
    const pid = Number(await waitForFile(pidFile));
    const delLocal = await jsonRequest(gateOn.base, "/v1/connectors/local", "DELETE");
    expect(delLocal.status).toBe(204);
    expect(await waitForGone(pid)).toBe(true);
    expect(stdioServer.requests).toHaveLength(0);
    await stopHarness(h);
  });

  test("stdio gate blocks create, patch and refresh but not delete", async () => {
    const h = await startHarness({
      connectors: { allowStdio: false },
      beforeApp(db) {
        insertConnector(db, {
          id: "existing",
          name: "Existing",
          transport: "stdio",
          command: "/bin/echo",
          args: [],
          env: {},
        });
      },
    });
    const post = await jsonRequest(h.base, "/v1/connectors", "POST", {
      name: "Local",
      transport: "stdio",
      command: "/bin/echo",
    });
    expect(post.status).toBe(403);
    expect(await post.json()).toEqual({
      error: "stdio_connectors_disabled",
      message: "Local command connectors are not allowed on this server.",
    });
    const patch = await jsonRequest(h.base, "/v1/connectors/existing", "PATCH", { name: "Nope" });
    expect(patch.status).toBe(403);
    expect(((await patch.json()) as { error: string }).error).toBe("stdio_connectors_disabled");
    const refreshResponse = await refresh(h.base, "existing");
    expect(refreshResponse.status).toBe(403);
    expect(((await refreshResponse.json()) as { error: string }).error).toBe("stdio_connectors_disabled");
    const listed = await listConnectors(h.base);
    expect((listed["connectors"] as Array<Record<string, unknown>>)[0]).toMatchObject({
      id: "existing",
      source: "managed",
      status: "disabled",
      lastError: "Local command connectors are turned off on this server.",
      tools: [],
    });
    const del = await jsonRequest(h.base, "/v1/connectors/existing", "DELETE");
    expect(del.status).toBe(204);
  });

  test("admin token gate, both headers, refresh and read-only", async () => {
    const server = mock();
    const token = "admin-" + "token-".repeat(3) + "value";
    const wrong = "wrong-" + "token-".repeat(3) + "x";
    const h = await startHarness({ management: { adminToken: token } });
    const listing = await listConnectors(h.base);
    expect(listing["canManageConnectors"]).toBe(true);
    expect(listing["requiresAdminToken"]).toBe(true);

    const body = { name: "Auth", transport: "streamable-http", url: server.url };
    for (const item of [
      { headers: {}, code: "admin_token_required", message: "This server needs an admin token to change connectors." },
      { headers: { Authorization: "Basic abc" }, code: "admin_token_required", message: "This server needs an admin token to change connectors." },
      { headers: { Authorization: `Bearer ${wrong}` }, code: "admin_token_invalid", message: "The admin token is not correct." },
      { headers: { "X-Taps-Admin-Token": wrong }, code: "admin_token_invalid", message: "The admin token is not correct." },
    ]) {
      const response = await jsonRequest(h.base, "/v1/connectors", "POST", body, item.headers);
      expect(response.status).toBe(401);
      expect(response.headers.get("www-authenticate")).toBe("Bearer");
      const json = (await response.json()) as { error: string; message: string };
      expect(json).toEqual({ error: item.code, message: item.message });
      expect(JSON.stringify(json)).not.toContain(wrong);
    }
    const providerResponse = await jsonRequest(h.base, "/v1/providers", "POST", {
      kind: "chat-completions",
      name: "No",
      baseUrl: "https://example.com/v1",
    });
    expect(providerResponse.status).toBe(401);
    expect(await providerResponse.json()).toEqual({
      error: "admin_token_required",
      message: "This server needs an admin token to change providers.",
    });
    expect((await listConnectors(h.base))["connectors"]).toEqual([]);

    const unauthRefresh = await refresh(h.base, "missing");
    expect(unauthRefresh.status).toBe(401);
    expect(unauthRefresh.headers.get("www-authenticate")).toBe("Bearer");

    const created = await jsonRequest(h.base, "/v1/connectors", "POST", body, { Authorization: `bEaReR ${token}` });
    expect(created.status).toBe(201);
    const id = ((await created.json()) as { connector: { id: string } }).connector.id;
    const patchX = await jsonRequest(h.base, `/v1/connectors/${id}`, "PATCH", { name: "Patched" }, { "X-Taps-Admin-Token": token });
    expect(patchX.status).toBe(200);
    const patchBearer = await jsonRequest(h.base, `/v1/connectors/${id}`, "PATCH", { name: "Patched 2" }, { Authorization: `Bearer ${token}` });
    expect(patchBearer.status).toBe(200);
    const refreshBearer = await refresh(h.base, id, { Authorization: `Bearer ${token}` });
    expect(refreshBearer.status).toBe(200);
    const refreshX = await refresh(h.base, id, { "X-Taps-Admin-Token": token });
    expect(refreshX.status).toBe(200);
    const createdX = await jsonRequest(h.base, "/v1/connectors", "POST", { ...body, name: "Auth Two" }, { "X-Taps-Admin-Token": token });
    expect(createdX.status).toBe(201);
    const id2 = ((await createdX.json()) as { connector: { id: string } }).connector.id;
    const delBearer = await jsonRequest(h.base, `/v1/connectors/${id}`, "DELETE", undefined, { Authorization: `Bearer ${token}` });
    expect(delBearer.status).toBe(204);
    const delX = await jsonRequest(h.base, `/v1/connectors/${id2}`, "DELETE", undefined, { "X-Taps-Admin-Token": token });
    expect(delX.status).toBe(204);

    const readonly = await startHarness({ management: { adminToken: token, readonly: true } });
    const readonlyList = await listConnectors(readonly.base);
    expect(readonlyList["canManageConnectors"]).toBe(false);
    expect(readonlyList["requiresAdminToken"]).toBe(false);
    const readonlyPost = await jsonRequest(readonly.base, "/v1/connectors", "POST", body, { Authorization: `Bearer ${token}` });
    expect(readonlyPost.status).toBe(403);
    expect(await readonlyPost.json()).toEqual({
      error: "config_readonly",
      message: "Connector settings are read-only on this server.",
    });
    const readonlyRefresh = await refresh(readonly.base, "missing", { Authorization: `Bearer ${token}` });
    expect(readonlyRefresh.status).toBe(403);
    expect(await readonlyRefresh.json()).toEqual({
      error: "config_readonly",
      message: "Connector settings are read-only on this server.",
    });
    const readonlyProvider = await jsonRequest(readonly.base, "/v1/providers", "POST", {
      kind: "chat-completions",
      name: "No",
      baseUrl: "https://example.com/v1",
    }, { Authorization: `Bearer ${token}` });
    expect(readonlyProvider.status).toBe(403);
    expect(await readonlyProvider.json()).toEqual({
      error: "config_readonly",
      message: "Provider settings are read-only on this server.",
    });
  });

  test("failed connections still return a connector without leaking secrets in responses or logs", async () => {
    const headerValue = secret("header", "1234");
    const envValue = secret("env", "5678");
    const failing = mock({ requiredHeader: { name: "X-Key", value: "right" } });
    const h = await startHarness({ connectors: { allowStdio: true } });
    const spies = [spyOn(console, "log"), spyOn(console, "warn"), spyOn(console, "error")].map((spy) =>
      spy.mockImplementation(() => {}),
    );
    const texts: string[] = [];
    try {
      const created = await jsonRequest(h.base, "/v1/connectors", "POST", {
        name: "Failing",
        transport: "streamable-http",
        url: failing.url,
        headers: { "X-Key": headerValue },
      });
      expect(created.status).toBe(201);
      const createdText = await created.text();
      texts.push(createdText);
      expect(JSON.parse(createdText)).toMatchObject({
        connector: { id: "failing", status: "error", lastError: "The connector refused the credentials." },
      });

      const patched = await jsonRequest(h.base, "/v1/connectors/failing", "PATCH", {
        headers: { "X-Key": headerValue + "-patched" },
      });
      expect(patched.status).toBe(200);
      const patchedText = await patched.text();
      texts.push(patchedText);
      expect(JSON.parse(patchedText)).toMatchObject({ connector: { status: "error" } });

      const refreshed = await refresh(h.base, "failing");
      expect(refreshed.status).toBe(200);
      const refreshedText = await refreshed.text();
      texts.push(refreshedText);
      expect(JSON.parse(refreshedText)).toMatchObject({
        connector: { status: "error", lastError: "The connector refused the credentials." },
      });

      const listed = await fetch(`${h.base}/v1/connectors`);
      texts.push(await listed.text());

      const fakeDir = temp();
      const pidFile = join(fakeDir.dir, "server.pid");
      const command = writeFakeMcpStdio({ dir: fakeDir.dir, pidFile });
      const stdio = await jsonRequest(h.base, "/v1/connectors", "POST", {
        id: "local",
        name: "Local",
        transport: "stdio",
        command,
        env: { LOCAL_TOKEN: envValue },
      });
      expect(stdio.status).toBe(201);
      texts.push(await stdio.text());
      const stdioRefresh = await refresh(h.base, "local");
      expect(stdioRefresh.status).toBe(200);
      texts.push(await stdioRefresh.text());
      const pid = Number(await waitForFile(pidFile));
      await jsonRequest(h.base, "/v1/connectors/local", "DELETE");
      expect(await waitForGone(pid)).toBe(true);
    } finally {
      for (const spy of spies) spy.mockRestore();
    }
    const all = texts.join("\n");
    const printed = spies.flatMap((spy) => spy.mock.calls.flat().map((value) => String(value))).join(" ");
    for (const value of [headerValue, headerValue + "-patched", envValue]) {
      expect(all).not.toContain(value);
      expect(printed).not.toContain(value);
    }
  });


  test("approval mode validation, managed patches keep the connection, and config patches allow only approval", async () => {
    const server = mock();
    const h = await startHarness();
    const invalid = await jsonRequest(h.base, "/v1/connectors", "POST", {
      name: "Bad",
      transport: "streamable-http",
      url: server.url,
      approval: "sometimes",
    });
    expect(invalid.status).toBe(400);
    expect(await invalid.json()).toEqual({
      error: "invalid_request",
      message: 'Field "approval" must be changes, always or never.',
    });
    const created = await jsonRequest(h.base, "/v1/connectors", "POST", {
      id: "mode",
      name: "Mode",
      transport: "streamable-http",
      url: server.url,
      approval: "always",
    });
    expect(created.status).toBe(201);
    const createdBody = (await created.json()) as { connector: Record<string, unknown> };
    expect(createdBody.connector).toMatchObject({
      id: "mode",
      approval: "always",
      tools: [{ name: "echo", description: "Echo text back.", offeredAs: "mcp__mode__echo", access: "read" }],
    });
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);
    const badPatch = await jsonRequest(h.base, "/v1/connectors/mode", "PATCH", { approval: "often" });
    expect(badPatch.status).toBe(400);
    expect(await badPatch.json()).toEqual({
      error: "invalid_request",
      message: 'Field "approval" must be changes, always or never.',
    });
    const patched = await jsonRequest(h.base, "/v1/connectors/mode", "PATCH", { approval: "never" });
    expect(patched.status).toBe(200);
    expect(((await patched.json()) as { connector: Record<string, unknown> }).connector["approval"]).toBe("never");
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);

    const config = [
      {
        id: "cfg",
        name: "Config",
        enabled: true,
        transport: "streamable-http" as const,
        url: "https://example.com/mcp",
        headers: {},
      },
    ];
    const withConfig = await startHarness({ connectors: { config } });
    const configPatch = await jsonRequest(withConfig.base, "/v1/connectors/cfg", "PATCH", { approval: "always" });
    expect(configPatch.status).toBe(200);
    expect(((await configPatch.json()) as { connector: Record<string, unknown> }).connector).toMatchObject({
      id: "cfg",
      approval: "always",
    });
    const otherField = await jsonRequest(withConfig.base, "/v1/connectors/cfg", "PATCH", { name: "Nope" });
    expect(otherField.status).toBe(403);
    expect(await otherField.json()).toEqual({
      error: "connector_read_only",
      message: "This connector is set in the server's configuration and can only be changed there.",
    });
    const mixed = await jsonRequest(withConfig.base, "/v1/connectors/cfg", "PATCH", { approval: "never", name: "Nope" });
    expect(mixed.status).toBe(403);
    expect((await jsonRequest(withConfig.base, "/v1/connectors/cfg", "PATCH", {})).status).toBe(400);
    const configListed = await listConnectors(withConfig.base);
    expect((configListed["connectors"] as Array<Record<string, unknown>>)[0]).toMatchObject({
      id: "cfg",
      approval: "always",
    });

    const token = "admin-" + "token-".repeat(3) + "value";
    const guarded = await startHarness({ connectors: { config }, management: { adminToken: token } });
    const noToken = await jsonRequest(guarded.base, "/v1/connectors/cfg", "PATCH", { approval: "never" });
    expect(noToken.status).toBe(401);
    const withToken = await jsonRequest(
      guarded.base,
      "/v1/connectors/cfg",
      "PATCH",
      { approval: "never" },
      { Authorization: `Bearer ${token}` },
    );
    expect(withToken.status).toBe(200);
    const readonly = await startHarness({
      connectors: { config },
      management: { adminToken: token, readonly: true },
    });
    const refused = await jsonRequest(
      readonly.base,
      "/v1/connectors/cfg",
      "PATCH",
      { approval: "never" },
      { Authorization: `Bearer ${token}` },
    );
    expect(refused.status).toBe(403);
    expect(await refused.json()).toEqual({
      error: "config_readonly",
      message: "Connector settings are read-only on this server.",
    });
  });

  test("wrong methods return 405 with Allow and unknown subroutes 404", async () => {
    const h = await startHarness();
    const item = await fetch(`${h.base}/v1/connectors/some`, { method: "GET" });
    expect(item.status).toBe(405);
    expect(item.headers.get("allow")).toBe("PATCH, DELETE");
    const collection = await fetch(`${h.base}/v1/connectors`, { method: "PUT" });
    expect(collection.status).toBe(405);
    expect(collection.headers.get("allow")).toBe("GET, POST");
    const refreshGet = await fetch(`${h.base}/v1/connectors/some/refresh`);
    expect(refreshGet.status).toBe(405);
    expect(refreshGet.headers.get("allow")).toBe("POST");
    const unknown = await fetch(`${h.base}/v1/connectors/some/other`);
    expect(unknown.status).toBe(404);
  });
});
