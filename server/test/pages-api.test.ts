import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createApp, type App } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type {
  Page,
  PageListItem,
  PageRevision,
  PageRevisionListItem,
} from "../src/domain/pages.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { insertPage, listPageRevisions, updatePage } from "../src/store/pages.ts";
import { MockDriver } from "./support/mock-driver.ts";

interface ApiHarness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly bot: Bot;
  readonly other: Bot;
  readonly chat: Chat;
  readonly otherChat: Chat;
}

const running: ApiHarness[] = [];

function harness(): ApiHarness {
  const db = openDatabase(":memory:");
  const app = createApp({ db, providers: new ProviderRegistry([new MockDriver([])]) });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const base = `http://127.0.0.1:${server.port}`;
  const bot = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
  const other = insertBot(db, { name: "B", instructions: "", provider: "mock", model: "m" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
  const otherChat = insertChat(db, { botId: other.id, title: "other chat" });
  const h: ApiHarness = { db, app, server, base, bot, other, chat, otherChat };
  running.push(h);
  return h;
}

afterEach(async () => {
  while (running.length > 0) {
    const h = running.pop();
    if (h === undefined) break;
    await h.app.shutdown().catch(() => {});
    await h.server.stop(true);
    h.db.close();
  }
});

function sendJson(base: string, method: string, path: string, body: unknown): Promise<Response> {
  return fetch(`${base}${path}`, {
    method,
    headers: { "Content-Type": "application/json" },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

async function errorBody(response: Response): Promise<{ error: string; message: string }> {
  return (await response.json()) as { error: string; message: string };
}

async function createPage(
  h: ApiHarness,
  body: Record<string, unknown> = {},
): Promise<Page> {
  const response = await sendJson(h.base, "POST", "/v1/pages", {
    botId: h.bot.id,
    chatId: h.chat.id,
    title: "Page",
    content: "Body",
    ...body,
  });
  expect(response.status).toBe(201);
  return ((await response.json()) as { page: Page }).page;
}

describe("pages HTTP API", () => {
  test("POST /v1/pages creates a page with defaults, validates fields and checks bot/chat after fields", async () => {
    const h = harness();
    const created = await sendJson(h.base, "POST", "/v1/pages", {
      botId: h.bot.id,
      title: "  First  ",
      content: "  body  ",
    });
    expect(created.status).toBe(201);
    const page = ((await created.json()) as { page: Page }).page;
    expect(Object.keys(page).sort()).toEqual([
      "botId",
      "chatId",
      "content",
      "contentType",
      "createdAt",
      "id",
      "summary",
      "title",
      "updatedAt",
      "version",
    ]);
    expect(page).toMatchObject({
      botId: h.bot.id,
      chatId: null,
      title: "First",
      summary: "",
      contentType: "markdown",
      content: "  body  ",
      version: 1,
    });
    expect(page.createdAt).toBe(page.updatedAt);
    expect(listPageRevisions(h.db, page.id, { limit: 10 })[0]?.author).toBe("user");

    const html = "  <!doctype html>\r\n<script>alert('x')</script>\n<p>hi 😀</p>  ";
    const sandbox = await createPage(h, {
      chatId: h.chat.id,
      summary: "  Summary  ",
      contentType: "html-sandbox",
      content: html,
    });
    expect(sandbox).toMatchObject({
      chatId: h.chat.id,
      summary: "Summary",
      contentType: "html-sandbox",
      content: html,
    });
    const fetched = await fetch(`${h.base}/v1/pages/${sandbox.id}`);
    expect(fetched.status).toBe(200);
    expect(((await fetched.json()) as { page: Page }).page.content).toBe(html);

    for (const content of ["{}", "[]", "0", "null"]) {
      const jsonPage = await createPage(h, { contentType: "json-blocks", content });
      expect(jsonPage.content).toBe(content);
    }
    await createPage(h, { contentType: "markdown", content: "not json {" });
    await createPage(h, { contentType: "html-sandbox", content: "not json {" });

    const bad: [unknown, number, string, string][] = [
      [{ title: "t", content: "x" }, 400, "invalid_request", "botId"],
      [{ botId: 5, title: "t", content: "x" }, 400, "invalid_request", "botId"],
      [{ botId: "", title: "t", content: "x" }, 400, "invalid_request", "botId"],
      [{ botId: "missing", title: "t", content: "x" }, 404, "not_found", ""],
      [{ botId: "missing", title: "   ", content: "x" }, 400, "invalid_request", "title"],
      [{ botId: h.bot.id, content: "x" }, 400, "invalid_request", "title"],
      [{ botId: h.bot.id, title: 5, content: "x" }, 400, "invalid_request", "title"],
      [{ botId: h.bot.id, title: "   ", content: "x" }, 400, "invalid_request", "title"],
      [{ botId: h.bot.id, title: "t".repeat(201), content: "x" }, 400, "invalid_request", "title"],
      [{ botId: h.bot.id, title: "a\0b", content: "x" }, 400, "invalid_request", "must not contain NUL"],
      [{ botId: h.bot.id, title: "t" }, 400, "invalid_request", "content"],
      [{ botId: h.bot.id, title: "t", content: 5 }, 400, "invalid_request", "content"],
      [{ botId: h.bot.id, title: "t", content: "x".repeat(200_001) }, 400, "invalid_request", "content"],
      [{ botId: h.bot.id, title: "t", content: "a\0b" }, 400, "invalid_request", "must not contain NUL"],
      [{ botId: h.bot.id, title: "t", content: "x", summary: 5 }, 400, "invalid_request", "summary"],
      [{ botId: h.bot.id, title: "t", content: "x", summary: "s".repeat(501) }, 400, "invalid_request", "summary"],
      [{ botId: h.bot.id, title: "t", content: "x", summary: "a\0b" }, 400, "invalid_request", "summary"],
      [{ botId: h.bot.id, title: "t", content: "x", contentType: 5 }, 400, "invalid_request", "contentType"],
      [{ botId: h.bot.id, title: "t", content: "x", contentType: "text" }, 400, "invalid_request", "markdown"],
      [{ botId: h.bot.id, title: "t", content: "", contentType: "json-blocks" }, 400, "invalid_request", "valid JSON"],
      [{ botId: h.bot.id, title: "t", content: "{bad", contentType: "json-blocks" }, 400, "invalid_request", "valid JSON"],
      [{ botId: h.bot.id, title: "t", content: "x", chatId: 5 }, 400, "invalid_request", "chatId"],
      [{ botId: h.bot.id, title: "t", content: "x", chatId: "" }, 400, "invalid_request", "chatId"],
      [{ botId: h.bot.id, title: "t", content: "x", chatId: "missing" }, 404, "not_found", ""],
      [{ botId: h.bot.id, title: "t", content: "x", extra: 1 }, 400, "invalid_request", "extra"],
    ];
    for (const [body, status, code, fragment] of bad) {
      const response = await sendJson(h.base, "POST", "/v1/pages", body);
      expect(response.status, JSON.stringify(body)).toBe(status);
      const error = await errorBody(response);
      expect(error.error, JSON.stringify(body)).toBe(code);
      if (fragment !== "") expect(error.message, JSON.stringify(body)).toContain(fragment);
    }
    const wrongChat = await sendJson(h.base, "POST", "/v1/pages", {
      botId: h.bot.id,
      chatId: h.otherChat.id,
      title: "t",
      content: "x",
    });
    expect(wrongChat.status).toBe(400);
    expect(await errorBody(wrongChat)).toEqual({
      error: "invalid_request",
      message: "The chat belongs to another bot.",
    });
    const badJson = await sendJson(h.base, "POST", "/v1/pages", "{");
    expect(badJson.status).toBe(400);
    expect((await errorBody(badJson)).error).toBe("invalid_json");
    const wrongMedia = await fetch(`${h.base}/v1/pages`, {
      method: "POST",
      headers: { "Content-Type": "text/plain" },
      body: "{}",
    });
    expect(wrongMedia.status).toBe(415);
  });

  test("field and query limits accept the boundary and refuse one past it", async () => {
    const h = harness();
    const page = await createPage(h, {
      title: "t".repeat(200),
      summary: "s".repeat(500),
      content: "c".repeat(200_000),
      contentType: "html-sandbox",
    });
    expect(page.title).toHaveLength(200);
    expect(page.summary).toHaveLength(500);
    expect(page.content).toHaveLength(200_000);
    const maxTitle = await sendJson(h.base, "POST", "/v1/pages", {
      botId: h.bot.id,
      title: "t".repeat(201),
      content: "x",
    });
    expect(maxTitle.status).toBe(400);
    const maxSummary = await sendJson(h.base, "POST", "/v1/pages", {
      botId: h.bot.id,
      title: "t",
      summary: "s".repeat(501),
      content: "x",
    });
    expect(maxSummary.status).toBe(400);
    const maxContent = await sendJson(h.base, "POST", "/v1/pages", {
      botId: h.bot.id,
      title: "t",
      content: "c".repeat(200_001),
    });
    expect(maxContent.status).toBe(400);

    expect((await fetch(`${h.base}/v1/pages?limit=1`)).status).toBe(200);
    expect((await fetch(`${h.base}/v1/pages?limit=200`)).status).toBe(200);
    for (const query of ["limit=0", "limit=201", "limit=abc"]) {
      const response = await fetch(`${h.base}/v1/pages?${query}`);
      expect(response.status, query).toBe(400);
      expect((await errorBody(response)).error).toBe("invalid_request");
    }
    expect((await fetch(`${h.base}/v1/pages?q=${"q".repeat(500)}`)).status).toBe(200);
    expect((await fetch(`${h.base}/v1/pages?q=${"q".repeat(501)}`)).status).toBe(400);

    expect((await fetch(`${h.base}/v1/pages/${page.id}/revisions?limit=1&before=1`)).status).toBe(200);
    for (const query of ["limit=0", "limit=201", "limit=abc", "before=0", "before=abc", "before=-1"]) {
      const response = await fetch(`${h.base}/v1/pages/${page.id}/revisions?${query}`);
      expect(response.status, query).toBe(400);
      expect((await errorBody(response)).error).toBe("invalid_request");
    }
  });

  test("GET /v1/pages lists without content, orders newest updated first and filters", async () => {
    const h = harness();
    const insert = (
      botId: string,
      chatId: string | null,
      title: string,
      summary: string,
      content: string,
      updatedAt: string,
    ): Page => {
      const page = insertPage(h.db, {
        botId,
        chatId,
        title,
        summary,
        contentType: "markdown",
        content,
        author: "user",
      });
      h.db.run("UPDATE pages SET updated_at = ? WHERE id = ?", [updatedAt, page.id]);
      return page;
    };
    const a1 = insert(h.bot.id, h.chat.id, "Quarterly Report", "Sales are up", "zebra", "2025-01-01T00:00:00.000Z");
    const a2 = insert(h.bot.id, h.chat.id, "Mixed Case", "Under_score", "plain", "2025-01-02T00:00:00.000Z");
    const a3 = insert(h.bot.id, h.otherChat.id, "100% done", "back\\slash", "nothing", "2025-01-02T00:00:00.000Z");
    const a4 = insert(h.bot.id, null, "1000 done", "underXscore", "% and _ chars", "2025-01-03T00:00:00.000Z");
    const b1 = insert(h.other.id, null, "Other bot", "Quarterly Report", "zebra", "2025-01-04T00:00:00.000Z");

    const listIds = async (query: string): Promise<{ status: number; ids: string[]; pages: PageListItem[] }> => {
      const response = await fetch(`${h.base}/v1/pages${query}`);
      const body = (await response.json()) as { pages?: PageListItem[]; error?: string };
      return { status: response.status, ids: body.pages?.map((page) => page.id) ?? [], pages: body.pages ?? [] };
    };

    const all = await listIds("");
    expect(all.status).toBe(200);
    expect(all.ids).toEqual([b1.id, a4.id, a3.id, a2.id, a1.id]);
    for (const item of all.pages) expect("content" in item).toBe(false);
    expect(Object.keys(all.pages[0] ?? {}).sort()).toEqual([
      "botId",
      "chatId",
      "contentType",
      "createdAt",
      "id",
      "summary",
      "title",
      "updatedAt",
      "version",
    ]);

    expect((await listIds(`?botId=${h.bot.id}`)).ids).toEqual([a4.id, a3.id, a2.id, a1.id]);
    expect((await listIds(`?chatId=${h.chat.id}`)).ids).toEqual([a2.id, a1.id]);
    expect((await listIds(`?botId=${h.bot.id}&chatId=${h.otherChat.id}`)).ids).toEqual([a3.id]);
    expect((await listIds("?limit=2")).ids).toEqual([b1.id, a4.id]);
    expect((await listIds("?botId=missing")).ids).toEqual([]);
    expect((await listIds("?chatId=missing")).ids).toEqual([]);
    expect((await listIds("?q=")).ids).toEqual([b1.id, a4.id, a3.id, a2.id, a1.id]);
    expect((await listIds("?q=%20%20")).ids).toEqual([b1.id, a4.id, a3.id, a2.id, a1.id]);
    expect((await listIds("?botId=&chatId=&q=&limit=")).ids).toEqual([b1.id, a4.id, a3.id, a2.id, a1.id]);
    expect((await listIds(`?botId=${h.bot.id}&q=report`)).ids).toEqual([a1.id]);
    expect((await listIds(`?botId=${h.bot.id}&q=SALES`)).ids).toEqual([a1.id]);
    expect((await listIds(`?botId=${h.bot.id}&q=zebra`)).ids).toEqual([a1.id]);
    expect((await listIds(`?botId=${h.bot.id}&q=100%25`)).ids).toEqual([a3.id]);
    expect((await listIds(`?botId=${h.bot.id}&q=_`)).ids).toEqual([a4.id, a2.id]);
    expect((await listIds(`?botId=${h.bot.id}&q=under_score`)).ids).toEqual([a2.id]);
    expect((await listIds(`?botId=${h.bot.id}&q=${encodeURIComponent("back\\slash")}`)).ids).toEqual([a3.id]);
    expect((await listIds(`?botId=${h.bot.id}&q=quarterly&chatId=${h.chat.id}&limit=1`)).ids).toEqual([a1.id]);
  });

  test("GET /v1/pages/:id returns the page or 404", async () => {
    const h = harness();
    const page = await createPage(h, { title: "Read me" });
    const response = await fetch(`${h.base}/v1/pages/${page.id}`);
    expect(response.status).toBe(200);
    expect(((await response.json()) as { page: Page }).page).toEqual(page);
    const missing = await fetch(`${h.base}/v1/pages/missing`);
    expect(missing.status).toBe(404);
    expect(await errorBody(missing)).toEqual({ error: "not_found", message: "Not found." });
  });

  test("PATCH /v1/pages/:id updates partially, versions, validates merged content and checks expectedVersion", async () => {
    const h = harness();
    const page = await createPage(h, { title: "First", summary: "S1", content: "one" });

    const patched = await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, { title: "  Second  " });
    expect(patched.status).toBe(200);
    const v2 = ((await patched.json()) as { page: Page }).page;
    expect(v2).toMatchObject({
      title: "Second",
      summary: "S1",
      contentType: "markdown",
      content: "one",
      version: 2,
    });
    expect(v2.createdAt).toBe(page.createdAt);
    expect(v2.updatedAt >= page.updatedAt).toBe(true);
    expect(listPageRevisions(h.db, page.id, { limit: 10 }).map((revision) => revision.version)).toEqual([2, 1]);

    const badType = await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, {
      contentType: "json-blocks",
    });
    expect(badType.status).toBe(400);
    expect(await errorBody(badType)).toEqual({
      error: "invalid_request",
      message: 'Field "content" must be valid JSON when "contentType" is "json-blocks".',
    });

    const cleared = await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, {
      summary: "",
      content: "  raw  ",
    });
    expect(cleared.status).toBe(200);
    const v3 = ((await cleared.json()) as { page: Page }).page;
    expect(v3).toMatchObject({ summary: "", content: "  raw  ", version: 3 });

    const html = await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, {
      contentType: "html-sandbox",
      content: "  <!doctype html>\r\n<p>→ 😀</p>\r\n",
      expectedVersion: 3,
    });
    expect(html.status).toBe(200);
    const v4 = ((await html.json()) as { page: Page }).page;
    expect(v4).toMatchObject({
      contentType: "html-sandbox",
      content: "  <!doctype html>\r\n<p>→ 😀</p>\r\n",
      version: 4,
    });

    const jsonUpdate = await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, {
      contentType: "json-blocks",
      content: '{"ok":true}',
      expectedVersion: 4,
    });
    expect(jsonUpdate.status).toBe(200);

    const notFound = await sendJson(h.base, "PATCH", "/v1/pages/missing", { title: "X" });
    expect(notFound.status).toBe(404);

    const empty = await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, {});
    expect(empty.status).toBe(400);
    expect(await errorBody(empty)).toEqual({
      error: "invalid_request",
      message: "Provide at least one field to update.",
    });
    const onlyVersion = await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, { expectedVersion: 5 });
    expect(onlyVersion.status).toBe(400);
    expect((await errorBody(onlyVersion)).message).toBe("Provide at least one field to update.");

    const bad: [unknown, number, string, string][] = [
      [{ botId: h.bot.id }, 400, "invalid_request", "Unknown field \"botId\""],
      [{ chatId: h.chat.id, title: "T" }, 400, "invalid_request", "Unknown field \"chatId\""],
      [{ title: "T", extra: 1 }, 400, "invalid_request", "Unknown field \"extra\""],
      [{ title: 5 }, 400, "invalid_request", "title"],
      [{ title: "   " }, 400, "invalid_request", "title"],
      [{ title: "t".repeat(201) }, 400, "invalid_request", "title"],
      [{ title: "a\0b" }, 400, "invalid_request", "must not contain NUL"],
      [{ summary: 5 }, 400, "invalid_request", "summary"],
      [{ summary: "s".repeat(501) }, 400, "invalid_request", "summary"],
      [{ summary: "a\0b" }, 400, "invalid_request", "must not contain NUL"],
      [{ content: 5 }, 400, "invalid_request", "content"],
      [{ content: "x".repeat(200_001) }, 400, "invalid_request", "content"],
      [{ content: "a\0b" }, 400, "invalid_request", "must not contain NUL"],
      [{ contentType: 5 }, 400, "invalid_request", "contentType"],
      [{ contentType: "text" }, 400, "invalid_request", "markdown"],
      [{ title: "T", expectedVersion: "1" }, 400, "invalid_request", "expectedVersion"],
      [{ title: "T", expectedVersion: 0 }, 400, "invalid_request", "expectedVersion"],
      [{ title: "T", expectedVersion: -1 }, 400, "invalid_request", "expectedVersion"],
      [{ title: "T", expectedVersion: 1.5 }, 400, "invalid_request", "expectedVersion"],
      [{ title: "T", expectedVersion: null }, 400, "invalid_request", "expectedVersion"],
      [{ title: "T", expectedVersion: Number.MAX_SAFE_INTEGER + 1 }, 400, "invalid_request", "expectedVersion"],
    ];
    for (const [body, status, code, fragment] of bad) {
      const response = await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, body);
      expect(response.status, JSON.stringify(body)).toBe(status);
      const error = await errorBody(response);
      expect(error.error, JSON.stringify(body)).toBe(code);
      expect(error.message, JSON.stringify(body)).toContain(fragment);
    }

    const current = ((await (await fetch(`${h.base}/v1/pages/${page.id}`)).json()) as { page: Page }).page;
    expect(current.version).toBe(5);
    const conflict = await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, {
      title: "Conflict",
      expectedVersion: 2,
    });
    expect(conflict.status).toBe(409);
    expect(await errorBody(conflict)).toEqual({
      error: "version_conflict",
      message: "The page is at version 5, not 2.",
    });
    expect(((await (await fetch(`${h.base}/v1/pages/${page.id}`)).json()) as { page: Page }).page).toEqual(current);
    expect(listPageRevisions(h.db, page.id, { limit: 10 }).map((revision) => revision.version)).toEqual([
      5, 4, 3, 2, 1,
    ]);

    const huge = await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, {
      title: "Still conflict",
      expectedVersion: Number.MAX_SAFE_INTEGER,
    });
    expect(huge.status).toBe(409);
    expect((await errorBody(huge)).message).toBe(
      `The page is at version 5, not ${Number.MAX_SAFE_INTEGER}.`,
    );
  });

  test("restoring an old revision by PATCHing its values creates a new version", async () => {
    const h = harness();
    const page = await createPage(h, {
      title: "First",
      summary: "S1",
      contentType: "markdown",
      content: "one",
    });
    await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, {
      title: "Second",
      summary: "S2",
      content: "two",
    });
    await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, {
      contentType: "html-sandbox",
      content: "<p>three</p>",
    });
    const oldResponse = await fetch(`${h.base}/v1/pages/${page.id}/revisions/1`);
    expect(oldResponse.status).toBe(200);
    const old = ((await oldResponse.json()) as { revision: PageRevision }).revision;
    expect(old).toMatchObject({
      pageId: page.id,
      version: 1,
      title: "First",
      summary: "S1",
      contentType: "markdown",
      author: "user",
      content: "one",
    });

    const restoredResponse = await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, {
      title: old.title,
      summary: old.summary,
      contentType: old.contentType,
      content: old.content,
      expectedVersion: 3,
    });
    expect(restoredResponse.status).toBe(200);
    const restored = ((await restoredResponse.json()) as { page: Page }).page;
    expect(restored).toMatchObject({
      title: "First",
      summary: "S1",
      contentType: "markdown",
      content: "one",
      version: 4,
    });
    const latest = await fetch(`${h.base}/v1/pages/${page.id}/revisions/4`);
    const latestRevision = ((await latest.json()) as { revision: PageRevision }).revision;
    expect(latestRevision).toMatchObject({
      version: 4,
      title: "First",
      summary: "S1",
      contentType: "markdown",
      content: "one",
      author: "user",
    });
    expect(listPageRevisions(h.db, page.id, { limit: 10 }).map((revision) => revision.version)).toEqual([
      4, 3, 2, 1,
    ]);
  });

  test("DELETE /v1/pages/:id removes the page and its revisions", async () => {
    const h = harness();
    const page = await createPage(h);
    await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, { title: "Updated" });
    const removed = await fetch(`${h.base}/v1/pages/${page.id}`, { method: "DELETE" });
    expect(removed.status).toBe(204);
    expect(await removed.text()).toBe("");
    expect((await fetch(`${h.base}/v1/pages/${page.id}`)).status).toBe(404);
    expect((await fetch(`${h.base}/v1/pages/${page.id}/revisions`)).status).toBe(404);
    const count = h.db
      .query<{ n: number }, [string]>("SELECT COUNT(*) AS n FROM page_revisions WHERE page_id = ?")
      .get(page.id)?.n;
    expect(count).toBe(0);
    expect((await fetch(`${h.base}/v1/pages/${page.id}`, { method: "DELETE" })).status).toBe(404);
    expect((await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, { title: "X" })).status).toBe(404);
  });

  test("revision routes list without content, page with before and return one revision with content", async () => {
    const h = harness();
    const page = await createPage(h, { title: "V1", summary: "S1", content: "  one  " });
    await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, { title: "V2", summary: "S2", content: "two" });
    updatePage(h.db, page.id, { title: "V3", content: "<p>three</p>", contentType: "html-sandbox" }, { author: "assistant" });
    await sendJson(h.base, "PATCH", `/v1/pages/${page.id}`, { title: "V4", content: "four" });

    const revisions = async (query: string): Promise<PageRevisionListItem[]> => {
      const response = await fetch(`${h.base}/v1/pages/${page.id}/revisions${query}`);
      expect(response.status, query).toBe(200);
      const body = (await response.json()) as { revisions: PageRevisionListItem[] };
      for (const revision of body.revisions) expect("content" in revision).toBe(false);
      return body.revisions;
    };
    const all = await revisions("");
    expect(all.map((revision) => revision.version)).toEqual([4, 3, 2, 1]);
    expect(Object.keys(all[0] ?? {}).sort()).toEqual([
      "author",
      "contentType",
      "createdAt",
      "pageId",
      "summary",
      "title",
      "version",
    ]);
    expect(all[1]).toMatchObject({ version: 3, title: "V3", contentType: "html-sandbox", author: "assistant" });
    expect((await revisions("?limit=2")).map((revision) => revision.version)).toEqual([4, 3]);
    expect((await revisions("?before=3")).map((revision) => revision.version)).toEqual([2, 1]);
    expect((await revisions("?limit=1&before=3")).map((revision) => revision.version)).toEqual([2]);
    expect((await revisions("?before=1")).map((revision) => revision.version)).toEqual([]);

    const one = await fetch(`${h.base}/v1/pages/${page.id}/revisions/1`);
    expect(one.status).toBe(200);
    const revision = ((await one.json()) as { revision: PageRevision }).revision;
    expect(revision).toMatchObject({
      pageId: page.id,
      version: 1,
      title: "V1",
      summary: "S1",
      contentType: "markdown",
      author: "user",
      content: "  one  ",
    });
    const htmlRevision = await fetch(`${h.base}/v1/pages/${page.id}/revisions/3`);
    expect(((await htmlRevision.json()) as { revision: PageRevision }).revision.content).toBe("<p>three</p>");

    for (const path of [
      `/v1/pages/${page.id}/revisions/0`,
      `/v1/pages/${page.id}/revisions/99`,
      `/v1/pages/${page.id}/revisions/abc`,
      `/v1/pages/${page.id}/revisions/1.5`,
      `/v1/pages/${page.id}/revisions/-1`,
      `/v1/pages/missing/revisions/1`,
      `/v1/pages/${page.id}/other`,
      `/v1/pages/${page.id}/revisions/1/extra`,
    ]) {
      expect((await fetch(`${h.base}${path}`)).status, path).toBe(404);
    }
    expect((await fetch(`${h.base}/v1/pages/missing/revisions`)).status).toBe(404);
  });

  test("wrong methods return 405 with Allow", async () => {
    const h = harness();
    const page = await createPage(h);
    const cases: [string, string, string][] = [
      [`/v1/pages`, "PUT", "GET, POST"],
      [`/v1/pages`, "PATCH", "GET, POST"],
      [`/v1/pages`, "DELETE", "GET, POST"],
      [`/v1/pages/${page.id}`, "POST", "GET, PATCH, DELETE"],
      [`/v1/pages/${page.id}`, "PUT", "GET, PATCH, DELETE"],
      [`/v1/pages/${page.id}/revisions`, "POST", "GET"],
      [`/v1/pages/${page.id}/revisions`, "DELETE", "GET"],
      [`/v1/pages/${page.id}/revisions/1`, "POST", "GET"],
      [`/v1/pages/${page.id}/revisions/1`, "DELETE", "GET"],
    ];
    for (const [path, method, allow] of cases) {
      const response = await fetch(`${h.base}${path}`, { method });
      expect(response.status, `${method} ${path}`).toBe(405);
      expect(response.headers.get("allow"), `${method} ${path}`).toBe(allow);
      expect((await errorBody(response)).error).toBe("method_not_allowed");
    }
  });
});
