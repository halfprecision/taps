import type { Database } from "bun:sqlite";
import type {
  Routine,
  RoutineRun,
  RoutineRunStatus,
  RoutineRunTrigger,
  RoutineSchedule,
  RoutineSkipReason,
} from "../domain/routines.ts";
import { newId, nowIso } from "../domain/types.ts";

interface RoutineRow {
  readonly id: string;
  readonly bot_id: string;
  readonly title: string;
  readonly prompt: string;
  readonly schedule_type: "cron" | "interval";
  readonly cron_expression: string | null;
  readonly interval_minutes: number | null;
  readonly time_zone: string;
  readonly enabled: number;
  readonly next_run_at: string | null;
  readonly created_at: string;
  readonly updated_at: string;
}

interface RoutineRunRow {
  readonly id: string;
  readonly routine_id: string;
  readonly task_id: string | null;
  readonly trigger: RoutineRunTrigger;
  readonly status: RoutineRunStatus;
  readonly scheduled_for: string | null;
  readonly skip_reason: RoutineSkipReason | null;
  readonly summary: string | null;
  readonly error_message: string | null;
  readonly started_at: string;
  readonly completed_at: string | null;
}

const ROUTINE_COLUMNS =
  "id, bot_id, title, prompt, schedule_type, cron_expression, interval_minutes, time_zone, enabled, next_run_at, created_at, updated_at";
const ROUTINE_RUN_COLUMNS =
  "id, routine_id, task_id, trigger, status, scheduled_for, skip_reason, summary, error_message, started_at, completed_at";

export interface InsertRoutineInput {
  readonly botId: string;
  readonly title: string;
  readonly prompt: string;
  readonly schedule: RoutineSchedule;
  readonly timeZone: string;
  readonly enabled?: boolean | undefined;
  readonly nextRunAt?: string | null | undefined;
}

export interface UpdateRoutinePatch {
  readonly title?: string | undefined;
  readonly prompt?: string | undefined;
  readonly schedule?: RoutineSchedule | undefined;
  readonly timeZone?: string | undefined;
  readonly enabled?: boolean | undefined;
  readonly nextRunAt?: string | null | undefined;
}

export interface InsertRoutineRunInput {
  readonly routineId: string;
  readonly taskId?: string | null | undefined;
  readonly trigger: RoutineRunTrigger;
  readonly status: RoutineRunStatus;
  readonly scheduledFor?: string | null | undefined;
  readonly skipReason?: RoutineSkipReason | null | undefined;
  readonly summary?: string | null | undefined;
  readonly errorMessage?: string | null | undefined;
  readonly startedAt: string;
  readonly completedAt?: string | null | undefined;
}

function scheduleFromRow(row: RoutineRow): RoutineSchedule {
  if (row.schedule_type === "cron") {
    return { type: "cron", expression: row.cron_expression ?? "" };
  }
  return { type: "interval", everyMinutes: row.interval_minutes ?? 15 };
}

function toRoutineRun(row: RoutineRunRow): RoutineRun {
  return {
    id: row.id,
    routineId: row.routine_id,
    taskId: row.task_id,
    trigger: row.trigger,
    status: row.status,
    scheduledFor: row.scheduled_for,
    skipReason: row.skip_reason,
    summary: row.summary,
    errorMessage: row.error_message,
    startedAt: row.started_at,
    completedAt: row.completed_at,
  };
}

function latestRunFor(db: Database, routineId: string): RoutineRun | null {
  const row = db
    .query<RoutineRunRow, [string]>(
      `SELECT ${ROUTINE_RUN_COLUMNS} FROM routine_runs
       WHERE routine_id = ?
       ORDER BY started_at DESC, rowid DESC
       LIMIT 1`,
    )
    .get(routineId);
  return row === null ? null : toRoutineRun(row);
}

function toRoutine(db: Database, row: RoutineRow): Routine {
  return {
    id: row.id,
    botId: row.bot_id,
    title: row.title,
    prompt: row.prompt,
    schedule: scheduleFromRow(row),
    timeZone: row.time_zone,
    enabled: row.enabled === 1,
    nextRunAt: row.next_run_at,
    lastRun: latestRunFor(db, row.id),
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

export function insertRoutine(db: Database, input: InsertRoutineInput): Routine {
  return db.transaction(() => {
    const now = nowIso();
    const id = newId();
    const enabled = input.enabled ?? true;
    const scheduleType = input.schedule.type;
    const cronExpression = input.schedule.type === "cron" ? input.schedule.expression : null;
    const intervalMinutes = input.schedule.type === "interval" ? input.schedule.everyMinutes : null;
    db.run(
      `INSERT INTO routines
         (id, bot_id, title, prompt, schedule_type, cron_expression, interval_minutes, time_zone, enabled, next_run_at, created_at, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        id,
        input.botId,
        input.title,
        input.prompt,
        scheduleType,
        cronExpression,
        intervalMinutes,
        input.timeZone,
        enabled ? 1 : 0,
        input.nextRunAt ?? null,
        now,
        now,
      ],
    );
    const routine = getRoutine(db, id);
    if (routine === null) throw new Error("routine disappeared while inserting it");
    return routine;
  })();
}

export function getRoutine(db: Database, id: string): Routine | null {
  const row = db.query<RoutineRow, [string]>(`SELECT ${ROUTINE_COLUMNS} FROM routines WHERE id = ?`).get(id);
  return row === null ? null : toRoutine(db, row);
}

export function listRoutines(
  db: Database,
  options: { botId?: string | undefined; limit?: number | undefined },
): Routine[] {
  const clauses: string[] = [];
  const params: (string | number)[] = [];
  if (options.botId !== undefined) {
    clauses.push("bot_id = ?");
    params.push(options.botId);
  }
  const where = clauses.length === 0 ? "" : `WHERE ${clauses.join(" AND ")}`;
  params.push(options.limit ?? 50);
  return db
    .query<RoutineRow, (string | number)[]>(
      `SELECT ${ROUTINE_COLUMNS} FROM routines ${where}
       ORDER BY enabled DESC,
         CASE WHEN next_run_at IS NULL THEN 1 ELSE 0 END ASC,
         next_run_at ASC,
         created_at DESC,
         rowid DESC
       LIMIT ?`,
    )
    .all(...params)
    .map((row) => toRoutine(db, row));
}

export function countRoutinesForBot(db: Database, botId: string): number {
  const row = db
    .query<{ n: number }, [string]>("SELECT COUNT(*) AS n FROM routines WHERE bot_id = ?")
    .get(botId);
  return row?.n ?? 0;
}

export function updateRoutine(db: Database, id: string, patch: UpdateRoutinePatch): Routine | null {
  return db.transaction(() => {
    const row = db.query<RoutineRow, [string]>(`SELECT ${ROUTINE_COLUMNS} FROM routines WHERE id = ?`).get(id);
    if (row === null) return null;
    const schedule = patch.schedule;
    const scheduleType = schedule?.type ?? row.schedule_type;
    const cronExpression =
      schedule === undefined ? row.cron_expression : schedule.type === "cron" ? schedule.expression : null;
    const intervalMinutes =
      schedule === undefined ? row.interval_minutes : schedule.type === "interval" ? schedule.everyMinutes : null;
    const title = patch.title ?? row.title;
    const prompt = patch.prompt ?? row.prompt;
    const timeZone = patch.timeZone ?? row.time_zone;
    const enabled = patch.enabled === undefined ? row.enabled === 1 : patch.enabled;
    const nextRunAt = patch.nextRunAt === undefined ? row.next_run_at : patch.nextRunAt;
    const now = nowIso();
    db.run(
      `UPDATE routines
       SET title = ?, prompt = ?, schedule_type = ?, cron_expression = ?, interval_minutes = ?,
           time_zone = ?, enabled = ?, next_run_at = ?, updated_at = ?
       WHERE id = ?`,
      [
        title,
        prompt,
        scheduleType,
        cronExpression,
        intervalMinutes,
        timeZone,
        enabled ? 1 : 0,
        nextRunAt,
        now,
        id,
      ],
    );
    return getRoutine(db, id);
  })();
}

export function deleteRoutine(db: Database, id: string): boolean {
  const result = db.run("DELETE FROM routines WHERE id = ?", [id]);
  return result.changes > 0;
}

export function listDueRoutines(db: Database, nowIsoValue: string): Routine[] {
  return db
    .query<RoutineRow, [string]>(
      `SELECT ${ROUTINE_COLUMNS} FROM routines
       WHERE enabled = 1 AND next_run_at IS NOT NULL AND next_run_at <= ?
       ORDER BY next_run_at ASC, created_at ASC, rowid ASC`,
    )
    .all(nowIsoValue)
    .map((row) => toRoutine(db, row));
}

export function insertRoutineRun(db: Database, input: InsertRoutineRunInput): RoutineRun | null {
  const id = newId();
  const taskId = input.taskId ?? null;
  const scheduledFor = input.scheduledFor ?? null;
  const skipReason = input.skipReason ?? null;
  const summary = input.summary ?? null;
  const errorMessage = input.errorMessage ?? null;
  const completedAt = input.completedAt ?? null;
  const result = db.run(
    `INSERT INTO routine_runs
       (id, routine_id, task_id, trigger, status, scheduled_for, skip_reason, summary, error_message, started_at, completed_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT DO NOTHING`,
    [
      id,
      input.routineId,
      taskId,
      input.trigger,
      input.status,
      scheduledFor,
      skipReason,
      summary,
      errorMessage,
      input.startedAt,
      completedAt,
    ],
  );
  if (result.changes === 0) return null;
  return {
    id,
    routineId: input.routineId,
    taskId,
    trigger: input.trigger,
    status: input.status,
    scheduledFor,
    skipReason,
    summary,
    errorMessage,
    startedAt: input.startedAt,
    completedAt,
  };
}

export function listRoutineRuns(db: Database, routineId: string, limit = 50): RoutineRun[] {
  return db
    .query<RoutineRunRow, [string, number]>(
      `SELECT ${ROUTINE_RUN_COLUMNS} FROM routine_runs
       WHERE routine_id = ?
       ORDER BY started_at DESC, rowid DESC
       LIMIT ?`,
    )
    .all(routineId, limit)
    .map((row) => toRoutineRun(row));
}
