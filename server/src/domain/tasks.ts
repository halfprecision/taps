import type { ParseResult } from "./memory.ts";

export const TASK_STATUSES = [
  "queued",
  "running",
  "waiting_approval",
  "completed",
  "failed",
  "canceled",
] as const;

export type TaskStatus = (typeof TASK_STATUSES)[number];
export type TaskEventType = "created" | "started" | "progress" | "completed" | "failed" | "canceled";

export const MAX_TASK_TITLE_LENGTH = 200;
export const MAX_TASK_PROMPT_LENGTH = 32_000;
export const MAX_TASK_RESULT_LENGTH = 50_000;
export const MAX_TASK_SUMMARY_LENGTH = 500;

export interface TaskErrorInfo {
  readonly code: string;
  readonly message: string;
}

export interface TaskListItem {
  readonly id: string;
  readonly botId: string;
  readonly chatId: string | null;
  readonly routineId: string | null;
  readonly title: string;
  readonly status: TaskStatus;
  readonly summary: string | null;
  readonly error: TaskErrorInfo | null;
  readonly createdAt: string;
  readonly updatedAt: string;
  readonly startedAt: string | null;
  readonly completedAt: string | null;
}

export interface Task extends TaskListItem {
  readonly prompt: string;
  readonly result: string | null;
}

export interface TaskEventRecord {
  readonly id: number;
  readonly taskId: string;
  readonly type: TaskEventType;
  readonly message: string;
  readonly createdAt: string;
}

export function isTaskStatus(value: unknown): value is TaskStatus {
  return typeof value === "string" && (TASK_STATUSES as readonly string[]).includes(value);
}

export function isFinished(status: TaskStatus): boolean {
  return status === "completed" || status === "failed" || status === "canceled";
}

/** Drops the task's prompt and result for list views and events. */
export function toTaskListItem(task: Task): TaskListItem {
  return {
    id: task.id,
    botId: task.botId,
    chatId: task.chatId,
    routineId: task.routineId,
    title: task.title,
    status: task.status,
    summary: task.summary,
    error: task.error,
    createdAt: task.createdAt,
    updatedAt: task.updatedAt,
    startedAt: task.startedAt,
    completedAt: task.completedAt,
  };
}

function parseTrimmedString(value: unknown, field: string, max: number): ParseResult<string> {
  if (typeof value !== "string") return { ok: false, reason: `Field "${field}" must be a string.` };
  const normalized = value.trim().toWellFormed();
  if (normalized.length === 0 || normalized.length > max) {
    return { ok: false, reason: `Field "${field}" must be 1 to ${max} characters after trimming.` };
  }
  return { ok: true, value: normalized };
}

export function parseTaskTitle(value: unknown): ParseResult<string> {
  return parseTrimmedString(value, "title", MAX_TASK_TITLE_LENGTH);
}

export function parseTaskPrompt(value: unknown): ParseResult<string> {
  return parseTrimmedString(value, "prompt", MAX_TASK_PROMPT_LENGTH);
}

/** Cuts well-formed text to at most max characters without splitting a surrogate pair, and appends a marker. */
export function cutTaskText(text: string, max: number): string {
  const normalized = text.toWellFormed();
  if (normalized.length <= max) return normalized;
  let end = max;
  const last = normalized.charCodeAt(end - 1);
  if (last >= 0xd800 && last <= 0xdbff) end -= 1;
  return `${normalized.slice(0, end)}… [cut]`;
}
