import type { Database } from "bun:sqlite";
import {
  DEFAULT_MEMORY_PATH,
  type MemoryArchiveReason,
  type MemoryConfidence,
  type MemoryOrigin,
  type MemoryPathFilter,
  type MemoryStatus,
} from "../domain/memory.ts";
import { factFingerprint, sameFact } from "../domain/memory-safety.ts";
import { newId, nowIso } from "../domain/types.ts";
import { bumpMemoryForgetGeneration } from "./memory-settings.ts";

export interface MemoryNode {
  readonly id: string;
  readonly botId: string | null;
  readonly path: string;
  readonly title: string;
  readonly body: string;
  readonly status: MemoryStatus;
  readonly confidence: MemoryConfidence;
  readonly origin: MemoryOrigin;
  readonly sourceChatId: string | null;
  readonly sourceMessageId: string | null;
  readonly sourceQuote: string | null;
  readonly expiresAt: string | null;
  readonly archivedAt: string | null;
  readonly archiveReason: MemoryArchiveReason | null;
  readonly supersededBy: string | null;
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
  readonly status: MemoryStatus;
  readonly confidence: MemoryConfidence;
  readonly origin: MemoryOrigin;
  readonly source_chat_id: string | null;
  readonly source_message_id: string | null;
  readonly source_quote: string | null;
  readonly expires_at: string | null;
  readonly archived_at: string | null;
  readonly archive_reason: MemoryArchiveReason | null;
  readonly superseded_by: string | null;
  readonly created_at: string;
  readonly updated_at: string;
}

const COLUMNS =
  "num, id, bot_id, path, title, body, status, confidence, origin, source_chat_id, source_message_id, source_quote, expires_at, archived_at, archive_reason, superseded_by, created_at, updated_at";
const NODE_COLUMNS =
  "n.num, n.id, n.bot_id, n.path, n.title, n.body, n.status, n.confidence, n.origin, n.source_chat_id, n.source_message_id, n.source_quote, n.expires_at, n.archived_at, n.archive_reason, n.superseded_by, n.created_at, n.updated_at";

function toNode(row: NodeRow): MemoryNode {
  return {
    id: row.id,
    botId: row.bot_id,
    path: row.path,
    title: row.title,
    body: row.body,
    status: row.status,
    confidence: row.confidence,
    origin: row.origin,
    sourceChatId: row.source_chat_id,
    sourceMessageId: row.source_message_id,
    sourceQuote: row.source_quote,
    expiresAt: row.expires_at,
    archivedAt: row.archived_at,
    archiveReason: row.archive_reason,
    supersededBy: row.superseded_by,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

export interface InsertMemoryNodeInput {
  readonly botId: string | null;
  readonly path?: string | undefined;
  readonly title: string;
  readonly body: string;
  readonly status?: MemoryStatus | undefined;
  readonly confidence?: MemoryConfidence | undefined;
  readonly origin?: MemoryOrigin | undefined;
  readonly sourceChatId?: string | null | undefined;
  readonly sourceMessageId?: string | null | undefined;
  readonly sourceQuote?: string | null | undefined;
  readonly expiresAt?: string | null | undefined;
  readonly archivedAt?: string | null | undefined;
  readonly archiveReason?: MemoryArchiveReason | null | undefined;
  readonly supersededBy?: string | null | undefined;
  readonly now?: string | undefined;
  readonly createdAt?: string | undefined;
  readonly updatedAt?: string | undefined;
}

/** botId null means the node is shared by all bots. */
export function insertMemoryNode(db: Database, input: InsertMemoryNodeInput): MemoryNode {
  const now = input.now ?? nowIso();
  const createdAt = input.createdAt ?? now;
  const updatedAt = input.updatedAt ?? now;
  const node: MemoryNode = {
    id: newId(),
    botId: input.botId,
    path: input.path ?? DEFAULT_MEMORY_PATH,
    title: input.title,
    body: input.body,
    status: input.status ?? "active",
    confidence: input.confidence ?? "confirmed",
    origin: input.origin ?? "user",
    sourceChatId: input.sourceChatId ?? null,
    sourceMessageId: input.sourceMessageId ?? null,
    sourceQuote: input.sourceQuote ?? null,
    expiresAt: input.expiresAt ?? null,
    archivedAt: input.archivedAt ?? null,
    archiveReason: input.archiveReason ?? null,
    supersededBy: input.supersededBy ?? null,
    createdAt,
    updatedAt,
  };
  db.run(
    `INSERT INTO memory_nodes
       (id, bot_id, path, title, body, status, confidence, origin,
        source_chat_id, source_message_id, source_quote, expires_at,
        archived_at, archive_reason, superseded_by, created_at, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    [
      node.id,
      node.botId,
      node.path,
      node.title,
      node.body,
      node.status,
      node.confidence,
      node.origin,
      node.sourceChatId,
      node.sourceMessageId,
      node.sourceQuote,
      node.expiresAt,
      node.archivedAt,
      node.archiveReason,
      node.supersededBy,
      node.createdAt,
      node.updatedAt,
    ],
  );
  return node;
}

export function getMemoryNode(db: Database, id: string): MemoryNode | null {
  const row = db.query<NodeRow, [string]>(`SELECT ${COLUMNS} FROM memory_nodes WHERE id = ?`).get(id);
  return row === null ? null : toNode(row);
}

export interface UpdateMemoryNodePatch {
  readonly path?: string | undefined;
  readonly title?: string | undefined;
  readonly body?: string | undefined;
  readonly confidence?: MemoryConfidence | undefined;
  readonly origin?: MemoryOrigin | undefined;
  readonly sourceQuote?: string | null | undefined;
  readonly expiresAt?: string | null | undefined;
  readonly now?: string | undefined;
}

export function updateMemoryNode(db: Database, id: string, patch: UpdateMemoryNodePatch): MemoryNode | null {
  const existing = getMemoryNode(db, id);
  if (existing === null) return null;
  const path = patch.path ?? existing.path;
  const title = patch.title ?? existing.title;
  const body = patch.body ?? existing.body;
  const confidence = patch.confidence ?? existing.confidence;
  const origin = patch.origin ?? existing.origin;
  const sourceQuote = patch.sourceQuote !== undefined ? patch.sourceQuote : existing.sourceQuote;
  const expiresAt = patch.expiresAt !== undefined ? patch.expiresAt : existing.expiresAt;
  const updatedAt = patch.now ?? nowIso();
  db.run(
    `UPDATE memory_nodes
     SET path = ?, title = ?, body = ?, confidence = ?, origin = ?, source_quote = ?, expires_at = ?, updated_at = ?
     WHERE id = ?`,
    [path, title, body, confidence, origin, sourceQuote, expiresAt, updatedAt, id],
  );
  return { ...existing, path, title, body, confidence, origin, sourceQuote, expiresAt, updatedAt };
}

export interface EditMemoryNodePatch {
  readonly path?: string | undefined;
  readonly title?: string | undefined;
  readonly body?: string | undefined;
  readonly confidence?: MemoryConfidence | undefined;
  readonly origin?: MemoryOrigin | undefined;
  readonly sourceQuote?: string | null | undefined;
  readonly expiresAt?: string | null | undefined;
  readonly now?: string | undefined;
}

/**
 * Updates a node in place. When title or body changes on an active node, the old
 * content is kept as an archived superseded snapshot and the active node becomes
 * confirmed.
 */
export function editMemoryNodeWithHistory(db: Database, id: string, patch: EditMemoryNodePatch): MemoryNode | null {
  const apply = db.transaction((): MemoryNode | null => {
    const existing = getMemoryNode(db, id);
    if (existing === null) return null;
    const now = patch.now ?? nowIso();
    const path = patch.path ?? existing.path;
    const title = patch.title ?? existing.title;
    const body = patch.body ?? existing.body;
    const sourceQuote = patch.sourceQuote !== undefined ? patch.sourceQuote : existing.sourceQuote;
    const expiresAt = patch.expiresAt !== undefined ? patch.expiresAt : existing.expiresAt;
    const contentChanged = title !== existing.title || body !== existing.body;
    if (contentChanged && existing.status === "active") {
      insertMemoryNode(db, {
        botId: existing.botId,
        path: existing.path,
        title: existing.title,
        body: existing.body,
        status: "archived",
        confidence: existing.confidence,
        origin: existing.origin,
        sourceChatId: existing.sourceChatId,
        sourceMessageId: existing.sourceMessageId,
        sourceQuote: existing.sourceQuote,
        expiresAt: existing.expiresAt,
        archivedAt: now,
        archiveReason: "superseded",
        supersededBy: existing.id,
        now: existing.createdAt,
      });
      db.run(
        `UPDATE memory_nodes
         SET path = ?, title = ?, body = ?, confidence = 'confirmed', origin = ?, source_quote = ?, expires_at = ?, updated_at = ?
         WHERE id = ?`,
        [path, title, body, patch.origin ?? existing.origin, sourceQuote, expiresAt, now, id],
      );
    } else {
      const confidence =
        patch.confidence ??
        (existing.status === "active" && path !== existing.path ? "confirmed" : existing.confidence);
      db.run(
        `UPDATE memory_nodes
         SET path = ?, title = ?, body = ?, confidence = ?, origin = ?, source_quote = ?, expires_at = ?, updated_at = ?
         WHERE id = ?`,
        [path, title, body, confidence, patch.origin ?? existing.origin, sourceQuote, expiresAt, now, id],
      );
    }
    clearForgottenFact(db, existing.botId, title, body);
    return getMemoryNode(db, id);
  });
  return apply.immediate();
}

export function confirmMemoryNode(db: Database, id: string, now?: string): MemoryNode | null {
  const at = now ?? nowIso();
  db.run("UPDATE memory_nodes SET confidence = 'confirmed', updated_at = ? WHERE id = ? AND status = 'active'", [
    at,
    id,
  ]);
  return getMemoryNode(db, id);
}

export function archiveMemoryNode(
  db: Database,
  id: string,
  reason: MemoryArchiveReason,
  options?: { readonly now?: string | undefined; readonly supersededBy?: string | null | undefined },
): MemoryNode | null {
  const at = options?.now ?? nowIso();
  db.run(
    `UPDATE memory_nodes
     SET status = 'archived', archived_at = ?, archive_reason = ?, superseded_by = ?, updated_at = ?
     WHERE id = ?`,
    [at, reason, options?.supersededBy ?? null, at, id],
  );
  return getMemoryNode(db, id);
}

export type RestoreMemoryNodeResult =
  | { readonly kind: "restored"; readonly node: MemoryNode }
  | { readonly kind: "not_found" }
  | { readonly kind: "invalid_state" }
  | { readonly kind: "duplicate" };

export function restoreMemoryNode(db: Database, id: string, now?: string): RestoreMemoryNodeResult {
  const apply = db.transaction((): RestoreMemoryNodeResult => {
    const existing = getMemoryNode(db, id);
    if (existing === null) return { kind: "not_found" };
    if (existing.status !== "archived") return { kind: "invalid_state" };
    const at = now ?? nowIso();
    const duplicates = findActiveExactDuplicates(
      db,
      existing.botId,
      existing.path,
      existing.title,
      existing.body,
    ).filter((node) => node.id !== existing.id);
    const superseded = duplicates.find((node) => existing.supersededBy !== null && node.id === existing.supersededBy);
    const unrelated = duplicates.find((node) => node !== superseded);
    if (unrelated !== undefined || (duplicates.length > 0 && superseded === undefined)) {
      return { kind: "duplicate" };
    }
    if (superseded !== undefined) {
      archiveMemoryNode(db, superseded.id, "superseded", { now: at, supersededBy: existing.id });
    }
    const nextExpiresAt =
      existing.expiresAt !== null && existing.expiresAt <= at ? null : existing.expiresAt;
    db.run(
      `UPDATE memory_nodes
       SET status = 'active', confidence = 'confirmed', archived_at = NULL, archive_reason = NULL,
           superseded_by = NULL, expires_at = ?, updated_at = ?
       WHERE id = ?`,
      [nextExpiresAt, at, existing.id],
    );
    clearForgottenFact(db, existing.botId, existing.title, existing.body);
    const node = getMemoryNode(db, existing.id);
    return node === null ? { kind: "not_found" } : { kind: "restored", node };
  });
  return apply.immediate();
}

/**
 * Deletes a node, every archived version superseded by it or with the same fact,
 * scrubs the FTS index through the delete trigger and records hash-only tombstones.
 */
export function permanentlyForgetMemoryNode(db: Database, id: string, now?: string): boolean {
  const apply = db.transaction((): boolean => {
    const target = getMemoryNode(db, id);
    if (target === null) return false;
    const at = now ?? nowIso();
    const toDelete = new Set<string>([id]);
    let changed = true;
    while (changed) {
      changed = false;
      const current = [...toDelete];
      const placeholders = current.map(() => "?").join(", ");
      const archived = db
        .query<NodeRow, (string | null)[]>(
          `SELECT ${COLUMNS} FROM memory_nodes
           WHERE status = 'archived' AND id NOT IN (${placeholders})`,
        )
        .all(...current)
        .map((row) => toNode(row));
      for (const row of archived) {
        const matchesSuperseded = row.supersededBy !== null && toDelete.has(row.supersededBy);
        const sameScope = row.botId === target.botId;
        const matchesFact = sameScope && sameFact(row.body, target.body);
        if (matchesSuperseded || matchesFact) {
          toDelete.add(row.id);
          changed = true;
        }
      }
    }
    const ids = [...toDelete];
    const placeholders = ids.map(() => "?").join(", ");
    const rows = db
      .query<NodeRow, string[]>(`SELECT ${COLUMNS} FROM memory_nodes WHERE id IN (${placeholders})`)
      .all(...ids)
      .map((row) => toNode(row));
    for (const row of rows) {
      const scopeKey = row.botId ?? "global";
      const fingerprints = new Set([factFingerprint(row.body), factFingerprint(`${row.title} ${row.body}`)]);
      for (const fingerprint of fingerprints) {
        if (fingerprint === "") continue;
        db.run(
          "INSERT OR IGNORE INTO memory_forgotten (bot_id, scope_key, fingerprint, forgotten_at) VALUES (?, ?, ?, ?)",
          [row.botId, scopeKey, fingerprint, at],
        );
      }
    }
    db.run(`DELETE FROM memory_nodes WHERE id IN (${placeholders})`, ids);
    bumpMemoryForgetGeneration(db, target.botId, at);
    return true;
  });
  return apply.immediate();
}

export function removeMemoryNode(db: Database, id: string): boolean {
  return permanentlyForgetMemoryNode(db, id);
}

function forgottenFingerprints(title: string, body: string): string[] {
  const values = new Set([factFingerprint(body), factFingerprint(`${title} ${body}`)]);
  values.delete("");
  return [...values];
}

export function isFactForgotten(
  db: Database,
  botId: string | null,
  title: string,
  body: string,
): boolean {
  const fingerprints = forgottenFingerprints(title, body);
  if (fingerprints.length === 0) return false;
  const placeholders = fingerprints.map(() => "?").join(", ");
  const scopeClause = botId === null ? "scope_key = 'global'" : "scope_key IN (?, 'global')";
  const params: string[] = [...fingerprints, ...(botId === null ? [] : [botId])];
  const row = db
    .query<{ id: number }, string[]>(
      `SELECT id FROM memory_forgotten WHERE fingerprint IN (${placeholders}) AND ${scopeClause} LIMIT 1`,
    )
    .get(...params);
  return row !== null;
}

export function clearForgottenFact(
  db: Database,
  botId: string | null,
  title: string,
  body: string,
): void {
  const fingerprints = forgottenFingerprints(title, body);
  if (fingerprints.length === 0) return;
  const placeholders = fingerprints.map(() => "?").join(", ");
  db.run(
    `DELETE FROM memory_forgotten WHERE scope_key = ? AND fingerprint IN (${placeholders})`,
    [botId ?? "global", ...fingerprints],
  );
}

export function findActiveExactDuplicates(
  db: Database,
  botId: string | null,
  path: string,
  title: string,
  body: string,
): MemoryNode[] {
  const rows = db
    .query<NodeRow, [string | null, string]>(
      `SELECT ${COLUMNS} FROM memory_nodes
       WHERE bot_id IS ? AND status = 'active' AND path = ?`,
    )
    .all(botId, path);
  return rows
    .map((row) => toNode(row))
    .filter((node) => sameFact(node.title, title) && sameFact(node.body, body));
}

export function hasManuallyArchivedFact(db: Database, botId: string | null, body: string): boolean {
  const rows =
    botId === null
      ? db
          .query<NodeRow, []>(
            `SELECT ${COLUMNS} FROM memory_nodes
             WHERE bot_id IS NULL AND status = 'archived' AND archive_reason = 'manual'`,
          )
          .all()
      : db
          .query<NodeRow, [string]>(
            `SELECT ${COLUMNS} FROM memory_nodes
             WHERE (bot_id = ? OR bot_id IS NULL) AND status = 'archived' AND archive_reason = 'manual'`,
          )
          .all(botId);
  return rows.some((row) => sameFact(row.body, body));
}

export function findActiveDuplicates(
  db: Database,
  botId: string | null,
  body: string,
  options?: { readonly includeShared?: boolean | undefined },
): MemoryNode[] {
  const shareScope = botId !== null && options?.includeShared === true;
  const rows =
    botId === null
      ? db
          .query<NodeRow, []>(`SELECT ${COLUMNS} FROM memory_nodes WHERE bot_id IS NULL AND status = 'active'`)
          .all()
      : shareScope
        ? db
            .query<NodeRow, [string]>(
              `SELECT ${COLUMNS} FROM memory_nodes WHERE (bot_id = ? OR bot_id IS NULL) AND status = 'active'`,
            )
            .all(botId)
        : db
            .query<NodeRow, [string]>(
              `SELECT ${COLUMNS} FROM memory_nodes WHERE bot_id = ? AND status = 'active'`,
            )
            .all(botId);
  return rows.map((row) => toNode(row)).filter((node) => sameFact(node.body, body));
}

export type MemoryBotScope = "bot_and_shared" | "bot_only" | "shared_only";

export interface NodeFilter {
  readonly botId?: string | undefined;
  readonly path?: MemoryPathFilter | undefined;
  readonly status?: MemoryStatus | "all" | undefined;
  readonly confidence?: MemoryConfidence | undefined;
  readonly excludeExpiredAt?: string | undefined;
  readonly botScope?: MemoryBotScope | undefined;
}

function addFilterClauses(clauses: string[], params: (string | number)[], filter: NodeFilter): void {
  const status = filter.status ?? "active";
  if (status !== "all") {
    clauses.push("n.status = ?");
    params.push(status);
  }
  if (filter.confidence !== undefined) {
    clauses.push("n.confidence = ?");
    params.push(filter.confidence);
  }
  if (filter.excludeExpiredAt !== undefined) {
    clauses.push("(n.expires_at IS NULL OR n.expires_at > ?)");
    params.push(filter.excludeExpiredAt);
  }
  if (filter.botScope === "shared_only") {
    clauses.push("n.bot_id IS NULL");
  } else if (filter.botId !== undefined) {
    if (filter.botScope === "bot_only") {
      clauses.push("n.bot_id = ?");
      params.push(filter.botId);
    } else {
      clauses.push("(n.bot_id = ? OR n.bot_id IS NULL)");
      params.push(filter.botId);
    }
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
  options: NodeFilter & {
    readonly limit?: number | undefined;
    readonly match?: "all" | "any" | undefined;
  },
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
       ORDER BY bm25(memory_nodes_fts, 4.0, 1.0, 2.0) ASC, CASE n.confidence WHEN 'confirmed' THEN 0 ELSE 1 END ASC, n.updated_at DESC, n.num DESC
       LIMIT ?`,
    )
    .all(...params);
  return rows.map((row) => toNode(row));
}

export function listMemoryNodes(
  db: Database,
  options: NodeFilter & { readonly limit: number },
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

