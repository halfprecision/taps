import type { Database } from "bun:sqlite";
import {
  checkPageContent,
  type Page,
  type PageAuthor,
  type PageContentType,
  type PageListItem,
  type PageRevision,
  type PageRevisionListItem,
} from "../domain/pages.ts";
import { newId, nowIso } from "../domain/types.ts";

interface PageRow {
  readonly id: string;
  readonly bot_id: string;
  readonly chat_id: string | null;
  readonly title: string;
  readonly summary: string;
  readonly content_type: PageContentType;
  readonly content: string;
  readonly version: number;
  readonly created_at: string;
  readonly updated_at: string;
}

interface PageListRow {
  readonly id: string;
  readonly bot_id: string;
  readonly chat_id: string | null;
  readonly title: string;
  readonly summary: string;
  readonly content_type: PageContentType;
  readonly version: number;
  readonly created_at: string;
  readonly updated_at: string;
}

interface PageRevisionRow {
  readonly page_id: string;
  readonly version: number;
  readonly title: string;
  readonly summary: string;
  readonly content_type: PageContentType;
  readonly content: string;
  readonly author: PageAuthor;
  readonly created_at: string;
}

interface PageRevisionListRow {
  readonly page_id: string;
  readonly version: number;
  readonly title: string;
  readonly summary: string;
  readonly content_type: PageContentType;
  readonly author: PageAuthor;
  readonly created_at: string;
}

export interface InsertPageInput {
  readonly botId: string;
  readonly chatId?: string | null | undefined;
  readonly title: string;
  readonly summary?: string | undefined;
  readonly contentType: PageContentType;
  readonly content: string;
  readonly author: PageAuthor;
}

export interface UpdatePagePatch {
  readonly title?: string | undefined;
  readonly summary?: string | undefined;
  readonly contentType?: PageContentType | undefined;
  readonly content?: string | undefined;
}

export type UpdatePageResult =
  | { readonly kind: "updated"; readonly page: Page }
  | { readonly kind: "not_found" }
  | { readonly kind: "version_conflict"; readonly currentVersion: number }
  | { readonly kind: "invalid"; readonly reason: string };

const COLUMNS =
  "id, bot_id, chat_id, title, summary, content_type, content, version, created_at, updated_at";
const LIST_COLUMNS = "id, bot_id, chat_id, title, summary, content_type, version, created_at, updated_at";
const REVISION_COLUMNS = "page_id, version, title, summary, content_type, content, author, created_at";
const REVISION_LIST_COLUMNS = "page_id, version, title, summary, content_type, author, created_at";

function toPage(row: PageRow): Page {
  return {
    id: row.id,
    botId: row.bot_id,
    chatId: row.chat_id,
    title: row.title,
    summary: row.summary,
    contentType: row.content_type,
    version: row.version,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    content: row.content,
  };
}

function toListItem(row: PageListRow): PageListItem {
  return {
    id: row.id,
    botId: row.bot_id,
    chatId: row.chat_id,
    title: row.title,
    summary: row.summary,
    contentType: row.content_type,
    version: row.version,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

function toRevision(row: PageRevisionRow): PageRevision {
  return {
    pageId: row.page_id,
    version: row.version,
    title: row.title,
    summary: row.summary,
    contentType: row.content_type,
    author: row.author,
    createdAt: row.created_at,
    content: row.content,
  };
}

function toRevisionListItem(row: PageRevisionListRow): PageRevisionListItem {
  return {
    pageId: row.page_id,
    version: row.version,
    title: row.title,
    summary: row.summary,
    contentType: row.content_type,
    author: row.author,
    createdAt: row.created_at,
  };
}

function escapeLike(text: string): string {
  return text.replace(/[\\%_]/g, (character) => `\\${character}`);
}

export function insertPage(db: Database, input: InsertPageInput): Page {
  return db.transaction(() => {
    const now = nowIso();
    const id = newId();
    const summary = input.summary ?? "";
    db.run(
      `INSERT INTO pages
         (id, bot_id, chat_id, title, summary, content_type, content, version, created_at, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?)`,
      [id, input.botId, input.chatId ?? null, input.title, summary, input.contentType, input.content, now, now],
    );
    db.run(
      `INSERT INTO page_revisions
         (page_id, version, title, summary, content_type, content, author, created_at)
       VALUES (?, 1, ?, ?, ?, ?, ?, ?)`,
      [id, input.title, summary, input.contentType, input.content, input.author, now],
    );
    const page = getPage(db, id);
    if (page === null) throw new Error("page disappeared while inserting it");
    return page;
  })();
}

export function getPage(db: Database, id: string): Page | null {
  const row = db.query<PageRow, [string]>(`SELECT ${COLUMNS} FROM pages WHERE id = ?`).get(id);
  return row === null ? null : toPage(row);
}

export function listPages(
  db: Database,
  options: {
    botId?: string | undefined;
    chatId?: string | undefined;
    q?: string | undefined;
    limit?: number | undefined;
  },
): PageListItem[] {
  const clauses: string[] = [];
  const params: (string | number)[] = [];
  if (options.botId !== undefined) {
    clauses.push("bot_id = ?");
    params.push(options.botId);
  }
  if (options.chatId !== undefined) {
    clauses.push("chat_id = ?");
    params.push(options.chatId);
  }
  if (options.q !== undefined) {
    const pattern = `%${escapeLike(options.q)}%`;
    clauses.push("(title LIKE ? ESCAPE '\\' OR summary LIKE ? ESCAPE '\\' OR content LIKE ? ESCAPE '\\')");
    params.push(pattern, pattern, pattern);
  }
  const where = clauses.length === 0 ? "" : `WHERE ${clauses.join(" AND ")}`;
  params.push(options.limit ?? 50);
  return db
    .query<PageListRow, (string | number)[]>(
      `SELECT ${LIST_COLUMNS} FROM pages ${where} ORDER BY updated_at DESC, rowid DESC LIMIT ?`,
    )
    .all(...params)
    .map((row) => toListItem(row));
}

export function updatePage(
  db: Database,
  id: string,
  patch: UpdatePagePatch,
  options: { expectedVersion?: number | undefined; author: PageAuthor },
): UpdatePageResult {
  return db.transaction((): UpdatePageResult => {
    const existing = getPage(db, id);
    if (existing === null) return { kind: "not_found" };
    if (options.expectedVersion !== undefined && existing.version !== options.expectedVersion) {
      return { kind: "version_conflict", currentVersion: existing.version };
    }
    const title = patch.title ?? existing.title;
    const summary = patch.summary ?? existing.summary;
    const contentType = patch.contentType ?? existing.contentType;
    const content = patch.content ?? existing.content;
    const invalid = checkPageContent(contentType, content);
    if (invalid !== null) return { kind: "invalid", reason: invalid };
    const now = nowIso();
    const version = existing.version + 1;
    db.run(
      `UPDATE pages
       SET title = ?, summary = ?, content_type = ?, content = ?, version = ?, updated_at = ?
       WHERE id = ?`,
      [title, summary, contentType, content, version, now, id],
    );
    db.run(
      `INSERT INTO page_revisions
         (page_id, version, title, summary, content_type, content, author, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
      [id, version, title, summary, contentType, content, options.author, now],
    );
    const page = getPage(db, id);
    if (page === null) throw new Error("page disappeared while updating it");
    return { kind: "updated", page };
  })();
}

export function removePage(db: Database, id: string): boolean {
  return db.transaction(() => {
    const existing = db.query<{ id: string }, [string]>("SELECT id FROM pages WHERE id = ?").get(id);
    if (existing === null) return false;
    db.run("DELETE FROM pages WHERE id = ?", [id]);
    return true;
  })();
}

export function listPageRevisions(
  db: Database,
  pageId: string,
  options: { limit?: number | undefined; before?: number | undefined },
): PageRevisionListItem[] {
  const params: (string | number)[] = [pageId];
  let beforeClause = "";
  if (options.before !== undefined) {
    beforeClause = " AND version < ?";
    params.push(options.before);
  }
  params.push(options.limit ?? 50);
  return db
    .query<PageRevisionListRow, (string | number)[]>(
      `SELECT ${REVISION_LIST_COLUMNS} FROM page_revisions
       WHERE page_id = ?${beforeClause}
       ORDER BY version DESC LIMIT ?`,
    )
    .all(...params)
    .map((row) => toRevisionListItem(row));
}

export function getPageRevision(db: Database, pageId: string, version: number): PageRevision | null {
  const row = db
    .query<PageRevisionRow, [string, number]>(
      `SELECT ${REVISION_COLUMNS} FROM page_revisions WHERE page_id = ? AND version = ?`,
    )
    .get(pageId, version);
  return row === null ? null : toRevision(row);
}
