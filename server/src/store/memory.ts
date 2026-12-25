import type { Database } from "bun:sqlite";
import { newId, nowIso } from "../domain/types.ts";

export interface MemoryNode {
  readonly id: string;
  readonly botId: string | null;
  readonly title: string;
  readonly body: string;
  readonly createdAt: string;
  readonly updatedAt: string;
}

interface NodeRow {
  readonly num: number;
  readonly id: string;
  readonly bot_id: string | null;
  readonly title: string;
  readonly body: string;
  readonly created_at: string;
  readonly updated_at: string;
}

const COLUMNS = "num, id, bot_id, title, body, created_at, updated_at";

function toNode(row: NodeRow): MemoryNode {
  return {
    id: row.id,
    botId: row.bot_id,
    title: row.title,
    body: row.body,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

/** botId null means the node is shared by all bots. */
export function insertMemoryNode(db: Database, input: { botId: string | null; title: string; body: string }): MemoryNode {
  const now = nowIso();
  const node: MemoryNode = {
    id: newId(),
    botId: input.botId,
    title: input.title,
    body: input.body,
    createdAt: now,
    updatedAt: now,
  };
  db.run("INSERT INTO memory_nodes (id, bot_id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)", [
    node.id,
    node.botId,
    node.title,
    node.body,
    node.createdAt,
    node.updatedAt,
  ]);
  return node;
}

export function getMemoryNode(db: Database, id: string): MemoryNode | null {
  const row = db.query<NodeRow, [string]>(`SELECT ${COLUMNS} FROM memory_nodes WHERE id = ?`).get(id);
  return row === null ? null : toNode(row);
}

export function updateMemoryNode(
  db: Database,
  id: string,
  patch: { title?: string; body?: string },
): MemoryNode | null {
  const existing = getMemoryNode(db, id);
  if (existing === null) return null;
  const title = patch.title ?? existing.title;
  const body = patch.body ?? existing.body;
  const updatedAt = nowIso();
  db.run("UPDATE memory_nodes SET title = ?, body = ?, updated_at = ? WHERE id = ?", [title, body, updatedAt, id]);
  return { ...existing, title, body, updatedAt };
}

export function removeMemoryNode(db: Database, id: string): boolean {
  const result = db.run("DELETE FROM memory_nodes WHERE id = ?", [id]);
  return result.changes > 0;
}

/**
 * Full-text search over the nodes of one bot plus the shared ones, best match
 * first. Every term is wrapped in double quotes (inner quotes doubled) and the
 * terms are ANDed, so FTS5 syntax in user text can never raise. Terms with no
 * letter or digit are ignored; a query of only such terms matches nothing.
 */
export function searchMemoryNodes(
  db: Database,
  query: string,
  options: { botId: string; limit?: number },
): MemoryNode[] {
  // Split on NUL too: it would end the query text early inside a quoted term.
  const terms = query.split(/[\s\0]+/).filter((term) => /[\p{L}\p{N}]/u.test(term));
  if (terms.length === 0) return [];
  const match = terms.map((term) => `"${term.replace(/"/g, '""')}"`).join(" AND ");
  const limit = options.limit ?? 20;
  const rows = db
    .query<NodeRow, [string, string, number]>(
      `SELECT n.num, n.id, n.bot_id, n.title, n.body, n.created_at, n.updated_at
       FROM memory_nodes_fts JOIN memory_nodes n ON n.num = memory_nodes_fts.rowid
       WHERE memory_nodes_fts MATCH ? AND (n.bot_id = ? OR n.bot_id IS NULL)
       ORDER BY memory_nodes_fts.rank
       LIMIT ?`,
    )
    .all(match, options.botId, limit);
  return rows.map((row) => toNode(row));
}
