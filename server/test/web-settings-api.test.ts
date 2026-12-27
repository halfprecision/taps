import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createApp, type App, type ProviderManagementOptions } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { DEFAULT_WEB_CONFIG, type WebConfig } from "../src/config/web.ts";
import { openDatabase } from "../src/db/database.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { getStoredWebSettings } from "../src/store/web-settings.ts";
import { WebHttpError, type PinnedHttpRequest, type PinnedTransport } from "../src/web/http.ts";
import { WebService } from "../src/web/service.ts";

interface Harness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly web: WebService;
}

const harnesses: Harness[] = [];
const dirs: string[] = [];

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
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function tempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "taps-web-settings-"));
  dirs.push(dir);
  return dir;
}

function fakeKey(prefix: string, suffix: string): string {
  return [prefix, "test", "example", suffix].join("-");
}

interface StartOptions {
  readonly dbPath?: string;
  readonly db?: Database;
  readonly base?: WebConfig;
  readonly management?: ProviderManagementOptions;
  readonly transport?: PinnedTransport;
}

async function startHarness(options: StartOptions = {}): Promise<Harness> {
  const db = options.db ?? openDatabase(options.dbPath ?? ":memory:");
  const base = options.base ?? DEFAULT_WEB_CONFIG;
  const transport: PinnedTransport =
    options.transport ??
    (async (request) => {
      if (request.url.hostname === "api.search.brave.com") {
        return {
          status: 200,
          headers: { "content-type": "application/json" },
          body: Buffer.from(JSON.stringify({ web: { results: [] } })),
          truncated: false,
        };
      }
      return {
        status: 200,
        headers: { "content-type": "application/json" },
        body: Buffer.from(JSON.stringify({ results: [] })),
        truncated: false,
      };
    });
  const web = new WebService({
    config: base,
    db,
    readonly: options.management?.readonly === true,
    requiresAdminToken:
      Boolean(options.management?.adminToken) && options.management?.readonly !== true,
    lookup: async () => [{ address: "93.184.216.34", family: 4 }],
    transport,
  });
  const app = createApp({
    db,
    providers: new ProviderRegistry([]),
    web,
    providerManagement: options.management,
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const h: Harness = { db, app, server, base: `http://127.0.0.1:${server.port}`, web };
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

function patchJson(base: string, body: unknown, headers: Record<string, string> = {}): Promise<Response> {
  return fetch(`${base}/v1/web`, {
    method: "PATCH",
    headers: { "Content-Type": "application/json", ...headers },
    body: JSON.stringify(body),
  });
}

function getWeb(base: string, headers: Record<string, string> = {}): Promise<Response> {
  return fetch(`${base}/v1/web`, { headers });
}

interface WebSearchBody {
  readonly search: {
    readonly provider: string;
    readonly configuredProvider: string;
    readonly activeProvider: string;
    readonly hasBraveApiKey: boolean;
    readonly hasTavilyApiKey: boolean;
    readonly braveApiKeySource: string;
    readonly tavilyApiKeySource: string;
    readonly searxngUrl: string | null;
    readonly searxngUrlSource: string;
    readonly canManage: boolean;
    readonly requiresAdminToken: boolean;
    readonly providers: {
      readonly brave: { readonly configured: boolean };
      readonly tavily: { readonly configured: boolean };
      readonly searxng: { readonly configured: boolean };
    };
  };
}

describe("web settings API auth and read-only mode", () => {
  test("GET and PATCH require the admin token on both routes", async () => {
    const token = ["admin", "test", "token", "1234567890"].join("-");
    const h = await startHarness({ management: { adminToken: token } });
    const noTokenGet = await getWeb(h.base);
    expect(noTokenGet.status).toBe(401);
    expect(await noTokenGet.json()).toMatchObject({ error: "admin_token_required" });
    const wrongGet = await getWeb(h.base, { Authorization: "Bearer wrong-token" });
    expect(wrongGet.status).toBe(401);
    expect(await wrongGet.json()).toMatchObject({ error: "admin_token_invalid" });

    const bearerGet = await getWeb(h.base, { Authorization: `Bearer ${token}` });
    expect(bearerGet.status).toBe(200);
    const headerGet = await getWeb(h.base, { "X-Taps-Admin-Token": token });
    expect(headerGet.status).toBe(200);
    const body = (await headerGet.json()) as WebSearchBody;
    expect(body.search.requiresAdminToken).toBe(true);
    expect(body.search.canManage).toBe(true);

    const noTokenPatch = await patchJson(h.base, { provider: "duckduckgo" });
    expect(noTokenPatch.status).toBe(401);
    expect(await noTokenPatch.json()).toMatchObject({ error: "admin_token_required" });
    const wrongPatch = await patchJson(h.base, { provider: "duckduckgo" }, { Authorization: "Bearer wrong-token" });
    expect(wrongPatch.status).toBe(401);

    const bearerPatch = await patchJson(
      h.base,
      { provider: "duckduckgo" },
      { Authorization: `Bearer ${token}` },
    );
    expect(bearerPatch.status).toBe(200);
    const headerPatch = await patchJson(
      h.base,
      { provider: "duckduckgo" },
      { "X-Taps-Admin-Token": token },
    );
    expect(headerPatch.status).toBe(200);
  });

  test("read-only servers refuse PATCH while GET still succeeds with canManage false", async () => {
    const token = ["admin", "readonly", "token", "abcdef"].join("-");
    const h = await startHarness({ management: { adminToken: token, readonly: true } });
    const response = await getWeb(h.base, { Authorization: `Bearer ${token}` });
    expect(response.status).toBe(200);
    const body = (await response.json()) as WebSearchBody;
    expect(body.search.canManage).toBe(false);
    expect(body.search.requiresAdminToken).toBe(false);

    const patch = await patchJson(
      h.base,
      { provider: "duckduckgo" },
      { Authorization: `Bearer ${token}` },
    );
    expect(patch.status).toBe(403);
    expect(await patch.json()).toMatchObject({
      error: "config_readonly",
      message: "Web search settings are read-only on this server.",
    });
    const noTokenGet = await getWeb(h.base);
    expect(noTokenGet.status).toBe(401);
  });

  test("read-only without an admin token allows GET and refuses PATCH", async () => {
    const h = await startHarness({ management: { readonly: true } });
    const response = await getWeb(h.base);
    expect(response.status).toBe(200);
    expect(((await response.json()) as WebSearchBody).search.canManage).toBe(false);
    const patch = await patchJson(h.base, { provider: "duckduckgo" });
    expect(patch.status).toBe(403);
    expect(await patch.json()).toMatchObject({ error: "config_readonly" });
  });
});

describe("web settings persistence and precedence", () => {
  test("saved values override env immediately, persist across restarts and can be cleared", async () => {
    const dir = tempDir();
    const dbPath = join(dir, "taps.sqlite");
    const envBrave = fakeKey("brave", "envkey");
    const envTavily = fakeKey("tavily", "envkey");
    const savedBrave = fakeKey("brave", "savedkey");
    const savedTavily = fakeKey("tavily", "savedkey");
    const savedSearxng = "https://search.example.test/searx/";
    const base: WebConfig = {
      searchProvider: "duckduckgo",
      braveApiKey: envBrave,
      tavilyApiKey: envTavily,
      timeoutSeconds: 5,
    };
    const seen: PinnedHttpRequest[] = [];
    const transport: PinnedTransport = async (request) => {
      seen.push(request);
      if (request.url.hostname === "api.search.brave.com") {
        return {
          status: 200,
          headers: { "content-type": "application/json" },
          body: Buffer.from(JSON.stringify({ web: { results: [{ title: "B", url: "https://example.com/b", description: "b" }] } })),
          truncated: false,
        };
      }
      if (request.url.hostname === "api.tavily.com") {
        return {
          status: 200,
          headers: { "content-type": "application/json" },
          body: Buffer.from(JSON.stringify({ results: [{ title: "T", url: "https://example.com/t", content: "t" }] })),
          truncated: false,
        };
      }
      return {
        status: 200,
        headers: { "content-type": "application/json" },
        body: Buffer.from(JSON.stringify({ results: [{ title: "S", url: "https://example.com/s", content: "s" }] })),
        truncated: false,
      };
    };
    const signal = new AbortController().signal;
    const first = await startHarness({ dbPath, base, transport });

    const initialText = await (await getWeb(first.base)).text();
    expect(initialText).not.toContain(envBrave);
    expect(initialText).not.toContain(envTavily);
    const initial = JSON.parse(initialText) as WebSearchBody;
    expect(initial.search).toMatchObject({
      provider: "duckduckgo",
      configuredProvider: "duckduckgo",
      hasBraveApiKey: true,
      hasTavilyApiKey: true,
      braveApiKeySource: "env",
      tavilyApiKeySource: "env",
      searxngUrl: null,
      searxngUrlSource: "none",
      canManage: true,
      requiresAdminToken: false,
    });
    expect(initial.search.providers).toMatchObject({
      brave: { configured: true },
      tavily: { configured: true },
      searxng: { configured: false },
    });

    const bravePatch = await patchJson(first.base, { provider: "brave", braveApiKey: savedBrave });
    expect(bravePatch.status).toBe(200);
    const braveText = await bravePatch.text();
    expect(braveText).not.toContain(envBrave);
    expect(braveText).not.toContain(savedBrave);
    expect(JSON.parse(braveText) as WebSearchBody).toMatchObject({
      search: {
        provider: "brave",
        configuredProvider: "brave",
        activeProvider: "brave",
        hasBraveApiKey: true,
        braveApiKeySource: "saved",
        tavilyApiKeySource: "env",
      },
    });

    const braveResult = await first.web.search("query", 3, signal);
    expect(braveResult.provider).toBe("brave");
    const braveRequest = seen.at(-1);
    expect(braveRequest?.url.hostname).toBe("api.search.brave.com");
    expect(braveRequest?.headers["X-Subscription-Token"]).toBe(savedBrave);
    expect(braveRequest?.headers["X-Subscription-Token"]).not.toBe(envBrave);

    const omitPatch = await patchJson(first.base, { provider: "brave" });
    expect(omitPatch.status).toBe(200);
    expect(((await omitPatch.json()) as WebSearchBody).search.hasBraveApiKey).toBe(true);
    expect(getStoredWebSettings(first.db)?.braveApiKey).toBe(savedBrave);

    const tavilyPatch = await patchJson(first.base, {
      provider: "tavily",
      tavilyApiKey: savedTavily,
    });
    expect(tavilyPatch.status).toBe(200);
    const tavilyText = await tavilyPatch.text();
    expect(tavilyText).not.toContain(envTavily);
    expect(tavilyText).not.toContain(savedTavily);
    expect(JSON.parse(tavilyText) as WebSearchBody).toMatchObject({
      search: { provider: "tavily", activeProvider: "tavily", tavilyApiKeySource: "saved" },
    });
    const tavilyResult = await first.web.search("query", 3, signal);
    expect(tavilyResult.provider).toBe("tavily");
    expect(seen.at(-1)?.url.hostname).toBe("api.tavily.com");
    expect(seen.at(-1)?.headers["Authorization"]).toBe(`Bearer ${savedTavily}`);

    const searxngPatch = await patchJson(first.base, { provider: "searxng", searxngUrl: savedSearxng });
    expect(searxngPatch.status).toBe(200);
    const searxngBody = (await searxngPatch.json()) as WebSearchBody;
    expect(searxngBody.search).toMatchObject({
      provider: "searxng",
      searxngUrl: "https://search.example.test/searx",
      searxngUrlSource: "saved",
      providers: { searxng: { configured: true } },
    });
    const searxngResult = await first.web.search("query", 3, signal);
    expect(searxngResult.provider).toBe("searxng");
    expect(seen.at(-1)?.url.toString()).toContain("https://search.example.test/searx/search?q=query");
    await stopHarness(first);

    const second = await startHarness({ dbPath, base, transport });
    const restartedText = await (await getWeb(second.base)).text();
    expect(restartedText).not.toContain(savedBrave);
    expect(restartedText).not.toContain(savedTavily);
    expect(restartedText).not.toContain(envBrave);
    expect(restartedText).not.toContain(envTavily);
    const restarted = JSON.parse(restartedText) as WebSearchBody;
    expect(restarted.search).toMatchObject({
      provider: "searxng",
      hasBraveApiKey: true,
      braveApiKeySource: "saved",
      hasTavilyApiKey: true,
      tavilyApiKeySource: "saved",
      searxngUrl: "https://search.example.test/searx",
      searxngUrlSource: "saved",
    });
    const restartedResult = await second.web.search("persisted", 3, signal);
    expect(restartedResult.provider).toBe("searxng");
    expect(seen.at(-1)?.url.toString()).toContain("https://search.example.test/searx/search?q=persisted");

    const clearBrave = await patchJson(second.base, { clearBraveApiKey: true });
    expect(clearBrave.status).toBe(200);
    const clearBraveBody = (await clearBrave.json()) as WebSearchBody;
    expect(clearBraveBody.search).toMatchObject({
      hasBraveApiKey: true,
      braveApiKeySource: "env",
      providers: { brave: { configured: true } },
    });
    expect(clearBraveBody.search.providers.brave.configured).toBe(true);
    expect(getStoredWebSettings(second.db)?.braveApiKey).toBeNull();

    const clearTavily = await patchJson(second.base, { tavilyApiKey: null });
    expect(clearTavily.status).toBe(200);
    expect(((await clearTavily.json()) as WebSearchBody).search).toMatchObject({
      hasTavilyApiKey: true,
      tavilyApiKeySource: "env",
    });
    expect(getStoredWebSettings(second.db)?.tavilyApiKey).toBeNull();

    const clearSearxng = await patchJson(second.base, { provider: "auto", clearSearxngUrl: true });
    expect(clearSearxng.status).toBe(200);
    expect(((await clearSearxng.json()) as WebSearchBody).search).toMatchObject({
      searxngUrl: null,
      searxngUrlSource: "none",
      providers: { searxng: { configured: false } },
    });
    expect(getStoredWebSettings(second.db)?.searxngUrl).toBeNull();
  });

  test("clearing keys without env values leaves them unset", async () => {
    const h = await startHarness();
    const brave = fakeKey("brave", "alone");
    const tavily = fakeKey("tavily", "alone");
    const set = await patchJson(h.base, {
      provider: "auto",
      braveApiKey: brave,
      tavilyApiKey: tavily,
      searxngUrl: "https://search.example.test",
    });
    expect(set.status).toBe(200);
    expect(((await set.json()) as WebSearchBody).search.activeProvider).toBe("searxng");

    const clearBrave = await patchJson(h.base, { braveApiKey: null });
    expect(clearBrave.status).toBe(200);
    expect(((await clearBrave.json()) as WebSearchBody).search).toMatchObject({
      hasBraveApiKey: false,
      braveApiKeySource: "none",
      providers: { brave: { configured: false } },
    });

    const clearTavily = await patchJson(h.base, { clearTavilyApiKey: true });
    expect(clearTavily.status).toBe(200);
    expect(((await clearTavily.json()) as WebSearchBody).search).toMatchObject({
      hasTavilyApiKey: false,
      tavilyApiKeySource: "none",
      providers: { tavily: { configured: false } },
    });

    const clearSearxng = await patchJson(h.base, { clearSearxngUrl: true });
    expect(clearSearxng.status).toBe(200);
    expect(((await clearSearxng.json()) as WebSearchBody).search).toMatchObject({
      searxngUrl: null,
      searxngUrlSource: "none",
      activeProvider: "duckduckgo",
      providers: { searxng: { configured: false } },
    });
  });
});

describe("web settings validation and secret handling", () => {
  test("validates provider, URLs, clear flags, conflicts and required credentials", async () => {
    const h = await startHarness();
    const key = fakeKey("brave", "validation");
    const badKey = `bad key ${key}`;

    const invalidBodies: unknown[] = [
      {},
      { unknownField: true },
      { provider: "google" },
      { provider: 5 },
      { clearBraveApiKey: "yes" },
      { clearTavilyApiKey: 1 },
      { clearSearxngUrl: null },
      { braveApiKey: 5 },
      { braveApiKey: "" },
      { braveApiKey: badKey },
      { braveApiKey: "x".repeat(2001) },
      { tavilyApiKey: 5 },
      { tavilyApiKey: "line\nbreak" },
      { searxngUrl: 5 },
      { searxngUrl: "" },
      { searxngUrl: "ftp://example.com" },
      { searxngUrl: "https://user:pass@example.com" },
      { searxngUrl: "https://example.com/?a=1" },
      { searxngUrl: "https://example.com/#fragment" },
      { braveApiKey: key, clearBraveApiKey: true },
      { tavilyApiKey: key, clearTavilyApiKey: true },
      { searxngUrl: "https://example.com", clearSearxngUrl: true },
      { provider: "brave" },
      { provider: "tavily" },
      { provider: "searxng" },
    ];
    for (const body of invalidBodies) {
      const response = await patchJson(h.base, body);
      expect(response.status, JSON.stringify(body)).toBe(400);
      const text = await response.text();
      expect(text, JSON.stringify(body)).not.toContain(key);
      expect(text, JSON.stringify(body)).not.toContain(badKey);
    }
    const braveMissing = await patchJson(h.base, { provider: "brave" });
    expect(await braveMissing.json()).toEqual({
      error: "invalid_request",
      message: "Brave Search requires an API key.",
    });
    const tavilyMissing = await patchJson(h.base, { provider: "tavily" });
    expect(await tavilyMissing.json()).toEqual({
      error: "invalid_request",
      message: "Tavily requires an API key.",
    });
    const searxngMissing = await patchJson(h.base, { provider: "searxng" });
    expect(await searxngMissing.json()).toEqual({
      error: "invalid_request",
      message: "SearXNG requires a URL.",
    });
    const wrongMethod = await fetch(`${h.base}/v1/web`, { method: "POST" });
    expect(wrongMethod.status).toBe(405);
    expect(wrongMethod.headers.get("allow")).toContain("PATCH");
  });

  test("raw secrets never appear in responses and saved keys are scrubbed from search errors", async () => {
    const braveKey = fakeKey("brave", "scrub");
    const tavilyKey = fakeKey("tavily", "scrub");
    const seen: PinnedHttpRequest[] = [];
    let failWith: Error | null = null;
    const transport: PinnedTransport = async (request) => {
      seen.push(request);
      if (failWith !== null) throw failWith;
      return {
        status: 200,
        headers: { "content-type": "application/json" },
        body: Buffer.from(
          JSON.stringify({
            web: { results: [{ title: "B", url: "https://example.com/b", description: "b" }] },
            results: [{ title: "T", url: "https://example.com/t", content: "t" }],
          }),
        ),
        truncated: false,
      };
    };
    const h = await startHarness({ transport });
    const patched = await patchJson(h.base, {
      provider: "brave",
      braveApiKey: braveKey,
      tavilyApiKey: tavilyKey,
    });
    expect(patched.status).toBe(200);
    const patchedText = await patched.text();
    expect(patchedText).not.toContain(braveKey);
    expect(patchedText).not.toContain(tavilyKey);
    const getText = await (await getWeb(h.base)).text();
    expect(getText).not.toContain(braveKey);
    expect(getText).not.toContain(tavilyKey);

    const signal = new AbortController().signal;
    expect((await h.web.search("safe", 3, signal)).results.length).toBe(1);
    expect(seen.at(-1)?.headers["X-Subscription-Token"]).toBe(braveKey);

    failWith = new WebHttpError(`upstream failed with ${braveKey} and ${tavilyKey}`);
    let message = "";
    try {
      await h.web.search("fail", 3, signal);
    } catch (error) {
      message = error instanceof Error ? error.message : String(error);
    }
    expect(message).not.toContain(braveKey);
    expect(message).not.toContain(tavilyKey);
    expect(message).toContain("[redacted]");

    const badPatch = await patchJson(h.base, {
      braveApiKey: `${braveKey} bad`,
    });
    expect(badPatch.status).toBe(400);
    expect(await badPatch.text()).not.toContain(braveKey);
  });
});
