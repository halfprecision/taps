import type { Database } from "bun:sqlite";
import { nowIso } from "../domain/types.ts";

export interface MemorySettingsRow {
  readonly scopeKey: string;
  readonly botId: string | null;
  readonly learningPaused: boolean | null;
  readonly allowSensitive: boolean | null;
  readonly memoryProvider: string | null;
  readonly memoryModel: string | null;
  readonly learningWatermark: string | null;
  readonly generation: number;
  readonly forgetGeneration: number;
  readonly updatedAt: string;
}

export interface MemorySettingsView {
  readonly scopeKey: string;
  readonly botId: string | null;
  readonly learningPaused: boolean;
  readonly allowSensitive: boolean;
  readonly memoryProvider: string | null;
  readonly memoryModel: string | null;
  readonly learningWatermark: string | null;
  readonly generation: number;
  readonly forgetGeneration: number;
  readonly updatedAt: string | null;
}

interface SettingsRow {
  readonly scope_key: string;
  readonly bot_id: string | null;
  readonly learning_paused: number | null;
  readonly allow_sensitive: number | null;
  readonly memory_provider: string | null;
  readonly memory_model: string | null;
  readonly learning_watermark: string | null;
  readonly generation: number;
  readonly forget_generation: number;
  readonly updated_at: string;
}

const COLUMNS =
  "scope_key, bot_id, learning_paused, allow_sensitive, memory_provider, memory_model, learning_watermark, generation, forget_generation, updated_at";

function toRow(row: SettingsRow): MemorySettingsRow {
  return {
    scopeKey: row.scope_key,
    botId: row.bot_id,
    learningPaused: row.learning_paused === null ? null : row.learning_paused === 1,
    allowSensitive: row.allow_sensitive === null ? null : row.allow_sensitive === 1,
    memoryProvider: row.memory_provider,
    memoryModel: row.memory_model,
    learningWatermark: row.learning_watermark,
    generation: row.generation,
    forgetGeneration: row.forget_generation,
    updatedAt: row.updated_at,
  };
}

export function getStoredMemorySettings(db: Database, botId: string | null): MemorySettingsRow | null {
  const scopeKey = botId ?? "global";
  const row = db
    .query<SettingsRow, [string]>(`SELECT ${COLUMNS} FROM memory_settings WHERE scope_key = ?`)
    .get(scopeKey);
  return row === null ? null : toRow(row);
}

export interface EffectiveMemorySettings {
  readonly botId: string | null;
  readonly learningPaused: boolean;
  readonly allowSensitive: boolean;
  readonly memoryProvider: string | null;
  readonly memoryModel: string | null;
  readonly effectiveWatermark: string | null;
  readonly learningWatermark: string | null;
  readonly globalGeneration: number;
  readonly botGeneration: number;
  readonly globalForgetGeneration: number;
  readonly botForgetGeneration: number;
  readonly effective: {
    readonly botId: string | null;
    readonly learningPaused: boolean;
    readonly allowSensitive: boolean;
    readonly memoryProvider: string | null;
    readonly memoryModel: string | null;
    readonly effectiveWatermark: string | null;
    readonly learningWatermark: string | null;
    readonly globalForgetGeneration: number;
    readonly botForgetGeneration: number;
  };
}

function laterTimestamp(a: string | null, b: string | null): string | null {
  if (a === null) return b;
  if (b === null) return a;
  const aTime = Date.parse(a);
  const bTime = Date.parse(b);
  if (Number.isFinite(aTime) && Number.isFinite(bTime)) return aTime >= bTime ? a : b;
  return a >= b ? a : b;
}

export function getEffectiveMemorySettings(db: Database, botId: string | null): EffectiveMemorySettings {
  const globalRow = getStoredMemorySettings(db, null);
  const botRow = botId === null ? null : getStoredMemorySettings(db, botId);
  const effectiveWatermark = laterTimestamp(globalRow?.learningWatermark ?? null, botRow?.learningWatermark ?? null);
  const effective = {
    botId,
    learningPaused: (globalRow?.learningPaused === true) || (botRow?.learningPaused === true),
    allowSensitive:
      botRow?.allowSensitive !== null && botRow?.allowSensitive !== undefined
        ? botRow.allowSensitive
        : (globalRow?.allowSensitive ?? false),
    memoryProvider: botRow?.memoryProvider ?? globalRow?.memoryProvider ?? null,
    memoryModel: botRow?.memoryModel ?? globalRow?.memoryModel ?? null,
    effectiveWatermark,
    learningWatermark: effectiveWatermark,
  };
  const globalForgetGeneration = globalRow?.forgetGeneration ?? 0;
  const botForgetGeneration = botRow?.forgetGeneration ?? 0;
  return {
    ...effective,
    globalGeneration: globalRow?.generation ?? 0,
    botGeneration: botRow?.generation ?? 0,
    globalForgetGeneration,
    botForgetGeneration,
    effective: {
      ...effective,
      globalForgetGeneration,
      botForgetGeneration,
    },
  };
}

export function getMemorySettingsView(db: Database, botId: string | null): MemorySettingsView {
  const effective = getEffectiveMemorySettings(db, botId);
  const own = getStoredMemorySettings(db, botId);
  const globalRow = botId === null ? null : getStoredMemorySettings(db, null);
  const scopeKey = botId ?? "global";
  const updatedAt = own?.updatedAt ?? globalRow?.updatedAt ?? null;
  return {
    scopeKey,
    botId,
    learningPaused: effective.learningPaused,
    allowSensitive: effective.allowSensitive,
    memoryProvider: effective.memoryProvider,
    memoryModel: effective.memoryModel,
    learningWatermark: effective.effectiveWatermark,
    generation: own?.generation ?? 0,
    forgetGeneration: own?.forgetGeneration ?? 0,
    updatedAt,
  };
}

export interface MemorySettingsPatch {
  readonly learningPaused?: boolean | null | undefined;
  readonly allowSensitive?: boolean | null | undefined;
  readonly memoryProvider?: string | null | undefined;
  readonly memoryModel?: string | null | undefined;
}

function normalizeNow(now?: string | (() => string | Date) | undefined): string {
  if (typeof now === "string") return now;
  if (typeof now === "function") {
    const value = now();
    return value instanceof Date ? value.toISOString() : value;
  }
  return nowIso();
}

export function updateMemorySettings(
  db: Database,
  botId: string | null,
  patch: MemorySettingsPatch,
  now?: string,
): MemorySettingsView {
  const scopeKey = botId ?? "global";
  const at = normalizeNow(now);
  const apply = db.transaction((): MemorySettingsView => {
    const existing = getStoredMemorySettings(db, botId);
    let generation = existing?.generation ?? 0;
    const previousPaused = existing?.learningPaused ?? null;
    const previousSensitive = existing?.allowSensitive ?? null;
    const nextPaused =
      patch.learningPaused !== undefined ? patch.learningPaused : previousPaused;
    const nextSensitive =
      patch.allowSensitive !== undefined ? patch.allowSensitive : previousSensitive;
    if (nextPaused !== previousPaused || nextSensitive !== previousSensitive) {
      generation += 1;
    }
    let watermark = existing?.learningWatermark ?? null;
    if (previousPaused === true && (nextPaused === false || nextPaused === null)) {
      watermark = at;
    }
    const nextProvider =
      patch.memoryProvider !== undefined ? patch.memoryProvider : (existing?.memoryProvider ?? null);
    const nextModel =
      patch.memoryModel !== undefined ? patch.memoryModel : (existing?.memoryModel ?? null);
    const toDbBool = (value: boolean | null): number | null => (value === null ? null : value ? 1 : 0);
    if (existing === null) {
      db.run(
        `INSERT INTO memory_settings
           (scope_key, bot_id, learning_paused, allow_sensitive, memory_provider, memory_model,
            learning_watermark, generation, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        [
          scopeKey,
          botId,
          toDbBool(nextPaused),
          toDbBool(nextSensitive),
          nextProvider,
          nextModel,
          watermark,
          generation,
          at,
        ],
      );
    } else {
      db.run(
        `UPDATE memory_settings
         SET learning_paused = ?, allow_sensitive = ?, memory_provider = ?, memory_model = ?,
             learning_watermark = ?, generation = ?, updated_at = ?
         WHERE scope_key = ?`,
        [
          toDbBool(nextPaused),
          toDbBool(nextSensitive),
          nextProvider,
          nextModel,
          watermark,
          generation,
          at,
          scopeKey,
        ],
      );
    }
    return getMemorySettingsView(db, botId);
  });
  return apply.immediate();
}

export function bumpMemoryForgetGeneration(
  db: Database,
  botId: string | null,
  now?: string,
): void {
  const scopeKey = botId ?? "global";
  const at = now ?? nowIso();
  db.run(
    `INSERT INTO memory_settings (scope_key, bot_id, forget_generation, updated_at)
     VALUES (?, ?, 1, ?)
     ON CONFLICT(scope_key) DO UPDATE SET
       forget_generation = memory_settings.forget_generation + 1,
       updated_at = excluded.updated_at`,
    [scopeKey, botId, at],
  );
}

export interface ProcessedMessageRow {
  readonly messageId: string;
  readonly botId: string;
  readonly chatId: string;
  readonly status: "processed" | "skipped" | "failed";
  readonly attempts: number;
  readonly processedAt: string;
}

interface ProcessedRow {
  readonly message_id: string;
  readonly bot_id: string;
  readonly chat_id: string;
  readonly status: "processed" | "skipped" | "failed";
  readonly attempts: number;
  readonly processed_at: string;
}

export function getProcessedMessage(db: Database, messageId: string): ProcessedMessageRow | null {
  const row = db
    .query<ProcessedRow, [string]>(
      `SELECT message_id, bot_id, chat_id, status, attempts, processed_at
       FROM memory_processed_messages WHERE message_id = ?`,
    )
    .get(messageId);
  if (row === null) return null;
  return {
    messageId: row.message_id,
    botId: row.bot_id,
    chatId: row.chat_id,
    status: row.status,
    attempts: row.attempts,
    processedAt: row.processed_at,
  };
}

export function markMessageProcessed(
  db: Database,
  input: {
    readonly messageId: string;
    readonly botId: string;
    readonly chatId: string;
    readonly status: "processed" | "skipped";
    readonly now?: string | undefined;
  },
): void {
  const at = input.now ?? nowIso();
  db.run(
    `INSERT INTO memory_processed_messages (message_id, bot_id, chat_id, status, attempts, processed_at)
     VALUES (?, ?, ?, ?, 1, ?)
     ON CONFLICT(message_id) DO UPDATE SET
       bot_id = excluded.bot_id,
       chat_id = excluded.chat_id,
       status = excluded.status,
       processed_at = excluded.processed_at`,
    [input.messageId, input.botId, input.chatId, input.status, at],
  );
}

export function markMessageFailed(
  db: Database,
  input: {
    readonly messageId: string;
    readonly botId: string;
    readonly chatId: string;
    readonly now?: string | undefined;
  },
): void {
  const at = input.now ?? nowIso();
  db.run(
    `INSERT INTO memory_processed_messages (message_id, bot_id, chat_id, status, attempts, processed_at)
     VALUES (?, ?, ?, 'failed', 1, ?)
     ON CONFLICT(message_id) DO UPDATE SET
       bot_id = excluded.bot_id,
       chat_id = excluded.chat_id,
       status = 'failed',
       attempts = attempts + 1,
       processed_at = excluded.processed_at`,
    [input.messageId, input.botId, input.chatId, at],
  );
}

export interface SweepCandidateMessage {
  readonly id: string;
  readonly chatId: string;
  readonly botId: string;
  readonly createdAt: string;
}

export function listSweepCandidateMessages(db: Database, limit: number): SweepCandidateMessage[] {
  return db
    .query<SweepCandidateMessage, [number]>(
      `SELECT m.id AS id, m.chat_id AS chatId, c.bot_id AS botId, m.created_at AS createdAt
       FROM messages m
       JOIN turns t ON t.id = m.turn_id
       JOIN chats c ON c.id = m.chat_id
       WHERE m.role = 'user'
         AND m.visibility = 'visible'
         AND m.status = 'complete'
         AND t.status = 'completed'
         AND NOT EXISTS (
           SELECT 1 FROM memory_processed_messages pm
           WHERE pm.message_id = m.id
             AND (pm.status IN ('processed', 'skipped') OR pm.attempts >= 3)
         )
       ORDER BY m.created_at ASC, m.id ASC
       LIMIT ?`,
    )
    .all(limit);
}
