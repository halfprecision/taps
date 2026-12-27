import type { Database } from "bun:sqlite";
import type {
  Task,
  TaskErrorInfo,
  TaskEventRecord,
  TaskEventType,
  TaskListItem,
  TaskStatus,
} from "../domain/tasks.ts";
import { newId, nowIso } from "../domain/types.ts";

interface TaskRow {
  readonly id: string;
  readonly bot_id: string;
  readonly chat_id: string | null;
  readonly routine_id: string | null;
  readonly title: string;
  readonly prompt: string;
  readonly status: TaskStatus;
  readonly summary: string | null;
  readonly result: string | null;
  readonly error_code: string | null;
  readonly error_message: string | null;
  readonly created_at: string;
  readonly updated_at: string;
  readonly started_at: string | null;
  readonly completed_at: string | null;
}

interface TaskListRow {
  readonly id: string;
  readonly bot_id: string;
  readonly chat_id: string | null;
  readonly routine_id: string | null;
  readonly title: string;
  readonly status: TaskStatus;
  readonly summary: string | null;
  readonly error_code: string | null;
  readonly error_message: string | null;
  readonly created_at: string;
  readonly updated_at: string;
  readonly started_at: string | null;
  readonly completed_at: string | null;
}

interface TaskEventRow {
  readonly id: number;
  readonly task_id: string;
  readonly type: TaskEventType;
  readonly message: string;
  readonly created_at: string;
}

const COLUMNS =
  "id, bot_id, chat_id, routine_id, title, prompt, status, summary, result, error_code, error_message, created_at, updated_at, started_at, completed_at";
const LIST_COLUMNS =
  "id, bot_id, chat_id, routine_id, title, status, summary, error_code, error_message, created_at, updated_at, started_at, completed_at";

function errorInfo(code: string | null, message: string | null): TaskErrorInfo | null {
  return code === null ? null : { code, message: message ?? "" };
}

function toTask(row: TaskRow): Task {
  return {
    id: row.id,
    botId: row.bot_id,
    chatId: row.chat_id,
    routineId: row.routine_id,
    title: row.title,
    status: row.status,
    summary: row.summary,
    error: errorInfo(row.error_code, row.error_message),
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    startedAt: row.started_at,
    completedAt: row.completed_at,
    prompt: row.prompt,
    result: row.result,
  };
}

function toListItem(row: TaskListRow): TaskListItem {
  return {
    id: row.id,
    botId: row.bot_id,
    chatId: row.chat_id,
    routineId: row.routine_id,
    title: row.title,
    status: row.status,
    summary: row.summary,
    error: errorInfo(row.error_code, row.error_message),
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    startedAt: row.started_at,
    completedAt: row.completed_at,
  };
}

function toEvent(row: TaskEventRow): TaskEventRecord {
  return {
    id: row.id,
    taskId: row.task_id,
    type: row.type,
    message: row.message,
    createdAt: row.created_at,
  };
}

function insertEvent(
  db: Database,
  taskId: string,
  type: TaskEventType,
  message: string,
  createdAt: string,
): TaskEventRecord {
  const result = db.run(
    "INSERT INTO task_events (task_id, type, message, created_at) VALUES (?, ?, ?, ?)",
    [taskId, type, message, createdAt],
  );
  return { id: Number(result.lastInsertRowid), taskId, type, message, createdAt };
}

export function insertTask(
  db: Database,
  input: {
    botId: string;
    chatId?: string | null | undefined;
    routineId?: string | null | undefined;
    title: string;
    prompt: string;
  },
): Task {
  return db.transaction(() => {
    const now = nowIso();
    const id = newId();
    db.run(
      `INSERT INTO tasks (id, bot_id, chat_id, routine_id, title, prompt, status, created_at, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, 'queued', ?, ?)`,
      [id, input.botId, input.chatId ?? null, input.routineId ?? null, input.title, input.prompt, now, now],
    );
    insertEvent(db, id, "created", "", now);
    const task = getTask(db, id);
    if (task === null) throw new Error("task disappeared while inserting it");
    return task;
  })();
}

export function getTask(db: Database, id: string): Task | null {
  const row = db.query<TaskRow, [string]>(`SELECT ${COLUMNS} FROM tasks WHERE id = ?`).get(id);
  return row === null ? null : toTask(row);
}

export function listTasks(
  db: Database,
  options: {
    status?: TaskStatus | undefined;
    botId?: string | undefined;
    chatId?: string | undefined;
    routineId?: string | undefined;
    limit?: number | undefined;
  },
): TaskListItem[] {
  const clauses: string[] = [];
  const params: (string | number)[] = [];
  if (options.status !== undefined) {
    clauses.push("status = ?");
    params.push(options.status);
  }
  if (options.botId !== undefined) {
    clauses.push("bot_id = ?");
    params.push(options.botId);
  }
  if (options.chatId !== undefined) {
    clauses.push("chat_id = ?");
    params.push(options.chatId);
  }
  if (options.routineId !== undefined) {
    clauses.push("routine_id = ?");
    params.push(options.routineId);
  }
  const where = clauses.length === 0 ? "" : `WHERE ${clauses.join(" AND ")}`;
  params.push(options.limit ?? 50);
  return db
    .query<TaskListRow, (string | number)[]>(
      `SELECT ${LIST_COLUMNS} FROM tasks ${where} ORDER BY created_at DESC, rowid DESC LIMIT ?`,
    )
    .all(...params)
    .map((row) => toListItem(row));
}

export function hasActiveRoutineTask(db: Database, routineId: string): boolean {
  const row = db
    .query<{ active: number }, [string]>(
      `SELECT EXISTS (
         SELECT 1 FROM tasks
         WHERE routine_id = ? AND status IN ('queued', 'running', 'waiting_approval')
       ) AS active`,
    )
    .get(routineId);
  return row?.active === 1;
}

export function countUnfinishedTasks(db: Database, botId: string): number {
  const row = db
    .query<{ n: number }, [string]>(
      "SELECT COUNT(*) AS n FROM tasks WHERE bot_id = ? AND status IN ('queued', 'running', 'waiting_approval')",
    )
    .get(botId);
  return row?.n ?? 0;
}

export function claimNextQueuedTask(db: Database): Task | null {
  return db.transaction(() => {
    const row = db
      .query<{ id: string; started_at: string | null }, []>(
        "SELECT id, started_at FROM tasks WHERE status = 'queued' ORDER BY created_at ASC, rowid ASC LIMIT 1",
      )
      .get();
    if (row === null) return null;
    const now = nowIso();
    const result =
      row.started_at === null
        ? db.run(
            "UPDATE tasks SET status = 'running', started_at = ?, updated_at = ? WHERE id = ? AND status = 'queued'",
            [now, now, row.id],
          )
        : db.run("UPDATE tasks SET status = 'running', updated_at = ? WHERE id = ? AND status = 'queued'", [
            now,
            row.id,
          ]);
    if (result.changes === 0) return null;
    if (row.started_at === null) {
      insertEvent(db, row.id, "started", "", now);
      db.run("UPDATE routine_runs SET status = 'running', started_at = ? WHERE task_id = ?", [now, row.id]);
    } else {
      db.run("UPDATE routine_runs SET status = 'running' WHERE task_id = ?", [row.id]);
    }
    return getTask(db, row.id);
  })();
}

export function addTaskProgress(db: Database, id: string, message: string): TaskEventRecord | null {
  return db.transaction(() => {
    const now = nowIso();
    const result = db.run("UPDATE tasks SET updated_at = ? WHERE id = ? AND status = 'running'", [now, id]);
    if (result.changes === 0) return null;
    return insertEvent(db, id, "progress", message, now);
  })();
}

export function completeTask(
  db: Database,
  id: string,
  input: { summary: string; result: string },
): Task | null {
  return db.transaction(() => {
    const now = nowIso();
    const result = db.run(
      `UPDATE tasks
       SET status = 'completed', summary = ?, result = ?, completed_at = ?, updated_at = ?
       WHERE id = ? AND status = 'running'`,
      [input.summary, input.result, now, now, id],
    );
    if (result.changes === 0) return null;
    insertEvent(db, id, "completed", input.summary, now);
    db.run(
      "UPDATE routine_runs SET status = 'completed', summary = ?, error_message = NULL, completed_at = ? WHERE task_id = ?",
      [input.summary, now, id],
    );
    return getTask(db, id);
  })();
}

export function failTask(db: Database, id: string, code: string, message: string): Task | null {
  return db.transaction(() => {
    const now = nowIso();
    const result = db.run(
      `UPDATE tasks
       SET status = 'failed', error_code = ?, error_message = ?, completed_at = ?, updated_at = ?
       WHERE id = ? AND status IN ('running', 'waiting_approval')`,
      [code, message, now, now, id],
    );
    if (result.changes === 0) return null;
    insertEvent(db, id, "failed", message, now);
    db.run("UPDATE routine_runs SET status = 'failed', error_message = ?, completed_at = ? WHERE task_id = ?", [
      message,
      now,
      id,
    ]);
    return getTask(db, id);
  })();
}

export function cancelTask(db: Database, id: string): Task | null {
  return db.transaction(() => {
    const now = nowIso();
    const result = db.run(
      `UPDATE tasks
       SET status = 'canceled', completed_at = ?, updated_at = ?
       WHERE id = ? AND status IN ('queued', 'running', 'waiting_approval')`,
      [now, now, id],
    );
    if (result.changes === 0) return null;
    insertEvent(db, id, "canceled", "", now);
    db.run("UPDATE routine_runs SET status = 'canceled', completed_at = ? WHERE task_id = ?", [now, id]);
    db.run("UPDATE approvals SET status = 'canceled' WHERE task_id = ? AND status = 'pending'", [id]);
    db.run(
      "UPDATE approvals SET execution = 'skipped' WHERE task_id = ? AND status = 'approved' AND execution = 'ready'",
      [id],
    );
    db.run("DELETE FROM task_checkpoints WHERE task_id = ?", [id]);
    return getTask(db, id);
  })();
}

export interface TaskProgressUpdate {
  readonly task: Task;
  readonly event: TaskEventRecord;
}

/** Moves a running task to waiting_approval and records the progress event in one transaction. */
export function markTaskWaitingForApproval(
  db: Database,
  id: string,
  message: string,
  at: string,
): TaskProgressUpdate | null {
  return db.transaction(() => {
    const result = db.run(
      "UPDATE tasks SET status = 'waiting_approval', updated_at = ? WHERE id = ? AND status = 'running'",
      [at, id],
    );
    if (result.changes === 0) return null;
    db.run("UPDATE routine_runs SET status = 'waiting_approval' WHERE task_id = ?", [id]);
    const event = insertEvent(db, id, "progress", message, at);
    const task = getTask(db, id);
    return task === null ? null : { task, event };
  })();
}

/** Puts a waiting task back to queued with a progress note, keeping its checkpoint. */
export function requeueTaskForApproval(
  db: Database,
  id: string,
  message: string,
  at: string,
): TaskProgressUpdate | null {
  return db.transaction(() => {
    const result = db.run(
      "UPDATE tasks SET status = 'queued', updated_at = ? WHERE id = ? AND status = 'waiting_approval'",
      [at, id],
    );
    if (result.changes === 0) return null;
    db.run("UPDATE routine_runs SET status = 'queued' WHERE task_id = ?", [id]);
    const event = insertEvent(db, id, "progress", message, at);
    const task = getTask(db, id);
    return task === null ? null : { task, event };
  })();
}

/** Running tasks that still have a checkpoint had nothing happen yet and can resume. */
export function requeueRunningTasksWithCheckpoint(db: Database): Task[] {
  return db.transaction(() => {
    const rows = db
      .query<{ id: string }, []>(
        `SELECT t.id FROM tasks t
         WHERE t.status = 'running'
           AND EXISTS (SELECT 1 FROM task_checkpoints c WHERE c.task_id = t.id)
         ORDER BY t.rowid ASC`,
      )
      .all();
    const now = nowIso();
    const requeued: Task[] = [];
    for (const row of rows) {
      const result = db.run(
        "UPDATE tasks SET status = 'queued', updated_at = ? WHERE id = ? AND status = 'running'",
        [now, row.id],
      );
      if (result.changes === 0) continue;
      db.run("UPDATE routine_runs SET status = 'queued' WHERE task_id = ?", [row.id]);
      const task = getTask(db, row.id);
      if (task !== null) requeued.push(task);
    }
    return requeued;
  })();
}

export function failRunningTasks(db: Database, code: string, message: string): Task[] {
  return db.transaction(() => {
    const rows = db.query<{ id: string }, []>("SELECT id FROM tasks WHERE status = 'running' ORDER BY rowid ASC").all();
    const failed: Task[] = [];
    for (const row of rows) {
      const task = failTask(db, row.id, code, message);
      if (task !== null) failed.push(task);
    }
    return failed;
  })();
}

export function removeTask(db: Database, id: string): boolean {
  const result = db.run(
    "DELETE FROM tasks WHERE id = ? AND status IN ('completed', 'failed', 'canceled')",
    [id],
  );
  return result.changes > 0;
}

export function listTaskEvents(db: Database, taskId: string, limit: number): TaskEventRecord[] {
  const rows = db
    .query<TaskEventRow, [string, number]>(
      "SELECT id, task_id, type, message, created_at FROM task_events WHERE task_id = ? ORDER BY id DESC LIMIT ?",
    )
    .all(taskId, limit);
  return rows.reverse().map((row) => toEvent(row));
}

/** The newest progress messages of one task, oldest first. */
export function listTaskProgressMessages(db: Database, taskId: string, limit: number): string[] {
  const rows = db
    .query<{ message: string }, [string, number]>(
      "SELECT message FROM task_events WHERE task_id = ? AND type = 'progress' ORDER BY id DESC LIMIT ?",
    )
    .all(taskId, limit);
  return rows.reverse().map((row) => row.message);
}
