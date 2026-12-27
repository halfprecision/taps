import type { ParseResult } from "./memory.ts";
import { nextCronRunAfter, parseCronExpression } from "../routines/schedule.ts";

export const MAX_ROUTINE_TITLE_LENGTH = 200;
export const MAX_ROUTINE_PROMPT_LENGTH = 32_000;
export const MIN_ROUTINE_INTERVAL_MINUTES = 15;
export const MAX_ROUTINE_INTERVAL_MINUTES = 43_200;
export const MAX_ROUTINE_CRON_LENGTH = 100;
export const MAX_ROUTINE_TIMEZONE_LENGTH = 100;
export const MAX_ROUTINES_PER_BOT = 100;

export type RoutineSchedule =
  | { readonly type: "cron"; readonly expression: string }
  | { readonly type: "interval"; readonly everyMinutes: number };

export type RoutineRunTrigger = "scheduled" | "manual";
export type RoutineRunStatus =
  | "queued"
  | "running"
  | "waiting_approval"
  | "completed"
  | "failed"
  | "canceled"
  | "skipped";
export type RoutineSkipReason = "still_running" | "server_offline";

export interface RoutineRun {
  readonly id: string;
  readonly routineId: string;
  readonly taskId: string | null;
  readonly trigger: RoutineRunTrigger;
  readonly status: RoutineRunStatus;
  readonly scheduledFor: string | null;
  readonly skipReason: RoutineSkipReason | null;
  readonly summary: string | null;
  readonly errorMessage: string | null;
  readonly startedAt: string;
  readonly completedAt: string | null;
}

export interface Routine {
  readonly id: string;
  readonly botId: string;
  readonly title: string;
  readonly prompt: string;
  readonly schedule: RoutineSchedule;
  readonly timeZone: string;
  readonly enabled: boolean;
  readonly nextRunAt: string | null;
  readonly lastRun: RoutineRun | null;
  readonly createdAt: string;
  readonly updatedAt: string;
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  if (typeof value !== "object" || value === null || Array.isArray(value)) return false;
  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

function parseTrimmedString(value: unknown, field: string, max: number): ParseResult<string> {
  if (typeof value !== "string") return { ok: false, reason: `Field "${field}" must be a string.` };
  const normalized = value.trim().toWellFormed();
  if (normalized.length === 0 || normalized.length > max) {
    return { ok: false, reason: `Field "${field}" must be 1 to ${max} characters after trimming.` };
  }
  return { ok: true, value: normalized };
}

export function parseRoutineTitle(value: unknown): ParseResult<string> {
  return parseTrimmedString(value, "title", MAX_ROUTINE_TITLE_LENGTH);
}

export function parseRoutinePrompt(value: unknown): ParseResult<string> {
  return parseTrimmedString(value, "prompt", MAX_ROUTINE_PROMPT_LENGTH);
}

export function parseTimeZone(value: unknown): ParseResult<string> {
  if (typeof value !== "string") return { ok: false, reason: 'Field "timeZone" must be a string.' };
  const normalized = value.trim().toWellFormed();
  if (normalized.length === 0 || normalized.length > MAX_ROUTINE_TIMEZONE_LENGTH) {
    return {
      ok: false,
      reason: `Field "timeZone" must be 1 to ${MAX_ROUTINE_TIMEZONE_LENGTH} characters after trimming.`,
    };
  }
  if (/\s/.test(normalized)) {
    return { ok: false, reason: 'Field "timeZone" must not contain whitespace.' };
  }
  if (normalized.startsWith("+") || normalized.startsWith("-")) {
    return { ok: false, reason: 'Field "timeZone" must be a named time zone.' };
  }
  try {
    new Intl.DateTimeFormat("en-US", { timeZone: normalized });
  } catch {
    return { ok: false, reason: 'Field "timeZone" must be a valid time zone.' };
  }
  return { ok: true, value: normalized };
}

export function parseRoutineSchedule(value: unknown, timeZone: string): ParseResult<RoutineSchedule> {
  if (!isPlainObject(value)) {
    return { ok: false, reason: 'Field "schedule" must be an object.' };
  }
  const type = value["type"];
  if (type !== "cron" && type !== "interval") {
    return { ok: false, reason: 'Field "schedule.type" must be "cron" or "interval".' };
  }
  const allowed = type === "cron" ? ["type", "expression"] : ["type", "everyMinutes"];
  for (const key of Object.keys(value)) {
    if (!allowed.includes(key)) {
      return { ok: false, reason: `Unknown field "${key}" in "schedule".` };
    }
  }
  if (type === "interval") {
    const everyMinutes = value["everyMinutes"];
    if (typeof everyMinutes !== "number" || !Number.isSafeInteger(everyMinutes)) {
      return { ok: false, reason: 'Field "schedule.everyMinutes" must be a whole number.' };
    }
    if (everyMinutes < MIN_ROUTINE_INTERVAL_MINUTES || everyMinutes > MAX_ROUTINE_INTERVAL_MINUTES) {
      return {
        ok: false,
        reason: `Field "schedule.everyMinutes" must be between ${MIN_ROUTINE_INTERVAL_MINUTES} and ${MAX_ROUTINE_INTERVAL_MINUTES}.`,
      };
    }
    return { ok: true, value: { type: "interval", everyMinutes } };
  }
  const rawExpression = value["expression"];
  if (typeof rawExpression !== "string") {
    return { ok: false, reason: 'Field "schedule.expression" must be a string.' };
  }
  const expression = rawExpression.trim().replace(/\s+/g, " ");
  if (expression.length === 0 || expression.length > MAX_ROUTINE_CRON_LENGTH) {
    return {
      ok: false,
      reason: `Field "schedule.expression" must be 1 to ${MAX_ROUTINE_CRON_LENGTH} characters after trimming.`,
    };
  }
  const parsed = parseCronExpression(expression);
  if (!parsed.ok) return parsed;
  if (nextCronRunAfter(parsed.value, timeZone, Date.now()) === null) {
    return { ok: false, reason: "Schedule does not match any upcoming date." };
  }
  return { ok: true, value: { type: "cron", expression: parsed.value.expression } };
}
