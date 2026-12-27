import type { Database } from "bun:sqlite";
import { containsSecret } from "../domain/memory-safety.ts";
import { nowIso } from "../domain/types.ts";

export const SEARCH_TYPES = ["chats", "messages", "pages", "tasks", "memories"] as const;
export type SearchTypeParam = (typeof SEARCH_TYPES)[number];
export type SearchResultType = "chat" | "message" | "page" | "task" | "memory";

export interface SearchResult {
  readonly type: SearchResultType;
  readonly id: string;
  readonly title: string;
  readonly snippet: string;
  readonly updatedAt: string;
  readonly chatId: string | null;
  readonly messageId: string | null;
  readonly pageId: string | null;
  readonly taskId: string | null;
  readonly memoryId: string | null;
}

export interface GlobalSearchOptions {
  readonly types?: readonly SearchTypeParam[] | undefined;
  readonly limit?: number | undefined;
  readonly now?: string | undefined;
}

const MAX_SNIPPET_LENGTH = 200;

/**
 * Turns user text into a safe FTS5 MATCH expression. Every term with a letter or
 * digit is quoted (inner quotes doubled) and treated as a prefix, joined by AND.
 * Returns null when nothing searchable is left, so callers never run MATCH on it.
 */
export function buildFtsQuery(query: string): string | null {
  const terms = query.split(/[\s\0]+/).filter((term) => /[\p{L}\p{N}]/u.test(term));
  if (terms.length === 0) return null;
  return terms.map((term) => `"${term.replace(/"/g, '""')}"*`).join(" AND ");
}

function cleanText(text: string): string {
  return text.replace(/\s+/g, " ").trim();
}

function formatSnippet(raw: string | null | undefined, fallback: string): string {
  let text = cleanText(raw ?? "");
  if (text === "") text = cleanText(fallback);
  if (text.length <= MAX_SNIPPET_LENGTH) return text;
  return `${text.slice(0, MAX_SNIPPET_LENGTH - 1).trimEnd()}…`;
}

interface ChatRow {
  readonly id: string;
  readonly title: string;
  readonly updated_at: string;
  readonly snippet: string | null;
}

interface MessageRow {
  readonly id: string;
  readonly chat_id: string;
  readonly chat_title: string;
  readonly completed_at: string | null;
  readonly created_at: string;
  readonly body: string;
  readonly snippet: string | null;
}

interface PageRow {
  readonly id: string;
  readonly chat_id: string | null;
  readonly title: string;
  readonly summary: string;
  readonly content: string;
  readonly updated_at: string;
  readonly snippet: string | null;
}

interface TaskRow {
  readonly id: string;
  readonly chat_id: string | null;
  readonly title: string;
  readonly prompt: string;
  readonly summary: string | null;
  readonly result: string | null;
  readonly updated_at: string;
  readonly snippet: string | null;
}

interface MemoryRow {
  readonly id: string;
  readonly title: string;
  readonly body: string;
  readonly source_chat_id: string | null;
  readonly source_message_id: string | null;
  readonly updated_at: string;
  readonly snippet: string | null;
}

function searchChats(db: Database, match: string, limit: number): SearchResult[] {
  const rows = db
    .query<ChatRow, [string, number]>(
      `SELECT c.id, c.title, c.updated_at,
              snippet(chats_fts, 0, '', '', '…', 20) AS snippet
       FROM chats_fts
       JOIN chats c ON c.rowid = chats_fts.rowid
       WHERE chats_fts MATCH ?
       ORDER BY bm25(chats_fts) ASC, c.updated_at DESC, c.id DESC
       LIMIT ?`,
    )
    .all(match, limit);
  return rows.map((row) => ({
    type: "chat",
    id: row.id,
    title: row.title,
    snippet: formatSnippet(row.snippet, row.title),
    updatedAt: row.updated_at,
    chatId: row.id,
    messageId: null,
    pageId: null,
    taskId: null,
    memoryId: null,
  }));
}

function searchMessages(db: Database, match: string, limit: number): SearchResult[] {
  const fetchLimit = Math.max(limit * 4, limit + 50);
  const rows = db
    .query<MessageRow, [string, number]>(
      `SELECT m.id, m.chat_id, c.title AS chat_title, m.completed_at, m.created_at,
              message_blocks_fts.body AS body,
              snippet(message_blocks_fts, 2, '', '', '…', 20) AS snippet
       FROM message_blocks_fts
       JOIN messages m ON m.id = message_blocks_fts.message_id
       JOIN chats c ON c.id = m.chat_id
       WHERE message_blocks_fts MATCH ? AND m.visibility = 'visible'
       ORDER BY bm25(message_blocks_fts) ASC,
                COALESCE(m.completed_at, m.created_at) DESC,
                m.id DESC
       LIMIT ?`,
    )
    .all(match, fetchLimit);
  const seen = new Set<string>();
  const results: SearchResult[] = [];
  for (const row of rows) {
    if (seen.has(row.id)) continue;
    seen.add(row.id);
    results.push({
      type: "message",
      id: row.id,
      title: row.chat_title,
      snippet: formatSnippet(row.snippet, row.body),
      updatedAt: row.completed_at ?? row.created_at,
      chatId: row.chat_id,
      messageId: row.id,
      pageId: null,
      taskId: null,
      memoryId: null,
    });
    if (results.length >= limit) break;
  }
  return results;
}

function searchPages(db: Database, match: string, limit: number): SearchResult[] {
  const rows = db
    .query<PageRow, [string, number]>(
      `SELECT p.id, p.chat_id, p.title, p.summary, p.content, p.updated_at,
              snippet(pages_fts, -1, '', '', '…', 20) AS snippet
       FROM pages_fts
       JOIN pages p ON p.rowid = pages_fts.rowid
       WHERE pages_fts MATCH ?
       ORDER BY bm25(pages_fts, 4.0, 2.0, 1.0) ASC, p.updated_at DESC, p.id DESC
       LIMIT ?`,
    )
    .all(match, limit);
  return rows.map((row) => ({
    type: "page",
    id: row.id,
    title: row.title,
    snippet: formatSnippet(row.snippet, row.summary || row.content || row.title),
    updatedAt: row.updated_at,
    chatId: row.chat_id,
    messageId: null,
    pageId: row.id,
    taskId: null,
    memoryId: null,
  }));
}

function searchTasks(db: Database, match: string, limit: number): SearchResult[] {
  const rows = db
    .query<TaskRow, [string, number]>(
      `SELECT t.id, t.chat_id, t.title, t.prompt, t.summary, t.result, t.updated_at,
              snippet(tasks_fts, -1, '', '', '…', 20) AS snippet
       FROM tasks_fts
       JOIN tasks t ON t.rowid = tasks_fts.rowid
       WHERE tasks_fts MATCH ?
       ORDER BY bm25(tasks_fts, 4.0, 1.0, 2.0, 1.5) ASC, t.updated_at DESC, t.id DESC
       LIMIT ?`,
    )
    .all(match, limit);
  return rows.map((row) => ({
    type: "task",
    id: row.id,
    title: row.title,
    snippet: formatSnippet(row.snippet, row.summary || row.result || row.prompt || row.title),
    updatedAt: row.updated_at,
    chatId: row.chat_id,
    messageId: null,
    pageId: null,
    taskId: row.id,
    memoryId: null,
  }));
}

function searchMemories(db: Database, match: string, limit: number, now: string): SearchResult[] {
  const rows = db
    .query<MemoryRow, [string, string, number]>(
      `SELECT n.id, n.title, n.body, n.source_chat_id, n.source_message_id, n.updated_at,
              snippet(memory_nodes_fts, -1, '', '', '…', 20) AS snippet
       FROM memory_nodes_fts
       JOIN memory_nodes n ON n.num = memory_nodes_fts.rowid
       WHERE memory_nodes_fts MATCH ?
         AND n.status = 'active'
         AND (n.expires_at IS NULL OR n.expires_at > ?)
       ORDER BY bm25(memory_nodes_fts, 4.0, 1.0, 2.0) ASC,
                CASE n.confidence WHEN 'confirmed' THEN 0 ELSE 1 END ASC,
                n.updated_at DESC,
                n.num DESC
       LIMIT ?`,
    )
    .all(match, now, limit);
  const results: SearchResult[] = [];
  for (const row of rows) {
    if (containsSecret(row.title) || containsSecret(row.body)) continue;
    results.push({
      type: "memory",
      id: row.id,
      title: row.title,
      snippet: formatSnippet(row.snippet, row.body || row.title),
      updatedAt: row.updated_at,
      chatId: row.source_chat_id,
      messageId: row.source_message_id,
      pageId: null,
      taskId: null,
      memoryId: row.id,
    });
    if (results.length >= limit) break;
  }
  return results;
}

function normalizeTypes(types: readonly SearchTypeParam[] | undefined): SearchTypeParam[] {
  if (types === undefined) return [...SEARCH_TYPES];
  const selected: SearchTypeParam[] = [];
  for (const type of types) {
    if (SEARCH_TYPES.includes(type) && !selected.includes(type)) selected.push(type);
  }
  return selected;
}

export function globalSearch(
  db: Database,
  query: string,
  options: GlobalSearchOptions = {},
): SearchResult[] {
  const match = buildFtsQuery(query);
  if (match === null) return [];
  const requested = normalizeTypes(options.types);
  if (requested.length === 0) return [];
  const limit =
    options.limit === undefined || !Number.isFinite(options.limit)
      ? 20
      : Math.max(1, Math.floor(options.limit));
  const now = options.now ?? nowIso();

  const lists: SearchResult[][] = [];
  for (const type of requested) {
    switch (type) {
      case "chats":
        lists.push(searchChats(db, match, limit));
        break;
      case "messages":
        lists.push(searchMessages(db, match, limit));
        break;
      case "pages":
        lists.push(searchPages(db, match, limit));
        break;
      case "tasks":
        lists.push(searchTasks(db, match, limit));
        break;
      case "memories":
        lists.push(searchMemories(db, match, limit + 20, now));
        break;
    }
  }

  if (requested.length === 1) {
    return (lists[0] ?? []).slice(0, limit);
  }

  const results: SearchResult[] = [];
  let rank = 0;
  while (results.length < limit) {
    const round: Array<{ readonly result: SearchResult; readonly order: number }> = [];
    for (let index = 0; index < lists.length; index += 1) {
      const item = lists[index]?.[rank];
      if (item !== undefined) round.push({ result: item, order: index });
    }
    if (round.length === 0) break;
    round.sort((left, right) => {
      if (left.result.updatedAt !== right.result.updatedAt) {
        return left.result.updatedAt < right.result.updatedAt ? 1 : -1;
      }
      return left.order - right.order;
    });
    for (const entry of round) {
      if (results.length >= limit) break;
      results.push(entry.result);
    }
    rank += 1;
  }
  return results;
}
