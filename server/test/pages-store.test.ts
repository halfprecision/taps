import { describe, expect, test } from "bun:test";
import { openDatabase } from "../src/db/database.ts";
import {
  checkPageContent,
  isPageContentType,
  MAX_PAGE_CONTENT_LENGTH,
  MAX_PAGE_QUERY_LENGTH,
  MAX_PAGE_SUMMARY_LENGTH,
  MAX_PAGE_TITLE_LENGTH,
  PAGE_CONTENT_TYPES,
  parseExpectedVersion,
  parsePageContent,
  parsePageContentType,
  parsePageQuery,
  parsePageSummary,
  parsePageTitle,
} from "../src/domain/pages.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import {
  getPage,
  getPageRevision,
  insertPage,
  listPageRevisions,
  listPages,
  removePage,
  updatePage,
} from "../src/store/pages.ts";

function setup() {
  const db = openDatabase(":memory:");
  const bot = insertBot(db, { name: "Bot", instructions: "", provider: "mock", model: "m" });
  const other = insertBot(db, { name: "Other", instructions: "", provider: "mock", model: "m" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
  const otherChat = insertChat(db, { botId: bot.id, title: "other chat" });
  return { db, bot, other, chat, otherChat };
}

describe("page domain parsers", () => {
  test("content types and parsers use documented messages and limits", () => {
    expect(PAGE_CONTENT_TYPES).toEqual(["markdown", "json-blocks", "html-sandbox"]);
    expect(isPageContentType("markdown")).toBe(true);
    expect(isPageContentType("html-sandbox")).toBe(true);
    expect(isPageContentType("json-blocks")).toBe(true);
    expect(isPageContentType("text")).toBe(false);
    expect(isPageContentType(5)).toBe(false);
    expect(parsePageContentType("json-blocks")).toEqual({ ok: true, value: "json-blocks" });
    expect(parsePageContentType(5)).toEqual({ ok: false, reason: 'Field "contentType" must be a string.' });
    const badType = parsePageContentType("text");
    expect(badType.ok).toBe(false);
    if (!badType.ok) {
      for (const allowed of PAGE_CONTENT_TYPES) expect(badType.reason).toContain(allowed);
    }

    expect(parsePageTitle("  Title  ")).toEqual({ ok: true, value: "Title" });
    expect(parsePageTitle("x".repeat(MAX_PAGE_TITLE_LENGTH)).ok).toBe(true);
    expect(parsePageTitle("x".repeat(MAX_PAGE_TITLE_LENGTH + 1)).ok).toBe(false);
    expect(parsePageTitle("   ").ok).toBe(false);
    expect(parsePageTitle(5)).toEqual({ ok: false, reason: 'Field "title" must be a string.' });
    expect(parsePageTitle("bad\0title")).toEqual({
      ok: false,
      reason: 'Field "title" must not contain NUL characters.',
    });
    expect(parsePageTitle("surrogate\uD800")).toEqual({ ok: true, value: "surrogate\uFFFD" });

    expect(parsePageSummary("  Summary  ")).toEqual({ ok: true, value: "Summary" });
    expect(parsePageSummary("   ")).toEqual({ ok: true, value: "" });
    expect(parsePageSummary("x".repeat(MAX_PAGE_SUMMARY_LENGTH)).ok).toBe(true);
    expect(parsePageSummary("x".repeat(MAX_PAGE_SUMMARY_LENGTH + 1)).ok).toBe(false);
    expect(parsePageSummary(5)).toEqual({ ok: false, reason: 'Field "summary" must be a string.' });
    expect(parsePageSummary("sum\0mary")).toEqual({
      ok: false,
      reason: 'Field "summary" must not contain NUL characters.',
    });

    expect(parsePageContent("  kept  ")).toEqual({ ok: true, value: "  kept  " });
    expect(parsePageContent("")).toEqual({ ok: true, value: "" });
    expect(parsePageContent("x".repeat(MAX_PAGE_CONTENT_LENGTH)).ok).toBe(true);
    expect(parsePageContent("x".repeat(MAX_PAGE_CONTENT_LENGTH + 1)).ok).toBe(false);
    expect(parsePageContent(5)).toEqual({ ok: false, reason: 'Field "content" must be a string.' });
    expect(parsePageContent("a\0b")).toEqual({
      ok: false,
      reason: 'Field "content" must not contain NUL characters.',
    });
    expect(parsePageContent("pair\uD800")).toEqual({ ok: true, value: "pair\uFFFD" });

    expect(parsePageQuery("  words  ")).toEqual({ ok: true, value: "words" });
    expect(parsePageQuery("   ").ok).toBe(false);
    expect(parsePageQuery("x".repeat(MAX_PAGE_QUERY_LENGTH)).ok).toBe(true);
    expect(parsePageQuery("x".repeat(MAX_PAGE_QUERY_LENGTH + 1)).ok).toBe(false);
    expect(parsePageQuery("q\0x")).toEqual({ ok: false, reason: 'Field "q" must not contain NUL characters.' });
    expect(parsePageQuery(5)).toEqual({ ok: false, reason: 'Field "q" must be a string.' });

    expect(parseExpectedVersion(1)).toEqual({ ok: true, value: 1 });
    expect(parseExpectedVersion(42)).toEqual({ ok: true, value: 42 });
    for (const bad of [0, -1, 1.5, Number.MAX_SAFE_INTEGER + 1, Number.NaN, "1", null, undefined]) {
      expect(parseExpectedVersion(bad).ok).toBe(false);
    }
  });

  test("checkPageContent only parses json-blocks", () => {
    expect(checkPageContent("json-blocks", '{"a":1}')).toBeNull();
    expect(checkPageContent("json-blocks", "0")).toBeNull();
    expect(checkPageContent("json-blocks", "{bad")).toBe(
      'Field "content" must be valid JSON when "contentType" is "json-blocks".',
    );
    expect(checkPageContent("json-blocks", "")).toBe(
      'Field "content" must be valid JSON when "contentType" is "json-blocks".',
    );
    expect(checkPageContent("markdown", "{bad")).toBeNull();
    expect(checkPageContent("html-sandbox", "<not json")).toBeNull();
  });
});

describe("pages store", () => {
  test("insert creates page version 1 and revision 1 with one timestamp", () => {
    const { db, bot, other, chat } = setup();
    const page = insertPage(db, {
      botId: bot.id,
      chatId: chat.id,
      title: "First",
      summary: "Summary",
      contentType: "markdown",
      content: "  body  ",
      author: "assistant",
    });
    expect(page).toMatchObject({
      botId: bot.id,
      chatId: chat.id,
      title: "First",
      summary: "Summary",
      contentType: "markdown",
      content: "  body  ",
      version: 1,
    });
    expect(page.createdAt).toBe(page.updatedAt);
    expect(getPage(db, page.id)).toEqual(page);

    const revisions = listPageRevisions(db, page.id, { limit: 10 });
    expect(revisions).toEqual([
      {
        pageId: page.id,
        version: 1,
        title: "First",
        summary: "Summary",
        contentType: "markdown",
        author: "assistant",
        createdAt: page.createdAt,
      },
    ]);
    expect("content" in (revisions[0] ?? {})).toBe(false);
    expect(getPageRevision(db, page.id, 1)).toEqual({
      pageId: page.id,
      version: 1,
      title: "First",
      summary: "Summary",
      contentType: "markdown",
      author: "assistant",
      createdAt: page.createdAt,
      content: "  body  ",
    });
    expect(getPageRevision(db, page.id, 2)).toBeNull();
    expect(getPageRevision(db, other.id, 1)).toBeNull();

    const noChat = insertPage(db, {
      botId: bot.id,
      title: "No chat",
      contentType: "html-sandbox",
      content: "<p>hi</p>",
      author: "user",
    });
    expect(noChat.chatId).toBeNull();
    expect(noChat.summary).toBe("");
    expect(getPage(db, "missing")).toBeNull();
    db.close();
  });

  test("list orders newest updated first, filters, searches and omits content", () => {
    const { db, bot, other, chat, otherChat } = setup();
    const insert = (
      botId: string,
      chatId: string | null,
      title: string,
      summary: string,
      content: string,
      updatedAt: string,
    ) => {
      const page = insertPage(db, {
        botId,
        chatId,
        title,
        summary,
        contentType: "markdown",
        content,
        author: "user",
      });
      db.run("UPDATE pages SET updated_at = ? WHERE id = ?", [updatedAt, page.id]);
      return page;
    };
    const a1 = insert(bot.id, chat.id, "Quarterly Report", "Sales are up", "zebra notes", "2025-01-01T00:00:00.000Z");
    const a2 = insert(bot.id, chat.id, "Mixed Case", "Under_score", "underXscore plain", "2025-01-02T00:00:00.000Z");
    const a3 = insert(bot.id, otherChat.id, "100% done", "back\\slash", "nothing", "2025-01-02T00:00:00.000Z");
    const a4 = insert(bot.id, null, "1000 done", "underXscore", "% and _ chars", "2025-01-03T00:00:00.000Z");
    const b1 = insert(other.id, null, "Other bot", "Quarterly Report", "zebra", "2025-01-04T00:00:00.000Z");

    const all = listPages(db, { limit: 10 });
    expect(all.map((page) => page.id)).toEqual([b1.id, a4.id, a3.id, a2.id, a1.id]);
    for (const item of all) expect("content" in item).toBe(false);
    expect(Object.keys(all[0] ?? {}).sort()).toEqual([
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

    const ids = (options: Parameters<typeof listPages>[1]): string[] =>
      listPages(db, options).map((page) => page.id);
    expect(ids({ botId: bot.id, limit: 10 })).toEqual([a4.id, a3.id, a2.id, a1.id]);
    expect(ids({ chatId: chat.id, limit: 10 })).toEqual([a2.id, a1.id]);
    expect(ids({ botId: bot.id, chatId: otherChat.id, limit: 10 })).toEqual([a3.id]);
    expect(ids({ botId: other.id, chatId: chat.id, limit: 10 })).toEqual([]);
    expect(ids({ botId: "missing", limit: 10 })).toEqual([]);
    expect(ids({ chatId: "missing", limit: 10 })).toEqual([]);
    expect(ids({ limit: 2 })).toEqual([b1.id, a4.id]);
    expect(ids({ botId: bot.id, chatId: otherChat.id, limit: 1 })).toEqual([a3.id]);

    expect(ids({ botId: bot.id, q: "report", limit: 10 })).toEqual([a1.id]);
    expect(ids({ botId: bot.id, q: "SALES", limit: 10 })).toEqual([a1.id]);
    expect(ids({ botId: bot.id, q: "zebra", limit: 10 })).toEqual([a1.id]);
    expect(ids({ botId: bot.id, q: "mixed case", limit: 10 })).toEqual([a2.id]);
    expect(ids({ botId: bot.id, q: "100%", limit: 10 })).toEqual([a3.id]);
    expect(ids({ botId: bot.id, q: "%", limit: 10 })).toEqual([a4.id, a3.id]);
    expect(ids({ botId: bot.id, q: "_", limit: 10 })).toEqual([a4.id, a2.id]);
    expect(ids({ botId: bot.id, q: "under_score", limit: 10 })).toEqual([a2.id]);
    expect(ids({ botId: bot.id, q: "back\\slash", limit: 10 })).toEqual([a3.id]);
    expect(ids({ botId: bot.id, q: "back\\", limit: 10 })).toEqual([a3.id]);
    expect(ids({ botId: bot.id, q: "\\", limit: 10 })).toEqual([a3.id]);
    expect(ids({ botId: bot.id, q: "quarterly", chatId: chat.id, limit: 1 })).toEqual([a1.id]);
    expect(ids({ botId: bot.id, q: "not there", limit: 10 })).toEqual([]);
    db.close();
  });

  test("update merges partially, bumps by one, snapshots fully and keeps old revisions", () => {
    const { db, bot, chat } = setup();
    const page = insertPage(db, {
      botId: bot.id,
      chatId: chat.id,
      title: "First",
      summary: "S1",
      contentType: "markdown",
      content: "Body one",
      author: "user",
    });
    db.run("UPDATE pages SET updated_at = ? WHERE id = ?", ["2025-01-01T00:00:00.000Z", page.id]);

    const titleOnly = updatePage(db, page.id, { title: "Second" }, { author: "assistant" });
    expect(titleOnly.kind).toBe("updated");
    if (titleOnly.kind !== "updated") return;
    expect(titleOnly.page).toMatchObject({
      title: "Second",
      summary: "S1",
      contentType: "markdown",
      content: "Body one",
      version: 2,
    });
    expect(titleOnly.page.createdAt).toBe(page.createdAt);
    expect(titleOnly.page.updatedAt >= page.updatedAt).toBe(true);
    expect(getPageRevision(db, page.id, 1)).toMatchObject({
      title: "First",
      summary: "S1",
      content: "Body one",
      author: "user",
    });
    expect(getPageRevision(db, page.id, 2)).toMatchObject({
      title: "Second",
      summary: "S1",
      contentType: "markdown",
      content: "Body one",
      author: "assistant",
      createdAt: titleOnly.page.updatedAt,
    });

    const sameValues = updatePage(db, page.id, { title: "Second" }, { author: "user", expectedVersion: 2 });
    expect(sameValues.kind).toBe("updated");
    if (sameValues.kind !== "updated") return;
    expect(sameValues.page.version).toBe(3);
    expect(listPageRevisions(db, page.id, { limit: 10 }).map((revision) => revision.version)).toEqual([3, 2, 1]);
    expect(getPageRevision(db, page.id, 3)?.title).toBe("Second");

    const contentAndType = updatePage(
      db,
      page.id,
      { content: '{"ok":true}', contentType: "json-blocks", summary: "" },
      { author: "assistant" },
    );
    expect(contentAndType.kind).toBe("updated");
    if (contentAndType.kind !== "updated") return;
    expect(contentAndType.page).toMatchObject({
      title: "Second",
      summary: "",
      contentType: "json-blocks",
      content: '{"ok":true}',
      version: 4,
    });
    expect(getPageRevision(db, page.id, 2)).toMatchObject({ title: "Second", content: "Body one" });
    db.close();
  });

  test("update refuses missing ids, conflicts and invalid merged content without changing anything", () => {
    const { db, bot } = setup();
    const page = insertPage(db, {
      botId: bot.id,
      title: "Plain",
      summary: "S",
      contentType: "markdown",
      content: "not json",
      author: "user",
    });
    expect(updatePage(db, "missing", { title: "X" }, { author: "user" })).toEqual({ kind: "not_found" });

    const before = getPage(db, page.id);
    const conflict = updatePage(db, page.id, { title: "New" }, { author: "user", expectedVersion: 2 });
    expect(conflict).toEqual({ kind: "version_conflict", currentVersion: 1 });
    const contentTypeOnly = updatePage(db, page.id, { contentType: "json-blocks" }, { author: "user" });
    expect(contentTypeOnly).toEqual({
      kind: "invalid",
      reason: 'Field "content" must be valid JSON when "contentType" is "json-blocks".',
    });
    const badContent = updatePage(
      db,
      page.id,
      { contentType: "json-blocks", content: "{bad" },
      { author: "user", expectedVersion: 1 },
    );
    expect(badContent.kind).toBe("invalid");
    expect(getPage(db, page.id)).toEqual(before);
    expect(listPageRevisions(db, page.id, { limit: 10 }).map((revision) => revision.version)).toEqual([1]);

    // A conflict is checked before invalid content.
    const conflictFirst = updatePage(
      db,
      page.id,
      { contentType: "json-blocks" },
      { author: "user", expectedVersion: 9 },
    );
    expect(conflictFirst).toEqual({ kind: "version_conflict", currentVersion: 1 });
    db.close();
  });

  test("a failed revision insert rolls the page update back", () => {
    const { db, bot } = setup();
    const page = insertPage(db, {
      botId: bot.id,
      title: "Original",
      contentType: "markdown",
      content: "Original body",
      author: "user",
    });
    db.run(
      `INSERT INTO page_revisions (page_id, version, title, summary, content_type, content, author, created_at)
       VALUES (?, 2, 'Blocker', '', 'markdown', '', 'user', ?)`,
      [page.id, "2025-01-01T00:00:00.000Z"],
    );
    expect(() =>
      updatePage(db, page.id, { title: "Changed", content: "Changed body" }, { author: "user", expectedVersion: 1 }),
    ).toThrow();
    const stored = getPage(db, page.id);
    expect(stored).toEqual(page);
    expect(listPageRevisions(db, page.id, { limit: 10 }).map((revision) => revision.version)).toEqual([2, 1]);
    expect(getPageRevision(db, page.id, 2)?.title).toBe("Blocker");
    db.close();
  });

  test("remove deletes the page and all revisions, and false when absent", () => {
    const { db, bot } = setup();
    const page = insertPage(db, {
      botId: bot.id,
      title: "Gone",
      contentType: "markdown",
      content: "body",
      author: "user",
    });
    updatePage(db, page.id, { title: "Gone 2" }, { author: "user" });
    expect(
      db
        .query<{ n: number }, [string]>("SELECT COUNT(*) AS n FROM page_revisions WHERE page_id = ?")
        .get(page.id)?.n ?? 0,
    ).toBeGreaterThan(0);
    expect(removePage(db, page.id)).toBe(true);
    expect(getPage(db, page.id)).toBeNull();
    expect(
      db
        .query<{ n: number }, [string]>("SELECT COUNT(*) AS n FROM page_revisions WHERE page_id = ?")
        .get(page.id)?.n,
    ).toBe(0);
    expect(removePage(db, page.id)).toBe(false);
    expect(removePage(db, "missing")).toBe(false);
    db.close();
  });

  test("revision listing pages newest first with before and limit", () => {
    const { db, bot } = setup();
    const page = insertPage(db, {
      botId: bot.id,
      title: "V1",
      contentType: "markdown",
      content: "one",
      author: "user",
    });
    updatePage(db, page.id, { title: "V2", content: "two" }, { author: "assistant" });
    updatePage(db, page.id, { title: "V3", content: "three" }, { author: "user" });

    const versions = (options: { limit: number; before?: number }): number[] =>
      listPageRevisions(db, page.id, options).map((revision) => revision.version);
    expect(versions({ limit: 10 })).toEqual([3, 2, 1]);
    expect(versions({ limit: 2 })).toEqual([3, 2]);
    expect(versions({ limit: 10, before: 3 })).toEqual([2, 1]);
    expect(versions({ limit: 1, before: 3 })).toEqual([2]);
    expect(versions({ limit: 10, before: 1 })).toEqual([]);
    expect(listPageRevisions(db, "missing", { limit: 10 })).toEqual([]);
    const list = listPageRevisions(db, page.id, { limit: 10 });
    for (const item of list) expect("content" in item).toBe(false);
    expect(getPageRevision(db, page.id, 2)).toMatchObject({
      title: "V2",
      content: "two",
      author: "assistant",
    });
    db.close();
  });
});
