import type { Database } from "bun:sqlite";
import { decodeBlock, encodeBlock, type MessageBlock } from "../domain/blocks.ts";
import type { Message, MessageRole, MessageStatus, MessageVisibility } from "../domain/types.ts";
import { newId, nowIso } from "../domain/types.ts";

interface MessageRow {
  readonly id: string;
  readonly chat_id: string;
  readonly turn_id: string;
  readonly seq: number;
  readonly role: MessageRole;
  readonly visibility: MessageVisibility;
  readonly status: MessageStatus;
  readonly created_at: string;
  readonly completed_at: string | null;
}

interface BlockRow {
  readonly message_id: string;
  readonly type: string;
  readonly data: string;
}

const COLUMNS = "id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at";

function toMessage(row: MessageRow, blocks: readonly MessageBlock[]): Message {
  return {
    id: row.id,
    chatId: row.chat_id,
    turnId: row.turn_id,
    seq: row.seq,
    role: row.role,
    visibility: row.visibility,
    status: row.status,
    blocks,
    createdAt: row.created_at,
    completedAt: row.completed_at,
  };
}

function loadBlocks(db: Database, messageId: string): MessageBlock[] {
  const rows = db
    .query<BlockRow, [string]>("SELECT message_id, type, data FROM message_blocks WHERE message_id = ? ORDER BY position ASC")
    .all(messageId);
  return rows.map((row) => decodeBlock(row.type, row.data));
}

/** Loads the blocks of several messages with one query, not one per message. */
function withBlocks(db: Database, rows: readonly MessageRow[]): Message[] {
  if (rows.length === 0) return [];
  const ids = rows.map((row) => row.id);
  const placeholders = ids.map(() => "?").join(", ");
  const blockRows = db
    .query<BlockRow, string[]>(
      `SELECT message_id, type, data FROM message_blocks WHERE message_id IN (${placeholders}) ORDER BY message_id ASC, position ASC`,
    )
    .all(...ids);
  const byMessage = new Map<string, MessageBlock[]>();
  for (const row of blockRows) {
    const list = byMessage.get(row.message_id) ?? [];
    list.push(decodeBlock(row.type, row.data));
    byMessage.set(row.message_id, list);
  }
  return rows.map((row) => toMessage(row, byMessage.get(row.id) ?? []));
}

export interface NewMessage {
  readonly chatId: string;
  readonly turnId: string;
  readonly role: MessageRole;
  readonly visibility: MessageVisibility;
  readonly status: MessageStatus;
  readonly blocks: readonly MessageBlock[];
}

/**
 * Inserts a message with seq = max+1 for its chat. Callers wrap this in a
 * transaction when the insert must be atomic with other writes.
 */
export function insertMessage(db: Database, input: NewMessage): Message {
  const id = newId();
  const createdAt = nowIso();
  const row = db
    .query<{ seq: number }, [string]>("SELECT COALESCE(MAX(seq), 0) + 1 AS seq FROM messages WHERE chat_id = ?")
    .get(input.chatId);
  const seq = row?.seq ?? 1;
  const completedAt = input.status === "streaming" ? null : createdAt;
  db.run(
    "INSERT INTO messages (id, chat_id, turn_id, seq, role, visibility, status, created_at, completed_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
    [id, input.chatId, input.turnId, seq, input.role, input.visibility, input.status, createdAt, completedAt],
  );
  let position = 0;
  for (const block of input.blocks) {
    insertBlock(db, id, position, block);
    position += 1;
  }
  return {
    id,
    chatId: input.chatId,
    turnId: input.turnId,
    seq,
    role: input.role,
    visibility: input.visibility,
    status: input.status,
    blocks: input.blocks,
    createdAt,
    completedAt,
  };
}

export function insertBlock(db: Database, messageId: string, position: number, block: MessageBlock): void {
  db.run("INSERT INTO message_blocks (message_id, position, type, data) VALUES (?, ?, ?, ?)", [
    messageId,
    position,
    block.type,
    encodeBlock(block),
  ]);
}

export function updateBlock(db: Database, messageId: string, position: number, block: MessageBlock): void {
  db.run("UPDATE message_blocks SET type = ?, data = ? WHERE message_id = ? AND position = ?", [
    block.type,
    encodeBlock(block),
    messageId,
    position,
  ]);
}

export function nextBlockPosition(db: Database, messageId: string): number {
  const row = db
    .query<{ position: number | null }, [string]>("SELECT MAX(position) AS position FROM message_blocks WHERE message_id = ?")
    .get(messageId);
  return (row?.position ?? -1) + 1;
}

export function setMessageStatus(db: Database, id: string, status: MessageStatus, completedAt: string | null): void {
  db.run("UPDATE messages SET status = ?, completed_at = ? WHERE id = ?", [status, completedAt, id]);
}

/** The visible user message that started a turn, if any. */
export function getTurnUserMessage(db: Database, turnId: string): Message | null {
  const row = db
    .query<MessageRow, [string]>(
      `SELECT ${COLUMNS} FROM messages
       WHERE turn_id = ? AND role = 'user' AND visibility = 'visible'
       ORDER BY seq ASC LIMIT 1`,
    )
    .get(turnId);
  if (row === null) return null;
  return toMessage(row, loadBlocks(db, row.id));
}

export function getMessage(db: Database, id: string): Message | null {
  const row = db.query<MessageRow, [string]>(`SELECT ${COLUMNS} FROM messages WHERE id = ?`).get(id);
  if (row === null) return null;
  return toMessage(row, loadBlocks(db, row.id));
}

export interface MessagePage {
  readonly messages: Message[];
  readonly nextBefore: number | null;
}

/**
 * One page of visible messages, ascending seq. Without `before` the newest page;
 * `before` is an exclusive seq. nextBefore is the seq to pass for the next older
 * page, or null when the page is the oldest one.
 */
export function listMessagePage(
  db: Database,
  chatId: string,
  options: { limit: number; before: number | null },
): MessagePage {
  const fetchLimit = options.limit + 1;
  const rows =
    options.before === null
      ? db
          .query<MessageRow, [string, number]>(
            `SELECT ${COLUMNS} FROM messages WHERE chat_id = ? AND visibility = 'visible' ORDER BY seq DESC LIMIT ?`,
          )
          .all(chatId, fetchLimit)
      : db
          .query<MessageRow, [string, number, number]>(
            `SELECT ${COLUMNS} FROM messages WHERE chat_id = ? AND visibility = 'visible' AND seq < ? ORDER BY seq DESC LIMIT ?`,
          )
          .all(chatId, options.before, fetchLimit);
  const hasMore = rows.length > options.limit;
  const page = hasMore ? rows.slice(0, options.limit) : rows;
  page.reverse();
  const first = page[0];
  return {
    messages: withBlocks(db, page),
    nextBefore: hasMore && first !== undefined ? first.seq : null,
  };
}

/** The last `limit` visible messages of a chat, ascending seq. Used to build provider history. */
export function listRecentVisibleMessages(db: Database, chatId: string, limit: number): Message[] {
  const rows = db
    .query<MessageRow, [string, number]>(
      `SELECT ${COLUMNS} FROM messages WHERE chat_id = ? AND visibility = 'visible' ORDER BY seq DESC LIMIT ?`,
    )
    .all(chatId, limit);
  rows.reverse();
  return withBlocks(db, rows);
}
