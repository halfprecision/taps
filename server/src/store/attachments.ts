import type { Database } from "bun:sqlite";
import type { Attachment } from "../domain/attachments.ts";
import { newId, nowIso } from "../domain/types.ts";

interface AttachmentRow {
  readonly id: string;
  readonly chat_id: string | null;
  readonly message_id: string | null;
  readonly filename: string;
  readonly mime_type: string;
  readonly size_bytes: number;
  readonly sha256: string;
  readonly storage_path: string;
  readonly created_at: string;
}

const COLUMNS =
  "id, chat_id, message_id, filename, mime_type, size_bytes, sha256, storage_path, created_at";

function toAttachment(row: AttachmentRow): Attachment {
  return {
    id: row.id,
    chatId: row.chat_id,
    messageId: row.message_id,
    filename: row.filename,
    mimeType: row.mime_type,
    sizeBytes: row.size_bytes,
    sha256: row.sha256,
    storagePath: row.storage_path,
    createdAt: row.created_at,
  };
}

export interface NewAttachment {
  readonly chatId: string | null;
  readonly messageId: string | null;
  readonly filename: string;
  readonly mimeType: string;
  readonly sizeBytes: number;
  readonly sha256: string;
  readonly storagePath: string;
}

export function insertAttachment(db: Database, input: NewAttachment): Attachment {
  const attachment: Attachment = {
    id: newId(),
    chatId: input.chatId,
    messageId: input.messageId,
    filename: input.filename,
    mimeType: input.mimeType,
    sizeBytes: input.sizeBytes,
    sha256: input.sha256,
    storagePath: input.storagePath,
    createdAt: nowIso(),
  };
  db.run(
    "INSERT INTO attachments (id, chat_id, message_id, filename, mime_type, size_bytes, sha256, storage_path, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
    [
      attachment.id,
      attachment.chatId,
      attachment.messageId,
      attachment.filename,
      attachment.mimeType,
      attachment.sizeBytes,
      attachment.sha256,
      attachment.storagePath,
      attachment.createdAt,
    ],
  );
  return attachment;
}

export function getAttachment(db: Database, id: string): Attachment | null {
  const row = db.query<AttachmentRow, [string]>(`SELECT ${COLUMNS} FROM attachments WHERE id = ?`).get(id);
  return row === null ? null : toAttachment(row);
}

/** Loads several attachments with one query, keyed by id. */
export function getAttachments(db: Database, ids: readonly string[]): Map<string, Attachment> {
  const map = new Map<string, Attachment>();
  if (ids.length === 0) return map;
  const placeholders = ids.map(() => "?").join(", ");
  const rows = db
    .query<AttachmentRow, string[]>(`SELECT ${COLUMNS} FROM attachments WHERE id IN (${placeholders})`)
    .all(...ids);
  for (const row of rows) map.set(row.id, toAttachment(row));
  return map;
}

/** Links unlinked attachments to one chat and message; fails unless every id changed. */
export function linkAttachments(
  db: Database,
  ids: readonly string[],
  chatId: string,
  messageId: string,
): void {
  if (ids.length === 0) return;
  const placeholders = ids.map(() => "?").join(", ");
  const result = db.run(
    `UPDATE attachments SET chat_id = ?, message_id = ? WHERE id IN (${placeholders}) AND message_id IS NULL`,
    [chatId, messageId, ...ids],
  );
  if (result.changes !== ids.length) {
    throw new Error("An attachment could not be linked.");
  }
}

export function deleteAttachment(db: Database, id: string): boolean {
  const result = db.run("DELETE FROM attachments WHERE id = ?", [id]);
  return result.changes > 0;
}
