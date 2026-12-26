import type { Database } from "bun:sqlite";
import { DEFAULT_MEMORY_PATH, type MemoryPathFilter } from "../domain/memory.ts";
import { newId, nowIso } from "../domain/types.ts";

export interface MemoryNode {
  readonly id: string;
  readonly botId: string | null;
  readonly path: string;
  readonly title: string;
  readonly body: string;
  readonly createdAt: string;
  readonly updatedAt: string;
}

interface NodeRow {
  readonly num: number;
  readonly id: string;
  readonly bot_id: string | null;
  readonly path: string;
  readonly title: string;
  readonly body: string;
  readonly created_at: string;
  readonly updated_at: string;
}

const COLUMNS = "num, id, bot_id, path, title, body, created_at, updated_at";
const NODE_COLUMNS = "n.num, n.id, n.bot_id, n.path, n.title, n.body, n.created_at, n.updated_at";

function toNode(row: NodeRow): MemoryNode {
  return {
    id: row.id,
    botId: row.bot_id,
    path: row.path,
    title: row.title,
    body: row.body,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

/** botId null means the node is shared by all bots. */
export function insertMemoryNode(
  db: Database,
  input: { botId: string | null; path?: string | undefined; title: string; body: string },
): MemoryNode {
  const now = nowIso();
  const node: MemoryNode = {
    id: newId(),
    botId: input.botId,
    path: input.path ?? DEFAULT_MEMORY_PATH,
    title: input.title,
    body: input.body,
    createdAt: now,
    updatedAt: now,
  };
  db.run(
    "INSERT INTO memory_nodes (id, bot_id, path, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
    [node.id, node.botId, node.path, node.title, node.body, node.createdAt, node.updatedAt],
  );
  return node;
}

export function getMemoryNode(db: Database, id: string): MemoryNode | null {
  const row = db.query<NodeRow, [string]>(`SELECT ${COLUMNS} FROM memory_nodes WHERE id = ?`).get(id);
  return row === null ? null : toNode(row);
}

export function updateMemoryNode(
  db: Database,
  id: string,
  patch: { path?: string | undefined; title?: string | undefined; body?: string | undefined },
): MemoryNode | null {
  const existing = getMemoryNode(db, id);
  if (existing === null) return null;
  const path = patch.path ?? existing.path;
  const title = patch.title ?? existing.title;
  const body = patch.body ?? existing.body;
  const updatedAt = nowIso();
  db.run("UPDATE memory_nodes SET path = ?, title = ?, body = ?, updated_at = ? WHERE id = ?", [
    path,
    title,
    body,
    updatedAt,
    id,
  ]);
  return { ...existing, path, title, body, updatedAt };
}

export function removeMemoryNode(db: Database, id: string): boolean {
  const result = db.run("DELETE FROM memory_nodes WHERE id = ?", [id]);
  return result.changes > 0;
}

interface NodeFilter {
  readonly botId?: string | undefined;
  readonly path?: MemoryPathFilter | undefined;
}

function addFilterClauses(clauses: string[], params: (string | number)[], filter: NodeFilter): void {
  if (filter.botId !== undefined) {
    clauses.push("(n.bot_id = ? OR n.bot_id IS NULL)");
    params.push(filter.botId);
  }
  const path = filter.path;
  if (path !== undefined) {
    if (path.kind === "exact") {
      clauses.push("n.path = ?");
      params.push(path.path);
    } else {
      // Range instead of LIKE: "_" is a wildcard in LIKE, and "/" is just before "0".
      clauses.push("n.path >= ? AND n.path < ?");
      params.push(`${path.prefix}/`, `${path.prefix}0`);
    }
  }
}

/**
 * Full-text search over matching nodes, best match first. Every term is wrapped
 * in double quotes (inner quotes doubled) and the terms are ANDed or ORed, so
 * FTS5 syntax in user text can never raise. Terms with no letter or digit are
 * ignored; a query of only such terms matches nothing.
 */
export function searchMemoryNodes(
  db: Database,
  query: string,
  options: { botId?: string | undefined; path?: MemoryPathFilter | undefined; limit?: number; match?: "all" | "any" },
): MemoryNode[] {
  // Split on NUL too: it would end the query text early inside a quoted term.
  const terms = query.split(/[\s\0]+/).filter((term) => /[\p{L}\p{N}]/u.test(term));
  if (terms.length === 0) return [];
  const joiner = options.match === "any" ? " OR " : " AND ";
  const match = terms.map((term) => `"${term.replace(/"/g, '""')}"`).join(joiner);
  const clauses: string[] = [];
  const params: (string | number)[] = [match];
  addFilterClauses(clauses, params, options);
  params.push(options.limit ?? 20);
  const rows = db
    .query<NodeRow, (string | number)[]>(
      `SELECT ${NODE_COLUMNS}
       FROM memory_nodes_fts JOIN memory_nodes n ON n.num = memory_nodes_fts.rowid
       WHERE memory_nodes_fts MATCH ?${clauses.map((clause) => ` AND ${clause}`).join("")}
       ORDER BY bm25(memory_nodes_fts, 4.0, 1.0, 2.0) ASC, n.updated_at DESC, n.num DESC
       LIMIT ?`,
    )
    .all(...params);
  return rows.map((row) => toNode(row));
}

export function listMemoryNodes(
  db: Database,
  options: { botId?: string | undefined; path?: MemoryPathFilter | undefined; limit: number },
): MemoryNode[] {
  const clauses: string[] = [];
  const params: (string | number)[] = [];
  addFilterClauses(clauses, params, options);
  params.push(options.limit);
  const where = clauses.length === 0 ? "" : `WHERE ${clauses.join(" AND ")}`;
  const rows = db
    .query<NodeRow, (string | number)[]>(
      `SELECT ${NODE_COLUMNS}
       FROM memory_nodes n
       ${where}
       ORDER BY n.updated_at DESC, n.num DESC
       LIMIT ?`,
    )
    .all(...params);
  return rows.map((row) => toNode(row));
}

export function countMemoryNodes(db: Database, options: NodeFilter = {}): number {
  const clauses: string[] = [];
  const params: (string | number)[] = [];
  addFilterClauses(clauses, params, options);
  const where = clauses.length === 0 ? "" : `WHERE ${clauses.join(" AND ")}`;
  const row = db
    .query<{ n: number }, (string | number)[]>(`SELECT COUNT(*) AS n FROM memory_nodes n ${where}`)
    .get(...params);
  return row?.n ?? 0;
}
