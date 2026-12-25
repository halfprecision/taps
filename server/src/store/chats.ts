import type { Database } from "bun:sqlite";
import type { Chat } from "../domain/types.ts";
import { newId, nowIso } from "../domain/types.ts";

interface ChatRow {
  readonly id: string;
  readonly bot_id: string;
  readonly title: string;
  readonly created_at: string;
  readonly updated_at: string;
}

const COLUMNS = "id, bot_id, title, created_at, updated_at";

function toChat(row: ChatRow): Chat {
  return {
    id: row.id,
    botId: row.bot_id,
    title: row.title,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

export function insertChat(db: Database, input: { botId: string; title: string }): Chat {
  const now = nowIso();
  const chat: Chat = { id: newId(), botId: input.botId, title: input.title, createdAt: now, updatedAt: now };
  db.run("INSERT INTO chats (id, bot_id, title, created_at, updated_at) VALUES (?, ?, ?, ?, ?)", [
    chat.id,
    chat.botId,
    chat.title,
    chat.createdAt,
    chat.updatedAt,
  ]);
  return chat;
}

export function getChat(db: Database, id: string): Chat | null {
  const row = db.query<ChatRow, [string]>(`SELECT ${COLUMNS} FROM chats WHERE id = ?`).get(id);
  return row === null ? null : toChat(row);
}

/** Most recently active first, optionally filtered to one bot. */
export function listChats(db: Database, botId?: string): Chat[] {
  const rows =
    botId === undefined
      ? db.query<ChatRow, []>(`SELECT ${COLUMNS} FROM chats ORDER BY updated_at DESC, rowid DESC`).all()
      : db
          .query<ChatRow, [string]>(`SELECT ${COLUMNS} FROM chats WHERE bot_id = ? ORDER BY updated_at DESC, rowid DESC`)
          .all(botId);
  return rows.map((row) => toChat(row));
}

/** Leaves updated_at alone: it means last activity and orders the chat list. */
export function updateChatTitle(db: Database, id: string, title: string): Chat | null {
  const existing = getChat(db, id);
  if (existing === null) return null;
  db.run("UPDATE chats SET title = ? WHERE id = ?", [title, id]);
  return { ...existing, title };
}

export function touchChat(db: Database, id: string, at: string): void {
  db.run("UPDATE chats SET updated_at = ? WHERE id = ?", [at, id]);
}
