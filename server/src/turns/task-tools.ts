import type { Database } from "bun:sqlite";
import { ApiError } from "../api/errors.ts";
import { isRecord } from "../domain/blocks.ts";
import {
  cutTaskText,
  isTaskStatus,
  parseTaskPrompt,
  parseTaskTitle,
  TASK_STATUSES,
  type Task,
  type TaskStatus,
} from "../domain/tasks.ts";
import type { ToolDefinition } from "../providers/types.ts";
import * as taskStore from "../store/tasks.ts";
import type { TaskRunner } from "../tasks/runner.ts";

export const CREATE_TASK_TOOL_NAME = "create_task";
export const LIST_TASKS_TOOL_NAME = "list_tasks";
export const GET_TASK_TOOL_NAME = "get_task";
export const CANCEL_TASK_TOOL_NAME = "cancel_task";
export const MAX_UNFINISHED_TASKS = 20;
export const GET_TASK_PROMPT_MAX = 2000;
export const GET_TASK_RESULT_MAX = 16000;
const GET_TASK_PROGRESS_LIMIT = 10;
const LIST_TASKS_DEFAULT_LIMIT = 10;

export const CREATE_TASK_TOOL: ToolDefinition = {
  name: CREATE_TASK_TOOL_NAME,
  description:
    "Start a task that runs in the background on its own. It sees only the prompt and memory, not the chat, so the " +
    "prompt must be complete. The result does not come back into the chat by itself; look with get_task. Use it for " +
    "longer work, not for things you can answer now.",
  parameters: {
    type: "object",
    properties: {
      title: { type: "string", description: "Short task title, 1 to 200 characters." },
      prompt: { type: "string", description: "Complete instructions for the task, 1 to 32000 characters." },
    },
    required: ["title", "prompt"],
    additionalProperties: false,
  },
};

export const LIST_TASKS_TOOL: ToolDefinition = {
  name: LIST_TASKS_TOOL_NAME,
  description: "List this bot's tasks, newest first, with their status, summary, error and whether each came from this chat.",
  parameters: {
    type: "object",
    properties: {
      status: {
        type: "string",
        enum: [...TASK_STATUSES],
        description: "Only list tasks with this status.",
      },
      limit: {
        type: "integer",
        minimum: 1,
        maximum: 20,
        description: "Maximum number of tasks to return, 1 to 20. Defaults to 10.",
      },
    },
    additionalProperties: false,
  },
};

export const GET_TASK_TOOL: ToolDefinition = {
  name: GET_TASK_TOOL_NAME,
  description: "Get one of this bot's tasks with its prompt, status, summary, full result, error and recent progress notes.",
  parameters: {
    type: "object",
    properties: {
      id: { type: "string", description: "Id of the task to get." },
    },
    required: ["id"],
    additionalProperties: false,
  },
};

export const CANCEL_TASK_TOOL: ToolDefinition = {
  name: CANCEL_TASK_TOOL_NAME,
  description: "Cancel one of this bot's unfinished tasks. A task that has already finished cannot be canceled.",
  parameters: {
    type: "object",
    properties: {
      id: { type: "string", description: "Id of the task to cancel." },
    },
    required: ["id"],
    additionalProperties: false,
  },
};

export const TASK_TOOLS: readonly ToolDefinition[] = [
  CREATE_TASK_TOOL,
  LIST_TASKS_TOOL,
  GET_TASK_TOOL,
  CANCEL_TASK_TOOL,
];

export function isTaskTool(name: string): boolean {
  return (
    name === CREATE_TASK_TOOL_NAME ||
    name === LIST_TASKS_TOOL_NAME ||
    name === GET_TASK_TOOL_NAME ||
    name === CANCEL_TASK_TOOL_NAME
  );
}

export interface TaskToolResult {
  readonly valid: boolean;
  readonly ok: boolean;
  readonly output: string;
}

export interface TaskToolScope {
  readonly botId: string;
  readonly chatId: string;
}

function invalid(reason: string): TaskToolResult {
  return { valid: false, ok: false, output: `error: ${reason}` };
}

function failed(reason: string): TaskToolResult {
  return { valid: true, ok: false, output: `error: ${reason}` };
}

function succeeded(output: string): TaskToolResult {
  return { valid: true, ok: true, output };
}

function parseArguments(
  raw: string,
): { readonly ok: true; readonly value: Record<string, unknown> } | { readonly ok: false; readonly reason: string } {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return { ok: false, reason: "The arguments are not valid JSON." };
  }
  if (!isRecord(parsed)) {
    return { ok: false, reason: "The arguments must be a JSON object." };
  }
  return { ok: true, value: parsed };
}

function parseId(value: unknown): { readonly ok: true; readonly value: string } | { readonly ok: false; readonly reason: string } {
  if (value === undefined) return { ok: false, reason: 'Field "id" is required.' };
  if (typeof value !== "string") return { ok: false, reason: 'Field "id" must be a string.' };
  const trimmed = value.trim();
  if (trimmed.length === 0) return { ok: false, reason: 'Field "id" must not be empty.' };
  return { ok: true, value: trimmed };
}

function rejectUnknown(args: Record<string, unknown>, allowed: readonly string[]): string | null {
  for (const key of Object.keys(args)) {
    if (!allowed.includes(key)) return `Unknown field "${key}".`;
  }
  return null;
}

function runCreate(
  db: Database,
  tasks: TaskRunner,
  scope: TaskToolScope,
  args: Record<string, unknown>,
): TaskToolResult {
  const unknown = rejectUnknown(args, ["title", "prompt"]);
  if (unknown !== null) return invalid(unknown);
  if (args["title"] === undefined) return invalid('Field "title" is required.');
  if (args["prompt"] === undefined) return invalid('Field "prompt" is required.');
  const title = parseTaskTitle(args["title"]);
  if (!title.ok) return invalid(title.reason);
  const prompt = parseTaskPrompt(args["prompt"]);
  if (!prompt.ok) return invalid(prompt.reason);
  if (taskStore.countUnfinishedTasks(db, scope.botId) >= MAX_UNFINISHED_TASKS) {
    return failed("Too many tasks are unfinished. Wait for some to finish or cancel them.");
  }
  let task: Task;
  try {
    task = tasks.create({
      botId: scope.botId,
      chatId: scope.chatId,
      title: title.value,
      prompt: prompt.value,
    });
  } catch (error) {
    if (error instanceof ApiError) return failed(error.message);
    throw error;
  }
  return succeeded(JSON.stringify({ created: { id: task.id, title: task.title, status: task.status } }));
}

function runList(db: Database, scope: TaskToolScope, args: Record<string, unknown>): TaskToolResult {
  const unknown = rejectUnknown(args, ["status", "limit"]);
  if (unknown !== null) return invalid(unknown);
  let status: TaskStatus | undefined;
  if (args["status"] !== undefined) {
    if (!isTaskStatus(args["status"])) {
      return invalid(`Field "status" must be one of ${TASK_STATUSES.join(", ")}.`);
    }
    status = args["status"];
  }
  let limit = LIST_TASKS_DEFAULT_LIMIT;
  if (args["limit"] !== undefined) {
    const raw = args["limit"];
    if (typeof raw !== "number" || !Number.isInteger(raw) || raw < 1 || raw > 20) {
      return invalid('Field "limit" must be an integer from 1 to 20.');
    }
    limit = raw;
  }
  const items = taskStore.listTasks(db, { status, botId: scope.botId, limit });
  const list = items.map((item) => ({
    id: item.id,
    title: item.title,
    status: item.status,
    summary: item.summary,
    error: item.error,
    createdAt: item.createdAt,
    completedAt: item.completedAt,
    thisChat: item.chatId === scope.chatId,
  }));
  return succeeded(JSON.stringify({ tasks: list }));
}

function runGet(db: Database, scope: TaskToolScope, args: Record<string, unknown>): TaskToolResult {
  const unknown = rejectUnknown(args, ["id"]);
  if (unknown !== null) return invalid(unknown);
  const id = parseId(args["id"]);
  if (!id.ok) return invalid(id.reason);
  const task = taskStore.getTask(db, id.value);
  if (task === null || task.botId !== scope.botId) return failed("No task has this id.");
  const output = {
    task: {
      id: task.id,
      title: task.title,
      prompt: cutTaskText(task.prompt, GET_TASK_PROMPT_MAX),
      status: task.status,
      summary: task.summary,
      result: task.result === null ? null : cutTaskText(task.result, GET_TASK_RESULT_MAX),
      error: task.error,
      createdAt: task.createdAt,
      startedAt: task.startedAt,
      completedAt: task.completedAt,
      progress: taskStore.listTaskProgressMessages(db, task.id, GET_TASK_PROGRESS_LIMIT),
    },
  };
  return succeeded(JSON.stringify(output));
}

function runCancel(
  db: Database,
  tasks: TaskRunner,
  scope: TaskToolScope,
  args: Record<string, unknown>,
): TaskToolResult {
  const unknown = rejectUnknown(args, ["id"]);
  if (unknown !== null) return invalid(unknown);
  const id = parseId(args["id"]);
  if (!id.ok) return invalid(id.reason);
  const existing = taskStore.getTask(db, id.value);
  if (existing === null || existing.botId !== scope.botId) return failed("No task has this id.");
  let canceled: Task | null;
  try {
    canceled = tasks.cancel(id.value);
  } catch (error) {
    if (error instanceof ApiError) return failed(error.message);
    throw error;
  }
  if (canceled === null) return failed("No task has this id.");
  return succeeded(JSON.stringify({ canceled: { id: canceled.id, title: canceled.title } }));
}

/**
 * Runs one task tool call for the calling bot. Bad arguments give valid: false;
 * a semantic failure such as an unknown id gives valid: true, ok: false.
 */
export function runTaskTool(
  db: Database,
  tasks: TaskRunner,
  scope: TaskToolScope,
  name: string,
  rawArguments: string,
): TaskToolResult {
  if (!isTaskTool(name)) return invalid(`Unknown task tool "${name}".`);
  const parsed = parseArguments(rawArguments);
  if (!parsed.ok) return invalid(parsed.reason);
  switch (name) {
    case CREATE_TASK_TOOL_NAME:
      return runCreate(db, tasks, scope, parsed.value);
    case LIST_TASKS_TOOL_NAME:
      return runList(db, scope, parsed.value);
    case GET_TASK_TOOL_NAME:
      return runGet(db, scope, parsed.value);
    case CANCEL_TASK_TOOL_NAME:
      return runCancel(db, tasks, scope, parsed.value);
    default:
      return invalid(`Unknown task tool "${name}".`);
  }
}
