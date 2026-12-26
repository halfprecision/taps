import type { Database } from "bun:sqlite";
import { isRecord } from "../domain/blocks.ts";
import {
  checkPageContent,
  PAGE_CONTENT_TYPES,
  parseExpectedVersion,
  parsePageContent,
  parsePageContentType,
  parsePageQuery,
  parsePageSummary,
  parsePageTitle,
  type PageContentType,
} from "../domain/pages.ts";
import type { ToolDefinition } from "../providers/types.ts";
import * as pageStore from "../store/pages.ts";

export const WRITE_PAGE_TOOL_NAME = "write_page";
export const EDIT_PAGE_TOOL_NAME = "edit_page";
export const READ_PAGE_TOOL_NAME = "read_page";
export const LIST_PAGES_TOOL_NAME = "list_pages";
export const READ_PAGE_CONTENT_MAX = 50_000;
const LIST_PAGES_DEFAULT_LIMIT = 10;
const LIST_PAGES_MAX_LIMIT = 20;

export const WRITE_PAGE_TOOL: ToolDefinition = {
  name: WRITE_PAGE_TOOL_NAME,
  description:
    "Create a saved page the user can open later, such as a report, dashboard or document. Use it for longer " +
    "content worth keeping, not for a normal reply. To change an existing page use edit_page. The user is not " +
    "told by itself, so mention it with a message. Content types: markdown is plain markdown text; json-blocks " +
    "is valid JSON; html-sandbox is one self-contained HTML document shown in a sandbox.",
  parameters: {
    type: "object",
    properties: {
      title: { type: "string", description: "Short page title, 1 to 200 characters." },
      content: {
        type: "string",
        description:
          "Page content, up to 200000 characters: markdown text, valid JSON for json-blocks, or one self-contained HTML document for html-sandbox.",
      },
      contentType: {
        type: "string",
        enum: [...PAGE_CONTENT_TYPES],
        description:
          'Format of the content: "markdown" (default), "json-blocks" (must be valid JSON) or "html-sandbox" (one self-contained HTML document).',
      },
      summary: { type: "string", description: "Short summary shown in lists, 0 to 500 characters." },
    },
    required: ["title", "content"],
    additionalProperties: false,
  },
};

export const EDIT_PAGE_TOOL: ToolDefinition = {
  name: EDIT_PAGE_TOOL_NAME,
  description:
    "Change one of this bot's saved pages. New content replaces the whole old content, so read all of the page " +
    "with read_page first. Provide at least one of title, summary, contentType or content. Pass expectedVersion " +
    "to fail if the page changed since you read it.",
  parameters: {
    type: "object",
    properties: {
      id: { type: "string", description: "Id of the page to edit." },
      title: { type: "string", description: "New short title, 1 to 200 characters." },
      summary: { type: "string", description: "New short summary, 0 to 500 characters; empty clears it." },
      contentType: {
        type: "string",
        enum: [...PAGE_CONTENT_TYPES],
        description:
          'New content format: "markdown", "json-blocks" (content must be valid JSON) or "html-sandbox".',
      },
      content: {
        type: "string",
        description:
          "New full page content, up to 200000 characters; replaces the whole old content. Markdown text, valid JSON for json-blocks, or one self-contained HTML document for html-sandbox.",
      },
      expectedVersion: {
        type: "integer",
        minimum: 1,
        description: "Version you expect the page to be at; the edit fails with a conflict message if it has moved on.",
      },
    },
    required: ["id"],
    additionalProperties: false,
  },
};

export const READ_PAGE_TOOL: ToolDefinition = {
  name: READ_PAGE_TOOL_NAME,
  description:
    "Read one of this bot's saved pages. Returns at most " +
    `${READ_PAGE_CONTENT_MAX} characters of content per call from offset (default 0), with contentLength, ` +
    "nextOffset and whether it came from this chat. nextOffset is the offset to pass in the next call to read " +
    "the rest, or null when the end of the page was reached; keep calling until nextOffset is null.",
  parameters: {
    type: "object",
    properties: {
      id: { type: "string", description: "Id of the page to read." },
      offset: {
        type: "integer",
        minimum: 0,
        description: "Character offset to start reading from. Defaults to 0.",
      },
    },
    required: ["id"],
    additionalProperties: false,
  },
};

export const LIST_PAGES_TOOL: ToolDefinition = {
  name: LIST_PAGES_TOOL_NAME,
  description:
    "List this bot's saved pages from any chat, newest updated first, with their title, summary, content type, " +
    "version, update time and whether each came from this chat. Content is not included; use read_page.",
  parameters: {
    type: "object",
    properties: {
      q: {
        type: "string",
        description: "Text to look for in page titles, summaries and content, matched as one phrase, 1 to 500 characters.",
      },
      limit: {
        type: "integer",
        minimum: 1,
        maximum: LIST_PAGES_MAX_LIMIT,
        description: "Maximum number of pages to return, 1 to 20. Defaults to 10.",
      },
    },
    additionalProperties: false,
  },
};

export const PAGE_TOOLS: readonly ToolDefinition[] = [
  WRITE_PAGE_TOOL,
  EDIT_PAGE_TOOL,
  READ_PAGE_TOOL,
  LIST_PAGES_TOOL,
];

export function isPageTool(name: string): boolean {
  return (
    name === WRITE_PAGE_TOOL_NAME ||
    name === EDIT_PAGE_TOOL_NAME ||
    name === READ_PAGE_TOOL_NAME ||
    name === LIST_PAGES_TOOL_NAME
  );
}

export interface PageToolResult {
  readonly valid: boolean;
  readonly ok: boolean;
  readonly output: string;
}

export interface PageToolScope {
  readonly botId: string;
  readonly chatId: string | null;
}

function invalid(reason: string): PageToolResult {
  return { valid: false, ok: false, output: `error: ${reason}` };
}

function failed(reason: string): PageToolResult {
  return { valid: true, ok: false, output: `error: ${reason}` };
}

function succeeded(output: string): PageToolResult {
  return { valid: true, ok: true, output };
}

function parseArguments(
  raw: string,
): { readonly ok: true; readonly value: Record<string, unknown> } | { readonly ok: false; readonly reason: string } {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return { ok: false, reason: "The arguments are not valid JSON." };
  }
  if (!isRecord(parsed)) {
    return { ok: false, reason: "The arguments must be a JSON object." };
  }
  return { ok: true, value: parsed };
}

function parseId(value: unknown): { readonly ok: true; readonly value: string } | { readonly ok: false; readonly reason: string } {
  if (value === undefined) return { ok: false, reason: 'Field "id" is required.' };
  if (typeof value !== "string") return { ok: false, reason: 'Field "id" must be a string.' };
  const trimmed = value.trim();
  if (trimmed.length === 0) return { ok: false, reason: 'Field "id" must not be empty.' };
  return { ok: true, value: trimmed };
}

function rejectUnknown(args: Record<string, unknown>, allowed: readonly string[]): string | null {
  for (const key of Object.keys(args)) {
    if (!allowed.includes(key)) return `Unknown field "${key}".`;
  }
  return null;
}

function savedPage(page: { readonly id: string; readonly title: string; readonly contentType: PageContentType; readonly version: number }): string {
  return JSON.stringify({
    saved: {
      id: page.id,
      title: page.title,
      contentType: page.contentType,
      version: page.version,
    },
  });
}

function runWrite(db: Database, scope: PageToolScope, args: Record<string, unknown>): PageToolResult {
  const unknown = rejectUnknown(args, ["title", "content", "contentType", "summary"]);
  if (unknown !== null) return invalid(unknown);
  if (args["title"] === undefined) return invalid('Field "title" is required.');
  if (args["content"] === undefined) return invalid('Field "content" is required.');
  const title = parsePageTitle(args["title"]);
  if (!title.ok) return invalid(title.reason);
  const content = parsePageContent(args["content"]);
  if (!content.ok) return invalid(content.reason);
  let summary = "";
  if (args["summary"] !== undefined) {
    const parsed = parsePageSummary(args["summary"]);
    if (!parsed.ok) return invalid(parsed.reason);
    summary = parsed.value;
  }
  let contentType: PageContentType = "markdown";
  if (args["contentType"] !== undefined) {
    const parsed = parsePageContentType(args["contentType"]);
    if (!parsed.ok) return invalid(parsed.reason);
    contentType = parsed.value;
  }
  const contentError = checkPageContent(contentType, content.value);
  if (contentError !== null) return invalid(contentError);
  const page = pageStore.insertPage(db, {
    botId: scope.botId,
    chatId: scope.chatId,
    title: title.value,
    summary,
    contentType,
    content: content.value,
    author: "assistant",
  });
  return succeeded(savedPage(page));
}

function runEdit(db: Database, scope: PageToolScope, args: Record<string, unknown>): PageToolResult {
  const unknown = rejectUnknown(args, ["id", "title", "summary", "contentType", "content", "expectedVersion"]);
  if (unknown !== null) return invalid(unknown);
  const id = parseId(args["id"]);
  if (!id.ok) return invalid(id.reason);
  const existing = pageStore.getPage(db, id.value);
  if (existing === null || existing.botId !== scope.botId) return failed("No page has this id.");
  if (
    args["title"] === undefined &&
    args["summary"] === undefined &&
    args["contentType"] === undefined &&
    args["content"] === undefined
  ) {
    return invalid("Provide at least one field to update.");
  }
  const title = args["title"] === undefined ? undefined : parsePageTitle(args["title"]);
  if (title !== undefined && !title.ok) return invalid(title.reason);
  const summary = args["summary"] === undefined ? undefined : parsePageSummary(args["summary"]);
  if (summary !== undefined && !summary.ok) return invalid(summary.reason);
  const contentType = args["contentType"] === undefined ? undefined : parsePageContentType(args["contentType"]);
  if (contentType !== undefined && !contentType.ok) return invalid(contentType.reason);
  const content = args["content"] === undefined ? undefined : parsePageContent(args["content"]);
  if (content !== undefined && !content.ok) return invalid(content.reason);
  const patch: pageStore.UpdatePagePatch = {
    ...(title === undefined ? {} : { title: title.value }),
    ...(summary === undefined ? {} : { summary: summary.value }),
    ...(contentType === undefined ? {} : { contentType: contentType.value }),
    ...(content === undefined ? {} : { content: content.value }),
  };
  let expectedVersion: number | undefined;
  if (args["expectedVersion"] !== undefined) {
    const parsed = parseExpectedVersion(args["expectedVersion"]);
    if (!parsed.ok) return invalid(parsed.reason);
    expectedVersion = parsed.value;
  }
  const result = pageStore.updatePage(db, existing.id, patch, { expectedVersion, author: "assistant" });
  switch (result.kind) {
    case "not_found":
      return failed("No page has this id.");
    case "version_conflict":
      return failed(
        `The page is at version ${result.currentVersion}, not ${expectedVersion}. Read it again before editing.`,
      );
    case "invalid":
      return invalid(result.reason);
    case "updated":
      return succeeded(savedPage(result.page));
  }
}

function runRead(db: Database, scope: PageToolScope, args: Record<string, unknown>): PageToolResult {
  const unknown = rejectUnknown(args, ["id", "offset"]);
  if (unknown !== null) return invalid(unknown);
  const id = parseId(args["id"]);
  if (!id.ok) return invalid(id.reason);
  let offset = 0;
  if (args["offset"] !== undefined) {
    const raw = args["offset"];
    if (typeof raw !== "number" || !Number.isSafeInteger(raw) || raw < 0) {
      return invalid('Field "offset" must be an integer of at least 0.');
    }
    offset = raw;
  }
  const page = pageStore.getPage(db, id.value);
  if (page === null || page.botId !== scope.botId) return failed("No page has this id.");
  const contentLength = page.content.length;
  let part = "";
  let nextOffset: number | null = null;
  if (offset < contentLength) {
    let end = Math.min(offset + READ_PAGE_CONTENT_MAX, contentLength);
    if (end < contentLength) {
      const last = page.content.charCodeAt(end - 1);
      if (last >= 0xd800 && last <= 0xdbff) end -= 1;
    }
    part = page.content.slice(offset, end);
    nextOffset = end < contentLength ? end : null;
  }
  const output = {
    page: {
      id: page.id,
      title: page.title,
      summary: page.summary,
      contentType: page.contentType,
      version: page.version,
      createdAt: page.createdAt,
      updatedAt: page.updatedAt,
      thisChat: page.chatId !== null && page.chatId === scope.chatId,
      contentLength,
      offset,
      content: part,
      nextOffset,
    },
  };
  return succeeded(JSON.stringify(output));
}

function runList(db: Database, scope: PageToolScope, args: Record<string, unknown>): PageToolResult {
  const unknown = rejectUnknown(args, ["q", "limit"]);
  if (unknown !== null) return invalid(unknown);
  let q: string | undefined;
  if (args["q"] !== undefined) {
    const parsed = parsePageQuery(args["q"]);
    if (!parsed.ok) return invalid(parsed.reason);
    q = parsed.value;
  }
  let limit = LIST_PAGES_DEFAULT_LIMIT;
  if (args["limit"] !== undefined) {
    const raw = args["limit"];
    if (typeof raw !== "number" || !Number.isInteger(raw) || raw < 1 || raw > LIST_PAGES_MAX_LIMIT) {
      return invalid('Field "limit" must be an integer from 1 to 20.');
    }
    limit = raw;
  }
  const items = pageStore.listPages(db, { botId: scope.botId, q, limit });
  const list = items.map((item) => ({
    id: item.id,
    title: item.title,
    summary: item.summary,
    contentType: item.contentType,
    version: item.version,
    updatedAt: item.updatedAt,
    thisChat: item.chatId !== null && item.chatId === scope.chatId,
  }));
  return succeeded(JSON.stringify({ pages: list }));
}

/**
 * Runs one page tool call for the calling bot and chat. Bad arguments give
 * valid: false; a semantic failure such as an unknown id or version conflict
 * gives valid: true, ok: false.
 */
export function runPageTool(
  db: Database,
  scope: PageToolScope,
  name: string,
  rawArguments: string,
): PageToolResult {
  if (!isPageTool(name)) return invalid(`Unknown page tool "${name}".`);
  const parsed = parseArguments(rawArguments);
  if (!parsed.ok) return invalid(parsed.reason);
  switch (name) {
    case WRITE_PAGE_TOOL_NAME:
      return runWrite(db, scope, parsed.value);
    case EDIT_PAGE_TOOL_NAME:
      return runEdit(db, scope, parsed.value);
    case READ_PAGE_TOOL_NAME:
      return runRead(db, scope, parsed.value);
    case LIST_PAGES_TOOL_NAME:
      return runList(db, scope, parsed.value);
    default:
      return invalid(`Unknown page tool "${name}".`);
  }
}
