import type { Database } from "bun:sqlite";
import {
  checkPageContent,
  parseExpectedVersion,
  parsePageContent,
  parsePageContentType,
  parsePageQuery,
  parsePageSummary,
  parsePageTitle,
  type PageContentType,
} from "../domain/pages.ts";
import type { ParseResult } from "../domain/memory.ts";
import * as bots from "../store/bots.ts";
import * as chats from "../store/chats.ts";
import * as pages from "../store/pages.ts";
import { ApiError, notFound } from "./errors.ts";
import {
  expectObject,
  invalidRequest,
  readBefore,
  readJsonBody,
  readLimit,
  readQueryParam,
  readRequiredString,
  rejectUnknownFields,
} from "./validate.ts";

const PAGE_FIELDS = ["botId", "chatId", "title", "summary", "contentType", "content"] as const;
const PAGE_UPDATE_FIELDS = ["title", "summary", "contentType", "content", "expectedVersion"] as const;

function parseOrInvalid<T>(result: ParseResult<T>): T {
  if (!result.ok) throw invalidRequest(result.reason);
  return result.value;
}

function readChatId(body: Record<string, unknown>): string | null {
  const raw = body["chatId"];
  if (raw === undefined || raw === null) return null;
  if (typeof raw !== "string") {
    throw invalidRequest('Field "chatId" must be a string or null.');
  }
  const trimmed = raw.trim();
  if (trimmed.length < 1 || trimmed.length > 200) {
    throw invalidRequest('Field "chatId" must be 1 to 200 characters or null.');
  }
  return trimmed;
}

function requireField(body: Record<string, unknown>, field: string): unknown {
  const value = body[field];
  if (value === undefined) throw invalidRequest(`Field "${field}" is required.`);
  return value;
}

function parseRevisionVersion(raw: string): number | null {
  if (!/^[1-9]\d*$/.test(raw)) return null;
  const version = Number(raw);
  return Number.isSafeInteger(version) ? version : null;
}

export class PageRoutes {
  private readonly db: Database;

  constructor(db: Database) {
    this.db = db;
  }

  list(url: URL): Response {
    const botId = readQueryParam(url.searchParams, "botId");
    const chatId = readQueryParam(url.searchParams, "chatId");
    const qRaw = readQueryParam(url.searchParams, "q");
    const limit = readLimit(url.searchParams);
    const q = qRaw === undefined || qRaw.trim() === "" ? undefined : parseOrInvalid(parsePageQuery(qRaw));
    const items = pages.listPages(this.db, { botId, chatId, q, limit });
    return Response.json({ pages: items });
  }

  async create(request: Request): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, PAGE_FIELDS);
    const botId = readRequiredString(body, "botId", 1, 200);
    const chatId = readChatId(body);
    const title = parseOrInvalid(parsePageTitle(requireField(body, "title")));
    const summary =
      body["summary"] === undefined ? "" : parseOrInvalid(parsePageSummary(body["summary"]));
    const contentType: PageContentType =
      body["contentType"] === undefined
        ? "markdown"
        : parseOrInvalid(parsePageContentType(body["contentType"]));
    const content = parseOrInvalid(parsePageContent(requireField(body, "content")));
    const contentError = checkPageContent(contentType, content);
    if (contentError !== null) throw invalidRequest(contentError);
    if (bots.getBot(this.db, botId) === null) throw notFound();
    if (chatId !== null) {
      const chat = chats.getChat(this.db, chatId);
      if (chat === null) throw notFound();
      if (chat.botId !== botId) throw invalidRequest("The chat belongs to another bot.");
    }
    const page = pages.insertPage(this.db, {
      botId,
      chatId,
      title,
      summary,
      contentType,
      content,
      author: "user",
    });
    return Response.json({ page }, { status: 201 });
  }

  get(id: string): Response {
    const page = pages.getPage(this.db, id);
    if (page === null) throw notFound();
    return Response.json({ page });
  }

  async update(request: Request, id: string): Promise<Response> {
    const body = expectObject(await readJsonBody(request));
    rejectUnknownFields(body, PAGE_UPDATE_FIELDS);
    if (
      body["title"] === undefined &&
      body["summary"] === undefined &&
      body["contentType"] === undefined &&
      body["content"] === undefined
    ) {
      throw invalidRequest("Provide at least one field to update.");
    }
    const title = body["title"] === undefined ? undefined : parseOrInvalid(parsePageTitle(body["title"]));
    const summary = body["summary"] === undefined ? undefined : parseOrInvalid(parsePageSummary(body["summary"]));
    const contentType: PageContentType | undefined =
      body["contentType"] === undefined
        ? undefined
        : parseOrInvalid(parsePageContentType(body["contentType"]));
    const content =
      body["content"] === undefined ? undefined : parseOrInvalid(parsePageContent(body["content"]));
    const patch: pages.UpdatePagePatch = {
      ...(title === undefined ? {} : { title }),
      ...(summary === undefined ? {} : { summary }),
      ...(contentType === undefined ? {} : { contentType }),
      ...(content === undefined ? {} : { content }),
    };
    let expectedVersion: number | undefined;
    if (body["expectedVersion"] !== undefined) {
      expectedVersion = parseOrInvalid(parseExpectedVersion(body["expectedVersion"]));
    }
    const result = pages.updatePage(this.db, id, patch, { expectedVersion, author: "user" });
    switch (result.kind) {
      case "not_found":
        throw notFound();
      case "version_conflict":
        throw new ApiError(
          409,
          "version_conflict",
          `The page is at version ${result.currentVersion}, not ${expectedVersion}.`,
        );
      case "invalid":
        throw invalidRequest(result.reason);
      case "updated":
        return Response.json({ page: result.page });
    }
  }

  remove(id: string): Response {
    if (!pages.removePage(this.db, id)) throw notFound();
    return new Response(null, { status: 204 });
  }

  listRevisions(url: URL, id: string): Response {
    if (pages.getPage(this.db, id) === null) throw notFound();
    const limit = readLimit(url.searchParams);
    const before = readBefore(url.searchParams);
    const revisions = pages.listPageRevisions(this.db, id, { limit, before: before ?? undefined });
    return Response.json({ revisions });
  }

  getRevision(id: string, rawVersion: string): Response {
    const version = parseRevisionVersion(rawVersion);
    if (version === null) throw notFound();
    const revision = pages.getPageRevision(this.db, id, version);
    if (revision === null) throw notFound();
    return Response.json({ revision });
  }
}
