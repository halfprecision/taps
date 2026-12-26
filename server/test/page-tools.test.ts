import { describe, expect, spyOn, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { createApp } from "../src/app.ts";
import { openDatabase } from "../src/db/database.ts";
import {
  READ_PAGE_CONTENT_MAX,
  PAGE_TOOLS,
  isPageTool,
  runPageTool,
  type PageToolResult,
  type PageToolScope,
} from "../src/turns/page-tools.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import type { ProviderEvent } from "../src/providers/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { getMessage } from "../src/store/messages.ts";
import {
  getPage,
  getPageRevision,
  insertPage,
  listPages,
} from "../src/store/pages.ts";
import type { TurnEvent } from "../src/turns/events.ts";
import { TurnRunner } from "../src/turns/runner.ts";
import {
  MockDriver,
  sendMessageCall,
  toolCall,
  type MockCall,
} from "./support/mock-driver.ts";

interface MutableCall {
  events: readonly ProviderEvent[];
  onStart?: () => void;
}

interface ToolHarness {
  readonly db: Database;
  readonly driver: MockDriver;
  readonly providers: ProviderRegistry;
  readonly runner: TurnRunner;
  readonly botA: Bot;
  readonly botB: Bot;
  readonly chatA: Chat;
  readonly chatA2: Chat;
  readonly chatB: Chat;
}

function toolHarness(calls: readonly MockCall[] = []): ToolHarness {
  const db = openDatabase(":memory:");
  const driver = new MockDriver(calls);
  const providers = new ProviderRegistry([driver]);
  const runner = new TurnRunner({ db, providers });
  const botA = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
  const botB = insertBot(db, { name: "B", instructions: "", provider: "mock", model: "m" });
  const chatA = insertChat(db, { botId: botA.id, title: "a" });
  const chatA2 = insertChat(db, { botId: botA.id, title: "a2" });
  const chatB = insertChat(db, { botId: botB.id, title: "b" });
  return { db, driver, providers, runner, botA, botB, chatA, chatA2, chatB };
}

function scope(h: ToolHarness, bot: Bot, chat: Chat | null): PageToolScope {
  return { botId: bot.id, chatId: chat?.id ?? null };
}

function run(h: ToolHarness, who: PageToolScope, name: string, args: unknown): PageToolResult {
  const raw = typeof args === "string" ? args : JSON.stringify(args);
  return runPageTool(h.db, who, name, raw);
}

function parsedOutput(result: PageToolResult): Record<string, unknown> {
  expect(result.valid).toBe(true);
  expect(result.ok).toBe(true);
  expect(result.output.startsWith("error: ")).toBe(false);
  return JSON.parse(result.output) as Record<string, unknown>;
}

function expectInvalid(result: PageToolResult, fragment?: string): void {
  expect(result.valid).toBe(false);
  expect(result.ok).toBe(false);
  expect(result.output.startsWith("error: ")).toBe(true);
  if (fragment !== undefined) expect(result.output).toContain(fragment);
}

function expectFailed(result: PageToolResult, message: string): void {
  expect(result.valid).toBe(true);
  expect(result.ok).toBe(false);
  expect(result.output).toBe(`error: ${message}`);
}

function collector(): {
  readonly events: TurnEvent[];
  readonly emit: (event: TurnEvent) => void;
  readonly finished: Promise<void>;
} {
  const events: TurnEvent[] = [];
  let resolveFinished: () => void = () => {};
  const finished = new Promise<void>((resolve) => {
    resolveFinished = resolve;
  });
  return {
    events,
    finished,
    emit: (event) => {
      events.push(event);
      if (event.type === "turn.completed" || event.type === "turn.failed") resolveFinished();
    },
  };
}

function startTurn(h: ToolHarness, c: ReturnType<typeof collector>, text = "hi"): void {
  h.runner.start({
    chat: h.chatA,
    bot: h.botA,
    text,
    signal: new AbortController().signal,
    emit: c.emit,
  });
}

describe("page tool definitions", () => {
  test("expose four flat schemas in the documented order with descriptions on every field", () => {
    expect(PAGE_TOOLS.map((tool) => tool.name)).toEqual([
      "write_page",
      "edit_page",
      "read_page",
      "list_pages",
    ]);
    for (const name of ["write_page", "edit_page", "read_page", "list_pages"]) {
      expect(isPageTool(name)).toBe(true);
    }
    expect(isPageTool("send_message")).toBe(false);
    expect(isPageTool("recall_memory")).toBe(false);
    expect(isPageTool("create_task")).toBe(false);
    expect(isPageTool("other")).toBe(false);
    for (const tool of PAGE_TOOLS) {
      const schema = tool.parameters;
      expect(schema["type"]).toBe("object");
      expect(schema["additionalProperties"]).toBe(false);
      expect("oneOf" in schema).toBe(false);
      const properties = schema["properties"] as Record<string, Record<string, unknown>>;
      expect(Object.keys(properties).length).toBeGreaterThan(0);
      for (const property of Object.values(properties)) {
        expect(typeof property["description"]).toBe("string");
        expect((property["description"] as string).length).toBeGreaterThan(0);
        expect("oneOf" in property).toBe(false);
      }
      expect(tool.description.length).toBeGreaterThan(0);
    }
    expect(READ_PAGE_CONTENT_MAX).toBe(50_000);
    const write = PAGE_TOOLS[0]?.description ?? "";
    for (const fragment of [
      "open later",
      "report",
      "dashboard",
      "document",
      "worth keeping",
      "normal reply",
      "edit_page",
      "not told",
      "message",
      "markdown",
      "json-blocks",
      "valid JSON",
      "html-sandbox",
      "self-contained HTML",
      "sandbox",
    ]) {
      expect(write, fragment).toContain(fragment);
    }
    const edit = PAGE_TOOLS[1]?.description ?? "";
    expect(edit).toContain("replaces the whole old content");
    expect(edit).toContain("read");
    const read = PAGE_TOOLS[2]?.description ?? "";
    expect(read).toContain("nextOffset");
    expect(read).toContain("offset");
    const list = PAGE_TOOLS[3]?.description ?? "";
    expect(list).toContain("any chat");
    const writeSchema = PAGE_TOOLS[0]?.parameters;
    const writeProperties = (writeSchema?.["properties"] ?? {}) as Record<string, Record<string, unknown>>;
    const contentType = writeProperties["contentType"];
    expect(contentType?.["enum"]).toEqual(["markdown", "json-blocks", "html-sandbox"]);
  });
});

describe("runPageTool argument validation", () => {
  test("every invalid shape is rejected as invalid and writes nothing", () => {
    const h = toolHarness();
    const whoA = scope(h, h.botA, h.chatA);
    const existing = insertPage(h.db, {
      botId: h.botA.id,
      chatId: h.chatA.id,
      title: "Existing",
      summary: "S",
      contentType: "markdown",
      content: "body",
      author: "user",
    });
    const cases: [string, unknown, string?][] = [
      ["write_page", "{not json"],
      ["write_page", "[]"],
      ["write_page", "null"],
      ["write_page", "true"],
      ["write_page", { content: "x" }, "title"],
      ["write_page", { title: 5, content: "x" }, "title"],
      ["write_page", { title: "t" }, "content"],
      ["write_page", { title: "   ", content: "x" }, "title"],
      ["write_page", { title: "t".repeat(201), content: "x" }, "title"],
      ["write_page", { title: "a\0b", content: "x" }, "NUL"],
      ["write_page", { title: "t", content: 5 }, "content"],
      ["write_page", { title: "t", content: "x".repeat(200_001) }, "content"],
      ["write_page", { title: "t", content: "a\0b" }, "NUL"],
      ["write_page", { title: "t", content: "x", summary: 5 }, "summary"],
      ["write_page", { title: "t", content: "x", summary: "s".repeat(501) }, "summary"],
      ["write_page", { title: "t", content: "x", summary: "a\0b" }, "NUL"],
      ["write_page", { title: "t", content: "x", contentType: 5 }, "contentType"],
      ["write_page", { title: "t", content: "x", contentType: "text" }, "markdown"],
      ["write_page", { title: "t", content: "", contentType: "json-blocks" }, "valid JSON"],
      ["write_page", { title: "t", content: "{bad", contentType: "json-blocks" }, "valid JSON"],
      ["write_page", { title: "t", content: "x", extra: 1 }, "extra"],
      ["edit_page", "{not json"],
      ["edit_page", "[]"],
      ["edit_page", {}, "id"],
      ["edit_page", { id: 5, title: "t" }, "id"],
      ["edit_page", { id: "  ", title: "t" }, "id"],
      ["edit_page", { id: existing.id }, "Provide"],
      ["edit_page", { id: existing.id, title: 5 }, "title"],
      ["edit_page", { id: existing.id, title: "   " }, "title"],
      ["edit_page", { id: existing.id, title: "t".repeat(201) }, "title"],
      ["edit_page", { id: existing.id, title: "a\0b" }, "NUL"],
      ["edit_page", { id: existing.id, summary: 5 }, "summary"],
      ["edit_page", { id: existing.id, summary: "s".repeat(501) }, "summary"],
      ["edit_page", { id: existing.id, summary: "a\0b" }, "NUL"],
      ["edit_page", { id: existing.id, contentType: 5 }, "contentType"],
      ["edit_page", { id: existing.id, contentType: "text" }, "markdown"],
      ["edit_page", { id: existing.id, content: 5 }, "content"],
      ["edit_page", { id: existing.id, content: "x".repeat(200_001) }, "content"],
      ["edit_page", { id: existing.id, content: "a\0b" }, "NUL"],
      ["edit_page", { id: existing.id, contentType: "json-blocks" }, "valid JSON"],
      ["edit_page", { id: existing.id, expectedVersion: 0, title: "t" }, "expectedVersion"],
      ["edit_page", { id: existing.id, expectedVersion: 1.5, title: "t" }, "expectedVersion"],
      ["edit_page", { id: existing.id, expectedVersion: "1", title: "t" }, "expectedVersion"],
      ["edit_page", { id: existing.id, expectedVersion: Number.MAX_SAFE_INTEGER + 1, title: "t" }, "expectedVersion"],
      ["edit_page", { id: existing.id, title: "t", extra: 1 }, "extra"],
      ["read_page", "{not json"],
      ["read_page", "[]"],
      ["read_page", {}, "id"],
      ["read_page", { id: 5 }, "id"],
      ["read_page", { id: "  " }, "id"],
      ["read_page", { id: existing.id, offset: -1 }, "offset"],
      ["read_page", { id: existing.id, offset: 1.5 }, "offset"],
      ["read_page", { id: existing.id, offset: "0" }, "offset"],
      ["read_page", { id: existing.id, offset: Number.MAX_SAFE_INTEGER + 1 }, "offset"],
      ["read_page", { id: existing.id, offset: null }, "offset"],
      ["read_page", { id: existing.id, extra: 1 }, "extra"],
      ["list_pages", "{not json"],
      ["list_pages", "[]"],
      ["list_pages", { q: 5 }, "q"],
      ["list_pages", { q: "   " }, "q"],
      ["list_pages", { q: "q".repeat(501) }, "q"],
      ["list_pages", { q: "a\0b" }, "NUL"],
      ["list_pages", { limit: 0 }, "limit"],
      ["list_pages", { limit: 21 }, "limit"],
      ["list_pages", { limit: 1.5 }, "limit"],
      ["list_pages", { limit: "5" }, "limit"],
      ["list_pages", { limit: null }, "limit"],
      ["list_pages", { extra: 1 }, "extra"],
      ["other_tool", {}],
    ];
    for (const [name, args, fragment] of cases) {
      const result = run(h, whoA, name, args);
      expectInvalid(result, fragment);
    }
    expect(run(h, whoA, "other_tool", {}).output).toContain('Unknown page tool "other_tool"');
    expect(listPages(h.db, { botId: h.botA.id, limit: 10 }).map((page) => page.id)).toEqual([existing.id]);
    expect(getPage(h.db, existing.id)).toMatchObject({ title: "Existing", content: "body", version: 1 });
    expect(getPageRevision(h.db, existing.id, 1)?.title).toBe("Existing");
    h.db.close();
  });
});

describe("page tools", () => {
  test("write_page and edit_page save pages and revisions with assistant authorship", () => {
    const h = toolHarness();
    const whoA = scope(h, h.botA, h.chatA);
    const written = parsedOutput(
      run(h, whoA, "write_page", {
        title: "  Report  ",
        content: "  # Hi  ",
        summary: "  Summary  ",
        contentType: "markdown",
      }),
    );
    expect(Object.keys(written).sort()).toEqual(["saved"]);
    const saved = written["saved"] as Record<string, unknown>;
    expect(Object.keys(saved).sort()).toEqual(["contentType", "id", "title", "version"]);
    expect(saved).toMatchObject({ title: "Report", contentType: "markdown", version: 1 });
    const id = saved["id"] as string;
    const stored = getPage(h.db, id);
    expect(stored).toMatchObject({
      botId: h.botA.id,
      chatId: h.chatA.id,
      title: "Report",
      summary: "Summary",
      contentType: "markdown",
      content: "  # Hi  ",
      version: 1,
    });
    expect(getPageRevision(h.db, id, 1)?.author).toBe("assistant");

    const noChat = parsedOutput(
      run(h, scope(h, h.botA, null), "write_page", { title: "No chat", content: "<p>html</p>", contentType: "html-sandbox" }),
    );
    const noChatId = (noChat["saved"] as { id: string }).id;
    expect(getPage(h.db, noChatId)).toMatchObject({
      chatId: null,
      summary: "",
      contentType: "html-sandbox",
      content: "<p>html</p>",
    });
    expect(getPageRevision(h.db, noChatId, 1)?.author).toBe("assistant");
    const jsonPage = parsedOutput(
      run(h, whoA, "write_page", { title: "Data", content: '{"a":1}', contentType: "json-blocks" }),
    );
    expect(getPage(h.db, (jsonPage["saved"] as { id: string }).id)?.content).toBe('{"a":1}');

    const edited = parsedOutput(
      run(h, whoA, "edit_page", {
        id,
        content: "whole new",
        summary: "Updated",
        expectedVersion: 1,
      }),
    );
    expect(edited).toEqual({
      saved: { id, title: "Report", contentType: "markdown", version: 2 },
    });
    expect(getPage(h.db, id)).toMatchObject({
      title: "Report",
      summary: "Updated",
      content: "whole new",
      version: 2,
    });
    expect(getPageRevision(h.db, id, 1)).toMatchObject({
      title: "Report",
      summary: "Summary",
      content: "  # Hi  ",
      author: "assistant",
    });
    expect(getPageRevision(h.db, id, 2)).toMatchObject({
      title: "Report",
      summary: "Updated",
      content: "whole new",
      author: "assistant",
    });

    expectFailed(
      run(h, whoA, "edit_page", { id, title: "Again", expectedVersion: 1 }),
      "The page is at version 2, not 1. Read it again before editing.",
    );
    expect(getPage(h.db, id)?.version).toBe(2);
    expect(getPageRevision(h.db, id, 3)).toBeNull();

    expectFailed(run(h, whoA, "edit_page", { id: "missing", title: "X" }), "No page has this id.");
    const otherEdit = run(h, scope(h, h.botB, h.chatB), "edit_page", {
      id,
      content: "{bad",
      contentType: "json-blocks",
      expectedVersion: 99,
      title: "Stolen",
    });
    expectFailed(otherEdit, "No page has this id.");

    expectInvalid(
      run(h, whoA, "edit_page", { id, contentType: "json-blocks" }),
      'Field "content" must be valid JSON when "contentType" is "json-blocks".',
    );
    expect(getPage(h.db, id)?.contentType).toBe("markdown");
    const switched = parsedOutput(
      run(h, whoA, "edit_page", { id, contentType: "json-blocks", content: '{"b":2}' }),
    );
    expect(switched["saved"]).toEqual({
      id,
      title: "Report",
      contentType: "json-blocks",
      version: 3,
    });
    h.db.close();
  });

  test("read_page returns the documented shape and is scoped to the bot", () => {
    const h = toolHarness();
    const whoA = scope(h, h.botA, h.chatA);
    const page = parsedOutput(run(h, whoA, "write_page", { title: "Read", content: "abcdef", summary: "S" }));
    const id = (page["saved"] as { id: string }).id;

    const full = parsedOutput(run(h, whoA, "read_page", { id }));
    expect(Object.keys(full)).toEqual(["page"]);
    const body = full["page"] as Record<string, unknown>;
    expect(Object.keys(body).sort()).toEqual([
      "content",
      "contentLength",
      "contentType",
      "createdAt",
      "id",
      "nextOffset",
      "offset",
      "summary",
      "thisChat",
      "title",
      "updatedAt",
      "version",
    ]);
    expect(body).toMatchObject({
      id,
      title: "Read",
      summary: "S",
      contentType: "markdown",
      version: 1,
      thisChat: true,
      contentLength: 6,
      offset: 0,
      content: "abcdef",
      nextOffset: null,
    });

    const middle = parsedOutput(run(h, whoA, "read_page", { id, offset: 2 }));
    expect(middle["page"]).toMatchObject({ offset: 2, content: "cdef", nextOffset: null, contentLength: 6 });
    const atEnd = parsedOutput(run(h, whoA, "read_page", { id, offset: 6 }));
    expect(atEnd["page"]).toMatchObject({ offset: 6, content: "", nextOffset: null });
    const pastEnd = parsedOutput(run(h, whoA, "read_page", { id, offset: 50 }));
    expect(pastEnd["page"]).toMatchObject({ offset: 50, content: "", nextOffset: null });

    const fromOtherChat = parsedOutput(run(h, scope(h, h.botA, h.chatA2), "read_page", { id }));
    expect((fromOtherChat["page"] as Record<string, unknown>)["content"]).toBe("abcdef");
    expect((fromOtherChat["page"] as Record<string, unknown>)["thisChat"]).toBe(false);
    expectFailed(run(h, scope(h, h.botB, h.chatB), "read_page", { id }), "No page has this id.");
    expectFailed(run(h, whoA, "read_page", { id: "missing" }), "No page has this id.");

    const otherChatPage = parsedOutput(
      run(h, scope(h, h.botA, h.chatA2), "write_page", { title: "Other", content: "x" }),
    );
    const otherChatId = (otherChatPage["saved"] as { id: string }).id;
    const fromWrongChat = parsedOutput(run(h, whoA, "read_page", { id: otherChatId }));
    expect((fromWrongChat["page"] as Record<string, unknown>)["thisChat"]).toBe(false);

    const noChat = parsedOutput(run(h, scope(h, h.botA, null), "write_page", { title: "No chat", content: "x" }));
    const noChatId = (noChat["saved"] as { id: string }).id;
    const nullScopeRead = parsedOutput(run(h, scope(h, h.botA, null), "read_page", { id: noChatId }));
    expect((nullScopeRead["page"] as Record<string, unknown>)["thisChat"]).toBe(false);
    h.db.close();
  });

  test("list_pages returns the bot's pages from any chat with filters, limit and thisChat", () => {
    const h = toolHarness();
    const whoA = scope(h, h.botA, h.chatA);
    const p1 = (parsedOutput(run(h, whoA, "write_page", { title: "Alpha", content: "one", summary: "first" }))["saved"] as { id: string }).id;
    const p2 = (
      parsedOutput(
        run(h, scope(h, h.botA, h.chatA2), "write_page", {
          title: "Beta",
          content: "two zebra",
          summary: "second",
        }),
      )["saved"] as { id: string }
    ).id;
    const p3 = (
      parsedOutput(
        run(h, scope(h, h.botA, null), "write_page", { title: "Gamma 100%", content: "three", summary: "third" }),
      )["saved"] as { id: string }
    ).id;
    const otherPage = (
      parsedOutput(run(h, scope(h, h.botB, h.chatB), "write_page", { title: "Other", content: "zebra" }))["saved"] as {
        id: string;
      }
    ).id;
    h.db.run("UPDATE pages SET updated_at = ? WHERE id = ?", ["2025-01-01T00:00:00.000Z", p1]);
    h.db.run("UPDATE pages SET updated_at = ? WHERE id = ?", ["2025-01-03T00:00:00.000Z", p2]);
    h.db.run("UPDATE pages SET updated_at = ? WHERE id = ?", ["2025-01-02T00:00:00.000Z", p3]);
    h.db.run("UPDATE pages SET updated_at = ? WHERE id = ?", ["2024-01-01T00:00:00.000Z", otherPage]);

    const listed = parsedOutput(run(h, whoA, "list_pages", {}));
    expect(Object.keys(listed)).toEqual(["pages"]);
    const pages = listed["pages"] as Array<Record<string, unknown>>;
    expect(pages.map((page) => page["id"])).toEqual([p2, p3, p1]);
    expect(pages.some((page) => page["id"] === otherPage)).toBe(false);
    expect(Object.keys(pages[0] ?? {}).sort()).toEqual([
      "contentType",
      "id",
      "summary",
      "thisChat",
      "title",
      "updatedAt",
      "version",
    ]);
    expect(pages.map((page) => page["thisChat"])).toEqual([false, false, true]);

    const limited = parsedOutput(run(h, whoA, "list_pages", { limit: 1 }));
    expect((limited["pages"] as Array<{ id: string }>).map((page) => page.id)).toEqual([p2]);
    const searched = parsedOutput(run(h, whoA, "list_pages", { q: "ZEBRA" }));
    expect((searched["pages"] as Array<{ id: string }>).map((page) => page.id)).toEqual([p2]);
    const titleSearch = parsedOutput(run(h, whoA, "list_pages", { q: "alpha" }));
    expect((titleSearch["pages"] as Array<{ id: string }>).map((page) => page.id)).toEqual([p1]);
    const summarySearch = parsedOutput(run(h, whoA, "list_pages", { q: "third" }));
    expect((summarySearch["pages"] as Array<{ id: string }>).map((page) => page.id)).toEqual([p3]);
    const literal = parsedOutput(run(h, whoA, "list_pages", { q: "100%" }));
    expect((literal["pages"] as Array<{ id: string }>).map((page) => page.id)).toEqual([p3]);
    const none = parsedOutput(run(h, whoA, "list_pages", { q: "nothing-here" }));
    expect(none["pages"]).toEqual([]);

    const manyBot = h.botB;
    for (let i = 0; i < 12; i++) {
      const page = insertPage(h.db, {
        botId: manyBot.id,
        chatId: h.chatB.id,
        title: `Bulk ${i}`,
        contentType: "markdown",
        content: "x",
        author: "assistant",
      });
      h.db.run("UPDATE pages SET updated_at = ? WHERE id = ?", [
        `2025-02-${String(i + 1).padStart(2, "0")}T00:00:00.000Z`,
        page.id,
      ]);
    }
    const defaulted = parsedOutput(run(h, scope(h, manyBot, h.chatB), "list_pages", {}));
    expect((defaulted["pages"] as unknown[]).length).toBe(10);
    const maxed = parsedOutput(run(h, scope(h, manyBot, h.chatB), "list_pages", { limit: 20 }));
    expect((maxed["pages"] as unknown[]).length).toBe(13);
    expect((maxed["pages"] as Array<{ title: string }>)[0]?.title).toBe("Bulk 11");
    h.db.close();
  });

  test("read_page pages long content without splitting surrogate pairs", () => {
    const h = toolHarness();
    const whoA = scope(h, h.botA, h.chatA);
    const emoji = "\u{1F600}";
    const content = `${"a".repeat(READ_PAGE_CONTENT_MAX - 1)}${emoji}${"b".repeat(READ_PAGE_CONTENT_MAX - 3)}${emoji}tail`;
    const saved = parsedOutput(run(h, whoA, "write_page", { title: "Long", content }));
    const id = (saved["saved"] as { id: string }).id;
    const stored = getPage(h.db, id)?.content ?? "";
    expect(stored).toBe(content);

    let offset = 0;
    const parts: string[] = [];
    let calls = 0;
    while (true) {
      calls += 1;
      expect(calls).toBeLessThan(10);
      const result = parsedOutput(run(h, whoA, "read_page", { id, offset }));
      const page = result["page"] as {
        content: string;
        contentLength: number;
        offset: number;
        nextOffset: number | null;
      };
      expect(page.offset).toBe(offset);
      expect(page.contentLength).toBe(content.length);
      expect(page.content.length).toBeLessThanOrEqual(READ_PAGE_CONTENT_MAX);
      expect(page.content.isWellFormed()).toBe(true);
      expect(page.content.startsWith("\uFFFD")).toBe(false);
      parts.push(page.content);
      if (page.nextOffset === null) break;
      expect(page.nextOffset).toBeGreaterThan(offset);
      offset = page.nextOffset;
    }
    expect(parts.join("")).toBe(content);
    expect(parts).toHaveLength(3);
    expect(parts[0]).toBe("a".repeat(READ_PAGE_CONTENT_MAX - 1));
    expect(parts[1]).toBe(`\u{1F600}${"b".repeat(READ_PAGE_CONTENT_MAX - 3)}`.slice(0, READ_PAGE_CONTENT_MAX - 1));
    expect(parts[2]).toBe(`\u{1F600}tail`);

    const exact = parsedOutput(
      run(h, whoA, "write_page", { title: "Exact", content: "x".repeat(READ_PAGE_CONTENT_MAX) }),
    );
    const exactId = (exact["saved"] as { id: string }).id;
    const exactRead = parsedOutput(run(h, whoA, "read_page", { id: exactId }));
    const exactPage = exactRead["page"] as { content: string; nextOffset: number | null };
    expect(exactPage.content).toHaveLength(READ_PAGE_CONTENT_MAX);
    expect(exactPage.nextOffset).toBeNull();
    h.db.close();
  });
});

describe("page tools in turns", () => {
  test("write, read, edit and list results reach each next provider request and stay hidden", async () => {
    let harness: ToolHarness | null = null;
    const need = (): ToolHarness => {
      if (harness === null) throw new Error("harness not ready");
      return harness;
    };
    const latestId = (): string => {
      const page = listPages(need().db, { botId: need().botA.id, limit: 1 })[0];
      if (page === undefined) throw new Error("expected a page");
      return page.id;
    };
    const step2: MutableCall = { events: [] };
    const step3: MutableCall = { events: [] };
    const step4: MutableCall = { events: [] };
    step2.onStart = () => {
      step2.events = toolCall("read_page", { id: latestId() });
    };
    step3.onStart = () => {
      step3.events = toolCall("edit_page", { id: latestId(), content: "second", expectedVersion: 1 });
    };
    step4.onStart = () => {
      step4.events = toolCall("list_pages", { q: "turn" });
    };
    const h = toolHarness([
      { events: toolCall("write_page", { title: "Turn page", content: "first", summary: "s" }) },
      step2,
      step3,
      step4,
      { events: sendMessageCall("All done.") },
    ]);
    harness = h;

    const c = collector();
    startTurn(h, c, "make a page");
    await c.finished;

    expect(c.events.at(-1)?.type).toBe("turn.completed");
    expect(h.driver.requests).toHaveLength(5);
    const pageId = latestId();
    const replies = h.driver.requests.map((request) => request.messages.at(-1));
    expect(replies[1]?.role).toBe("tool");
    if (replies[1]?.role === "tool") {
      expect(JSON.parse(replies[1].output)).toMatchObject({
        saved: { id: pageId, title: "Turn page", contentType: "markdown", version: 1 },
      });
    }
    expect(replies[2]?.role).toBe("tool");
    if (replies[2]?.role === "tool") {
      expect(JSON.parse(replies[2].output)).toMatchObject({
        page: { id: pageId, content: "first", thisChat: true, nextOffset: null },
      });
    }
    expect(replies[3]?.role).toBe("tool");
    if (replies[3]?.role === "tool") {
      expect(JSON.parse(replies[3].output)).toEqual({
        saved: { id: pageId, title: "Turn page", contentType: "markdown", version: 2 },
      });
    }
    expect(replies[4]?.role).toBe("tool");
    if (replies[4]?.role === "tool") {
      const listed = JSON.parse(replies[4].output) as { pages: Array<{ id: string; version: number }> };
      expect(listed.pages).toHaveLength(1);
      expect(listed.pages[0]).toMatchObject({ id: pageId, version: 2 });
    }

    const page = getPage(h.db, pageId);
    expect(page).toMatchObject({
      botId: h.botA.id,
      chatId: h.chatA.id,
      title: "Turn page",
      summary: "s",
      content: "second",
      version: 2,
    });
    expect(getPageRevision(h.db, pageId, 1)?.author).toBe("assistant");
    expect(getPageRevision(h.db, pageId, 2)?.author).toBe("assistant");

    const internalIds = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
      .all()
      .map((row) => row.id);
    expect(internalIds).toHaveLength(1);
    const internal = getMessage(h.db, internalIds[0] ?? "");
    expect(internal?.blocks.map((block) => block.type)).toEqual([
      "tool_call",
      "tool_result",
      "tool_call",
      "tool_result",
      "tool_call",
      "tool_result",
      "tool_call",
      "tool_result",
    ]);
    expect(
      internal?.blocks.flatMap((block) => (block.type === "tool_call" ? [block.name] : [])),
    ).toEqual(["write_page", "read_page", "edit_page", "list_pages"]);

    const app = createApp({ db: h.db, providers: h.providers });
    const response = await app.fetch(new Request(`http://localhost/v1/chats/${h.chatA.id}/messages`));
    const body = (await response.json()) as { messages: Array<{ role: string }> };
    expect(body.messages.map((message) => message.role)).toEqual(["user", "assistant"]);
    const serialized = JSON.stringify(body);
    for (const hidden of ["write_page", "read_page", "edit_page", "list_pages", "Turn page"]) {
      expect(serialized).not.toContain(hidden);
    }
    await app.shutdown();
    h.db.close();
  });

  test("invalid calls and conflicts go back to the model and the turn still completes", async () => {
    const first: MutableCall = { events: [] };
    const second: MutableCall = { events: [] };
    const third: MutableCall = { events: [] };
    const h = toolHarness([first, second, third, { events: sendMessageCall("Recovered.") }]);
    const existing = insertPage(h.db, {
      botId: h.botA.id,
      chatId: h.chatA.id,
      title: "Existing",
      contentType: "markdown",
      content: "original",
      author: "assistant",
    });
    first.events = toolCall("read_page", { id: existing.id, extra: 1 });
    second.events = toolCall("edit_page", { id: existing.id, content: "x", expectedVersion: 99 });
    third.events = toolCall("write_page", { title: "Bad", content: "{bad", contentType: "json-blocks" });
    const c = collector();
    startTurn(h, c, "try things");
    await c.finished;
    expect(c.events.at(-1)?.type).toBe("turn.completed");
    expect(h.driver.requests).toHaveLength(4);
    const outputs = [1, 2, 3].map((index) => {
      const message = h.driver.requests[index]?.messages.at(-1);
      expect(message?.role).toBe("tool");
      return message?.role === "tool" ? message.output : "";
    });
    expect(outputs[0]).toContain("Unknown field");
    expect(outputs[1]).toContain("The page is at version 1, not 99. Read it again before editing.");
    expect(outputs[2]).toContain('Field "content" must be valid JSON when "contentType" is "json-blocks".');
    expect(getPage(h.db, existing.id)).toMatchObject({ title: "Existing", content: "original", version: 1 });
    expect(listPages(h.db, { botId: h.botA.id, limit: 10 }).map((page) => page.id)).toEqual([existing.id]);

    const internalId = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
      .get()?.id;
    const internal = getMessage(h.db, internalId ?? "");
    const results = internal?.blocks.filter((block) => block.type === "tool_result") ?? [];
    expect(results.map((block) => (block.type === "tool_result" ? block.ok : null))).toEqual([false, false, false]);
    const assistant = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'visible' AND role = 'assistant'")
      .get();
    expect(assistant).not.toBeNull();
    h.db.close();
  });

  test("an unexpected failure inside a page tool is fed back and recorded", async () => {
    const first: MutableCall = { events: [] };
    const h = toolHarness([first, { events: sendMessageCall("Still here.") }]);
    h.db.run(
      "CREATE TRIGGER block_pages BEFORE INSERT ON pages BEGIN SELECT RAISE(ABORT, 'blocked'); END",
    );
    first.events = toolCall("write_page", { title: "Blocked", content: "x" });
    const errorSpy = spyOn(console, "error").mockImplementation(() => {});
    try {
      const c = collector();
      startTurn(h, c, "try");
      await c.finished;
      expect(c.events.at(-1)?.type).toBe("turn.completed");
      expect(h.driver.requests).toHaveLength(2);
      const toolResult = h.driver.requests[1]?.messages.at(-1);
      expect(toolResult?.role).toBe("tool");
      if (toolResult?.role === "tool") {
        expect(toolResult.output).toBe("error: pages could not be used right now");
      }
      const internalId = h.db
        .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
        .get()?.id;
      const internal = getMessage(h.db, internalId ?? "");
      expect(internal?.blocks[1]).toMatchObject({
        type: "tool_result",
        name: "write_page",
        ok: false,
        output: "error: pages could not be used right now",
      });
      expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM pages").get()?.n).toBe(0);
      expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM page_revisions").get()?.n).toBe(0);
      expect(errorSpy).toHaveBeenCalled();
    } finally {
      errorSpy.mockRestore();
    }
    h.db.close();
  });
});
