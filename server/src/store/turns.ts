import type { Database } from "bun:sqlite";
import type { Turn, TurnStatus } from "../domain/types.ts";
import { newId, nowIso } from "../domain/types.ts";

interface TurnRow {
  readonly id: string;
  readonly chat_id: string;
  readonly status: TurnStatus;
  readonly provider: string;
  readonly model: string;
  readonly error_code: string | null;
  readonly error_message: string | null;
  readonly started_at: string;
  readonly finished_at: string | null;
}

const COLUMNS = "id, chat_id, status, provider, model, error_code, error_message, started_at, finished_at";

function toTurn(row: TurnRow): Turn {
  return {
    id: row.id,
    chatId: row.chat_id,
    status: row.status,
    provider: row.provider,
    model: row.model,
    errorCode: row.error_code,
    errorMessage: row.error_message,
    startedAt: row.started_at,
    finishedAt: row.finished_at,
  };
}

/** Creates a turn in the running state. Callers wrap this in a transaction when needed. */
export function insertTurn(db: Database, input: { chatId: string; provider: string; model: string }): Turn {
  const turn: Turn = {
    id: newId(),
    chatId: input.chatId,
    status: "running",
    provider: input.provider,
    model: input.model,
    errorCode: null,
    errorMessage: null,
    startedAt: nowIso(),
    finishedAt: null,
  };
  db.run(
    "INSERT INTO turns (id, chat_id, status, provider, model, error_code, error_message, started_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
    [turn.id, turn.chatId, turn.status, turn.provider, turn.model, turn.errorCode, turn.errorMessage, turn.startedAt, turn.finishedAt],
  );
  return turn;
}

export function getTurn(db: Database, id: string): Turn | null {
  const row = db.query<TurnRow, [string]>(`SELECT ${COLUMNS} FROM turns WHERE id = ?`).get(id);
  return row === null ? null : toTurn(row);
}

/** The most recently started turn of a chat, or null when it has none. */
export function latestTurn(db: Database, chatId: string): Turn | null {
  const row = db
    .query<TurnRow, [string]>(`SELECT ${COLUMNS} FROM turns WHERE chat_id = ? ORDER BY started_at DESC, rowid DESC LIMIT 1`)
    .get(chatId);
  return row === null ? null : toTurn(row);
}

export function findRunningTurn(db: Database, chatId: string): Turn | null {
  const row = db
    .query<TurnRow, [string]>(`SELECT ${COLUMNS} FROM turns WHERE chat_id = ? AND status = 'running'`)
    .get(chatId);
  return row === null ? null : toTurn(row);
}

export function getTurns(db: Database, ids: readonly string[]): Map<string, Turn> {
  const map = new Map<string, Turn>();
  if (ids.length === 0) return map;
  const placeholders = ids.map(() => "?").join(", ");
  const rows = db
    .query<TurnRow, string[]>(`SELECT ${COLUMNS} FROM turns WHERE id IN (${placeholders})`)
    .all(...ids);
  for (const row of rows) {
    map.set(row.id, toTurn(row));
  }
  return map;
}

/** Moves a turn to a terminal state and stamps finished_at. Returns the updated turn. */
export function finishTurn(
  db: Database,
  id: string,
  status: "completed" | "failed" | "aborted",
  errorCode: string | null,
  errorMessage: string | null,
): Turn | null {
  const finishedAt = nowIso();
  db.run("UPDATE turns SET status = ?, error_code = ?, error_message = ?, finished_at = ? WHERE id = ?", [
    status,
    errorCode,
    errorMessage,
    finishedAt,
    id,
  ]);
  return getTurn(db, id);
}
