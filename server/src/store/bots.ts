import type { Database } from "bun:sqlite";
import type { Bot } from "../domain/types.ts";
import { newId, nowIso } from "../domain/types.ts";

export interface BotInput {
  readonly name: string;
  readonly instructions: string;
  readonly provider: string;
  readonly model: string;
}

export interface BotPatch {
  readonly name?: string;
  readonly instructions?: string;
  readonly provider?: string;
  readonly model?: string;
}

interface BotRow {
  readonly id: string;
  readonly name: string;
  readonly instructions: string;
  readonly provider: string;
  readonly model: string;
  readonly created_at: string;
  readonly updated_at: string;
}

const COLUMNS = "id, name, instructions, provider, model, created_at, updated_at";

function toBot(row: BotRow): Bot {
  return {
    id: row.id,
    name: row.name,
    instructions: row.instructions,
    provider: row.provider,
    model: row.model,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

export function insertBot(db: Database, input: BotInput): Bot {
  const now = nowIso();
  const bot: Bot = {
    id: newId(),
    name: input.name,
    instructions: input.instructions,
    provider: input.provider,
    model: input.model,
    createdAt: now,
    updatedAt: now,
  };
  db.run("INSERT INTO bots (id, name, instructions, provider, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)", [
    bot.id,
    bot.name,
    bot.instructions,
    bot.provider,
    bot.model,
    bot.createdAt,
    bot.updatedAt,
  ]);
  return bot;
}

export function getBot(db: Database, id: string): Bot | null {
  const row = db.query<BotRow, [string]>(`SELECT ${COLUMNS} FROM bots WHERE id = ?`).get(id);
  return row === null ? null : toBot(row);
}

/** Oldest first. */
export function listBots(db: Database): Bot[] {
  return db
    .query<BotRow, []>(`SELECT ${COLUMNS} FROM bots ORDER BY created_at ASC, rowid ASC`)
    .all()
    .map((row) => toBot(row));
}

export function updateBot(db: Database, id: string, patch: BotPatch): Bot | null {
  const existing = getBot(db, id);
  if (existing === null) return null;
  const next = {
    name: patch.name ?? existing.name,
    instructions: patch.instructions ?? existing.instructions,
    provider: patch.provider ?? existing.provider,
    model: patch.model ?? existing.model,
  };
  const updatedAt = nowIso();
  db.run("UPDATE bots SET name = ?, instructions = ?, provider = ?, model = ?, updated_at = ? WHERE id = ?", [
    next.name,
    next.instructions,
    next.provider,
    next.model,
    updatedAt,
    id,
  ]);
  return { ...existing, ...next, updatedAt };
}
