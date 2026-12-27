import type { Database } from "bun:sqlite";
import { parseJsonObject, type JsonObject } from "../domain/blocks.ts";
import {
  canonicalJson,
  type Approval,
  type ApprovalExecution,
  type ApprovalFact,
  type ApprovalKind,
  type ApprovalOption,
  type ApprovalOrigin,
  type ApprovalRisk,
  type ApprovalStatus,
} from "../domain/approvals.ts";

interface ApprovalRow {
  readonly id: string;
  readonly bot_id: string;
  readonly chat_id: string | null;
  readonly task_id: string | null;
  readonly turn_id: string | null;
  readonly origin: string;
  readonly kind: string;
  readonly title: string;
  readonly detail: string;
  readonly facts_json: string;
  readonly facts_cut: number;
  readonly options_json: string;
  readonly recommended_option_id: string | null;
  readonly selected_option_id: string | null;
  readonly action_label: string;
  readonly risk: string;
  readonly connector_id: string | null;
  readonly connector_name: string | null;
  readonly tool_name: string | null;
  readonly arguments_json: string | null;
  readonly connection_hash: string | null;
  readonly call_id: string;
  readonly call_name: string;
  readonly call_arguments: string;
  readonly status: string;
  readonly execution: string;
  readonly created_at: string;
  readonly expires_at: string;
  readonly answered_at: string | null;
  readonly executed_at: string | null;
}

const COLUMNS =
  "id, bot_id, chat_id, task_id, turn_id, origin, kind, title, detail, facts_json, facts_cut, options_json, recommended_option_id, selected_option_id, action_label, risk, connector_id, connector_name, tool_name, arguments_json, connection_hash, call_id, call_name, call_arguments, status, execution, created_at, expires_at, answered_at, executed_at";

function parseFacts(text: string): ApprovalFact[] {
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    return [];
  }
  if (!Array.isArray(parsed)) return [];
  const facts: ApprovalFact[] = [];
  for (const item of parsed) {
    if (typeof item !== "object" || item === null || Array.isArray(item)) continue;
    const record = item as Record<string, unknown>;
    if (typeof record["label"] !== "string" || typeof record["value"] !== "string") continue;
    facts.push({ label: record["label"], value: record["value"] });
  }
  return facts;
}

function parseOptions(text: string): ApprovalOption[] {
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    return [];
  }
  if (!Array.isArray(parsed)) return [];
  const options: ApprovalOption[] = [];
  for (const item of parsed) {
    if (typeof item !== "object" || item === null || Array.isArray(item)) continue;
    const record = item as Record<string, unknown>;
    if (typeof record["id"] !== "string" || typeof record["label"] !== "string") continue;
    options.push({
      id: record["id"],
      label: record["label"],
      detail: typeof record["detail"] === "string" ? record["detail"] : "",
    });
  }
  return options;
}

function parseArguments(text: string | null): JsonObject | null {
  if (text === null) return null;
  const parsed: unknown = JSON.parse(text);
  return parseJsonObject(parsed);
}

function toApproval(row: ApprovalRow): Approval {
  return {
    id: row.id,
    botId: row.bot_id,
    chatId: row.chat_id,
    taskId: row.task_id,
    turnId: row.turn_id,
    origin: row.origin as ApprovalOrigin,
    kind: row.kind as ApprovalKind,
    title: row.title,
    detail: row.detail,
    facts: parseFacts(row.facts_json),
    factsCut: row.facts_cut === 1,
    options: parseOptions(row.options_json),
    recommendedOptionId: row.recommended_option_id,
    selectedOptionId: row.selected_option_id,
    actionLabel: row.action_label,
    risk: row.risk as ApprovalRisk,
    connectorId: row.connector_id,
    connectorName: row.connector_name,
    toolName: row.tool_name,
    arguments: parseArguments(row.arguments_json),
    connectionHash: row.connection_hash,
    callId: row.call_id,
    callName: row.call_name,
    callArguments: row.call_arguments,
    status: row.status as ApprovalStatus,
    execution: row.execution as ApprovalExecution,
    createdAt: row.created_at,
    expiresAt: row.expires_at,
    answeredAt: row.answered_at,
    executedAt: row.executed_at,
  };
}

export function insertApproval(db: Database, approval: Approval): void {
  db.run(
    `INSERT INTO approvals (
      id, bot_id, chat_id, task_id, turn_id, origin, kind, title, detail,
      facts_json, facts_cut, options_json, recommended_option_id, selected_option_id, action_label, risk,
      connector_id, connector_name, tool_name, arguments_json, connection_hash,
      call_id, call_name, call_arguments, status, execution, created_at, expires_at, answered_at, executed_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    [
      approval.id,
      approval.botId,
      approval.chatId,
      approval.taskId,
      approval.turnId,
      approval.origin,
      approval.kind,
      approval.title,
      approval.detail,
      JSON.stringify(approval.facts),
      approval.factsCut ? 1 : 0,
      JSON.stringify(approval.options),
      approval.recommendedOptionId,
      approval.selectedOptionId,
      approval.actionLabel,
      approval.risk,
      approval.connectorId,
      approval.connectorName,
      approval.toolName,
      approval.arguments === null ? null : JSON.stringify(approval.arguments),
      approval.connectionHash,
      approval.callId,
      approval.callName,
      approval.callArguments,
      approval.status,
      approval.execution,
      approval.createdAt,
      approval.expiresAt,
      approval.answeredAt,
      approval.executedAt,
    ],
  );
}

export function getApproval(db: Database, id: string): Approval | null {
  const row = db.query<ApprovalRow, [string]>(`SELECT ${COLUMNS} FROM approvals WHERE id = ?`).get(id);
  return row === null ? null : toApproval(row);
}

export interface ApprovalListQuery {
  readonly status?: ApprovalStatus | "answered" | undefined;
  readonly botId?: string | undefined;
  readonly chatId?: string | undefined;
  readonly taskId?: string | undefined;
  readonly limit?: number | undefined;
}

export function listApprovals(db: Database, options: ApprovalListQuery = {}): Approval[] {
  const clauses: string[] = [];
  const params: Array<string | number> = [];
  if (options.status === "answered") {
    clauses.push("status != 'pending'");
  } else if (options.status !== undefined) {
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
  if (options.taskId !== undefined) {
    clauses.push("task_id = ?");
    params.push(options.taskId);
  }
  const where = clauses.length === 0 ? "" : `WHERE ${clauses.join(" AND ")}`;
  const order =
    options.status === "pending"
      ? "ORDER BY created_at ASC, rowid ASC"
      : "ORDER BY created_at DESC, rowid DESC";
  const limit = options.limit ?? 50;
  return db
    .query<ApprovalRow, (string | number)[]>(
      `SELECT ${COLUMNS} FROM approvals ${where} ${order} LIMIT ?`,
    )
    .all(...params, limit)
    .map(toApproval);
}

export function countPendingApprovals(db: Database, botId: string): number {
  const row = db
    .query<{ n: number }, [string]>("SELECT COUNT(*) AS n FROM approvals WHERE bot_id = ? AND status = 'pending'")
    .get(botId);
  return row?.n ?? 0;
}

export function findPendingChatAction(
  db: Database,
  input: {
    readonly chatId: string;
    readonly connectorId: string;
    readonly toolName: string;
    readonly canonicalArguments: string;
  },
): Approval | null {
  const rows = db
    .query<ApprovalRow, [string, string, string]>(
      `SELECT ${COLUMNS} FROM approvals
       WHERE status = 'pending' AND origin = 'chat' AND kind = 'action'
         AND chat_id = ? AND connector_id = ? AND tool_name = ?
       ORDER BY created_at ASC, rowid ASC`,
    )
    .all(input.chatId, input.connectorId, input.toolName);
  for (const row of rows) {
    const approval = toApproval(row);
    if (approval.arguments !== null && canonicalJson(approval.arguments) === input.canonicalArguments) {
      return approval;
    }
  }
  return null;
}

export function listDuePendingApprovalIds(db: Database, now: string): string[] {
  return db
    .query<{ id: string }, [string]>(
      "SELECT id FROM approvals WHERE status = 'pending' AND expires_at <= ? ORDER BY created_at ASC, rowid ASC",
    )
    .all(now)
    .map((row) => row.id);
}

export function markApprovalAnswered(
  db: Database,
  id: string,
  input: {
    readonly status: "approved" | "denied";
    readonly execution: ApprovalExecution;
    readonly selectedOptionId: string | null;
    readonly answeredAt: string;
  },
): boolean {
  const result = db.run(
    `UPDATE approvals
     SET status = ?, execution = ?, selected_option_id = ?, answered_at = ?
     WHERE id = ? AND status = 'pending'`,
    [input.status, input.execution, input.selectedOptionId, input.answeredAt, id],
  );
  return result.changes === 1;
}

export function expirePendingApproval(db: Database, id: string): boolean {
  const result = db.run("UPDATE approvals SET status = 'expired' WHERE id = ? AND status = 'pending'", [id]);
  return result.changes === 1;
}

export function cancelPendingApproval(db: Database, id: string): boolean {
  const result = db.run("UPDATE approvals SET status = 'canceled' WHERE id = ? AND status = 'pending'", [id]);
  return result.changes === 1;
}

export function setApprovalTaskId(db: Database, id: string, taskId: string): void {
  db.run("UPDATE approvals SET task_id = ? WHERE id = ?", [taskId, id]);
}

export function claimApprovalExecution(db: Database, id: string): boolean {
  const result = db.run(
    "UPDATE approvals SET execution = 'running' WHERE id = ? AND status = 'approved' AND execution = 'ready'",
    [id],
  );
  return result.changes === 1;
}

export function finishApprovalExecution(
  db: Database,
  id: string,
  execution: "succeeded" | "failed" | "unknown" | "skipped",
  executedAt: string,
): boolean {
  const result = db.run(
    "UPDATE approvals SET execution = ?, executed_at = ? WHERE id = ? AND execution = 'running'",
    [execution, executedAt, id],
  );
  return result.changes === 1;
}

export function getChatApprovalForTask(db: Database, taskId: string): Approval | null {
  const row = db
    .query<ApprovalRow, [string]>(
      `SELECT ${COLUMNS} FROM approvals WHERE task_id = ? AND origin = 'chat' ORDER BY created_at DESC, rowid DESC LIMIT 1`,
    )
    .get(taskId);
  return row === null ? null : toApproval(row);
}

export function listTaskApprovalsForCancel(db: Database, taskId: string): Approval[] {
  return db
    .query<ApprovalRow, [string]>(
      `SELECT ${COLUMNS} FROM approvals
       WHERE task_id = ? AND (status = 'pending' OR (status = 'approved' AND execution = 'ready'))`,
    )
    .all(taskId)
    .map(toApproval);
}

export function cancelPendingApprovalsForTask(db: Database, taskId: string): void {
  db.run("UPDATE approvals SET status = 'canceled' WHERE task_id = ? AND status = 'pending'", [taskId]);
}

export function skipReadyApprovalsForTask(db: Database, taskId: string): void {
  db.run(
    "UPDATE approvals SET execution = 'skipped' WHERE task_id = ? AND status = 'approved' AND execution = 'ready'",
    [taskId],
  );
}

export function listRunningExecutionApprovals(db: Database): Approval[] {
  return db
    .query<ApprovalRow, []>(`SELECT ${COLUMNS} FROM approvals WHERE execution = 'running'`)
    .all()
    .map(toApproval);
}

export function markApprovalExecutionUnknown(db: Database, id: string, executedAt: string): void {
  db.run("UPDATE approvals SET execution = 'unknown', executed_at = ? WHERE id = ? AND execution = 'running'", [
    executedAt,
    id,
  ]);
}

export interface TaskCheckpointRow {
  readonly taskId: string;
  readonly approvalId: string;
  readonly stateJson: string;
  readonly updatedAt: string;
}

export function getCheckpoint(db: Database, taskId: string): TaskCheckpointRow | null {
  const row = db
    .query<
      { task_id: string; approval_id: string; state_json: string; updated_at: string },
      [string]
    >("SELECT task_id, approval_id, state_json, updated_at FROM task_checkpoints WHERE task_id = ?")
    .get(taskId);
  if (row === null) return null;
  return { taskId: row.task_id, approvalId: row.approval_id, stateJson: row.state_json, updatedAt: row.updated_at };
}

export function putCheckpoint(
  db: Database,
  input: { readonly taskId: string; readonly approvalId: string; readonly state: JsonObject; readonly updatedAt: string },
): void {
  db.run(
    `INSERT INTO task_checkpoints (task_id, approval_id, state_json, updated_at)
     VALUES (?, ?, ?, ?)
     ON CONFLICT(task_id) DO UPDATE SET
       approval_id = excluded.approval_id,
       state_json = excluded.state_json,
       updated_at = excluded.updated_at`,
    [input.taskId, input.approvalId, JSON.stringify(input.state), input.updatedAt],
  );
}

export function deleteCheckpoint(db: Database, taskId: string): void {
  db.run("DELETE FROM task_checkpoints WHERE task_id = ?", [taskId]);
}
