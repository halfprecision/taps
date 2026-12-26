import type { ParseResult } from "./memory.ts";

export const PAGE_CONTENT_TYPES = ["markdown", "json-blocks", "html-sandbox"] as const;
export type PageContentType = (typeof PAGE_CONTENT_TYPES)[number];
export type PageAuthor = "user" | "assistant";

export const MAX_PAGE_TITLE_LENGTH = 200;
export const MAX_PAGE_SUMMARY_LENGTH = 500;
export const MAX_PAGE_CONTENT_LENGTH = 200_000;
export const MAX_PAGE_QUERY_LENGTH = 500;

export interface PageListItem {
  readonly id: string;
  readonly botId: string;
  readonly chatId: string | null;
  readonly title: string;
  readonly summary: string;
  readonly contentType: PageContentType;
  readonly version: number;
  readonly createdAt: string;
  readonly updatedAt: string;
}

export interface Page extends PageListItem {
  readonly content: string;
}

export interface PageRevisionListItem {
  readonly pageId: string;
  readonly version: number;
  readonly title: string;
  readonly summary: string;
  readonly contentType: PageContentType;
  readonly author: PageAuthor;
  readonly createdAt: string;
}

export interface PageRevision extends PageRevisionListItem {
  readonly content: string;
}

export function isPageContentType(value: unknown): value is PageContentType {
  return typeof value === "string" && (PAGE_CONTENT_TYPES as readonly string[]).includes(value);
}

export function parsePageContentType(value: unknown): ParseResult<PageContentType> {
  if (typeof value !== "string") return { ok: false, reason: 'Field "contentType" must be a string.' };
  if (!isPageContentType(value)) {
    return { ok: false, reason: `Field "contentType" must be one of ${PAGE_CONTENT_TYPES.join(", ")}.` };
  }
  return { ok: true, value };
}

function parseTrimmedText(
  value: unknown,
  field: string,
  min: number,
  max: number,
): ParseResult<string> {
  if (typeof value !== "string") return { ok: false, reason: `Field "${field}" must be a string.` };
  if (value.includes("\0")) {
    return { ok: false, reason: `Field "${field}" must not contain NUL characters.` };
  }
  const normalized = value.trim().toWellFormed();
  if (normalized.length < min || normalized.length > max) {
    if (min > 0) {
      return { ok: false, reason: `Field "${field}" must be ${min} to ${max} characters after trimming.` };
    }
    return { ok: false, reason: `Field "${field}" must be at most ${max} characters after trimming.` };
  }
  return { ok: true, value: normalized };
}

export function parsePageTitle(value: unknown): ParseResult<string> {
  return parseTrimmedText(value, "title", 1, MAX_PAGE_TITLE_LENGTH);
}

export function parsePageSummary(value: unknown): ParseResult<string> {
  return parseTrimmedText(value, "summary", 0, MAX_PAGE_SUMMARY_LENGTH);
}

export function parsePageContent(value: unknown): ParseResult<string> {
  if (typeof value !== "string") return { ok: false, reason: 'Field "content" must be a string.' };
  if (value.includes("\0")) {
    return { ok: false, reason: 'Field "content" must not contain NUL characters.' };
  }
  // Kept untrimmed: layout and trailing newlines in a saved document matter.
  const normalized = value.toWellFormed();
  if (normalized.length > MAX_PAGE_CONTENT_LENGTH) {
    return { ok: false, reason: `Field "content" must be at most ${MAX_PAGE_CONTENT_LENGTH} characters.` };
  }
  return { ok: true, value: normalized };
}

export function parsePageQuery(value: unknown): ParseResult<string> {
  return parseTrimmedText(value, "q", 1, MAX_PAGE_QUERY_LENGTH);
}

export function parseExpectedVersion(value: unknown): ParseResult<number> {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 1) {
    return { ok: false, reason: 'Field "expectedVersion" must be a safe integer of at least 1.' };
  }
  return { ok: true, value };
}

/** Returns why content is invalid for its type, or null when it is acceptable. */
export function checkPageContent(contentType: PageContentType, content: string): string | null {
  if (contentType !== "json-blocks") return null;
  try {
    JSON.parse(content);
  } catch {
    return 'Field "content" must be valid JSON when "contentType" is "json-blocks".';
  }
  return null;
}
