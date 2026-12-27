import type { Database } from "bun:sqlite";
import { ApiError } from "../api/errors.ts";
import type { MessageBlock } from "../domain/blocks.ts";
import {
  APPROVAL_TTL_MS,
  canonicalJson,
  plainTitle,
  toApprovalView,
  type Approval,
  type ApprovalExecution,
  type ApprovalOption,
  type ApprovalRisk,
  type ApprovalStatus,
  type ApprovalView,
} from "../domain/approvals.ts";
import type { Task, TaskEventRecord } from "../domain/tasks.ts";
import { toTaskListItem } from "../domain/tasks.ts";
import { newId } from "../domain/types.ts";
import type { ConnectorApprovalRequest, ConnectorCallResult, ConnectorManager } from "../mcp/manager.ts";
import { wellFormedSlice } from "../mcp/errors.ts";
import * as approvalStore from "../store/approvals.ts";
import * as chatsStore from "../store/chats.ts";
import * as messagesStore from "../store/messages.ts";
import * as taskStore from "../store/tasks.ts";
import * as turnsStore from "../store/turns.ts";
import type { TaskEvents } from "../tasks/events.ts";
import { checkpointToJson, type CheckpointState } from "./checkpoint.ts";
import type { ChoiceRequest } from "./choice-tool.ts";
import { presentAction } from "./present.ts";

export const WAITING_ACTION_OUTPUT =
  "Waiting for the user's approval. This has NOT been done yet. A card is shown to the user; if they approve, it runs by itself in the background and the result is posted in this chat. Tell the user briefly that it is waiting for their answer. Do not call this tool again for the same action.";

export const WAITING_CHOICE_OUTPUT =
  "Waiting for the user's answer. Nothing has been chosen yet. A card is shown to the user; if they choose, the request continues by itself in the background and the result is posted in this chat. Tell the user briefly that it is waiting for their answer. Do not ask the same question again.";

export const PENDING_CAP_OUTPUT =
  "error: too many questions are waiting for the user's answer. Wait until the user answers some before asking again.";

export const DENIED_ACTION_OUTPUT =
  "The user said no. This was not done. Do not try it again or work around it.";

export const DENIED_CHOICE_OUTPUT = "The user chose none of these.";

export const OLD_APPROVAL_OUTPUT = "error: the approval is too old, so this was not done";

export const APPROVAL_EXPIRED_CODE = "approval_expired";
export const APPROVAL_EXPIRED_MESSAGE = "Nobody answered within 24 hours, so nothing was done.";
export const APPROVAL_PENDING_CAP = 50;
const CHAT_CONTEXT_MAX = 8000;

export interface ApprovalServiceOptions {
  readonly db: Database;
  readonly events: TaskEvents;
  readonly connectors: ConnectorManager;
  readonly now?: (() => string | Date) | undefined;
  readonly ttlMs?: number | undefined;
  readonly sweepMs?: number | undefined;
}

export interface ApprovalCall {
  readonly id: string;
  readonly name: string;
  readonly arguments: string;
}

export interface ChatApprovalInput {
  readonly botId: string;
  readonly chatId: string;
  readonly turnId: string;
  readonly call: ApprovalCall;
  readonly request?: ConnectorApprovalRequest | undefined;
  readonly choice?: ChoiceRequest | undefined;
}

export interface TaskApprovalInput {
  readonly task: Task;
  readonly call: ApprovalCall;
  readonly request?: ConnectorApprovalRequest | undefined;
  readonly choice?: ChoiceRequest | undefined;
  readonly checkpoint: CheckpointState;
}

export interface AnswerInput {
  readonly decision: "approve" | "deny";
  readonly optionId?: string | undefined;
}

export interface BeginAnswerResult {
  readonly approval: Approval;
  readonly run: boolean;
}

export interface ExecuteResult {
  readonly approval: Approval;
  readonly output: string;
}

/** What the service needs from the task runner. */
export interface ApprovalTaskTarget {
  wake(): void;
  /** Tells the chat how an earlier approved action ended when its task fails or is canceled here. */
  postTaskEnd(taskId: string, status: "failed" | "canceled"): void;
}

const UNCERTAIN_NOTE = ". The action may have been done. Check before trying it again.";

interface TaskProgressEvent {
  readonly taskId: string;
  readonly botId: string;
  readonly chatId: string | null;
  readonly event: TaskEventRecord;
}

interface AnswerOutcome {
  readonly approval: Approval;
  readonly createdTask: Task | null;
  readonly taskUpdate: { readonly task: Task; readonly event: TaskEventRecord } | null;
}

function conflictForStatus(status: ApprovalStatus): ApiError {
  if (status === "expired") return new ApiError(409, "approval_expired", "This question has expired.");
  if (status === "canceled") return new ApiError(409, "approval_canceled", "This question was canceled.");
  return new ApiError(409, "approval_answered", "This question was already answered.");
}

function optionLabel(options: readonly ApprovalOption[], id: string | null): string | null {
  if (id === null) return null;
  return options.find((option) => option.id === id)?.label ?? null;
}

function userTextFromBlocks(blocks: readonly MessageBlock[]): string {
  const parts: string[] = [];
  for (const block of blocks) {
    if (block.type === "text") parts.push(block.text);
  }
  return parts.join("\n");
}

export class ApprovalService {
  private readonly db: Database;
  private readonly events: TaskEvents;
  private readonly connectors: ConnectorManager;
  private readonly clock: () => string | Date;
  private readonly ttlMs: number;
  private readonly sweepMs: number;
  private target: ApprovalTaskTarget | null = null;
  private timer: ReturnType<typeof setInterval> | null = null;
  private shuttingDown = false;

  constructor(options: ApprovalServiceOptions) {
    this.db = options.db;
    this.events = options.events;
    this.connectors = options.connectors;
    this.clock = options.now ?? (() => new Date().toISOString());
    this.ttlMs = options.ttlMs ?? APPROVAL_TTL_MS;
    this.sweepMs = options.sweepMs ?? 60_000;
  }

  attach(target: ApprovalTaskTarget): void {
    this.target = target;
  }

  start(): void {
    if (this.timer !== null) return;
    try {
      this.expireDue();
    } catch (error) {
      console.error("approval sweep failed", error);
    }
    if (this.shuttingDown) return;
    const timer = setInterval(() => {
      try {
        this.expireDue();
      } catch (error) {
        console.error("approval sweep failed", error);
      }
    }, this.sweepMs);
    timer.unref?.();
    this.timer = timer;
  }

  stop(): void {
    this.shuttingDown = true;
    if (this.timer !== null) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }

  private nowIso(): string {
    const value = this.clock();
    return typeof value === "string" ? value : value.toISOString();
  }

  private expiryFor(now: string): string {
    return new Date(Date.parse(now) + this.ttlMs).toISOString();
  }

  private emitApproval(type: "approval.created" | "approval.updated", approval: Approval): void {
    const view: ApprovalView = toApprovalView(approval);
    this.events.emit({ type, approval: view });
  }

  private emitTaskProgress(progress: {
    readonly taskId: string;
    readonly botId: string;
    readonly chatId: string | null;
    readonly event: TaskEventRecord;
  }): void {
    this.events.emit({
      type: "task.progress",
      taskId: progress.taskId,
      botId: progress.botId,
      chatId: progress.chatId,
      event: progress.event,
    });
  }

  private scheduleWake(): void {
    const target = this.target;
    if (target === null) return;
    queueMicrotask(() => {
      try {
        target.wake();
      } catch (error) {
        console.error("approval wake failed", error);
      }
    });
  }

  private buildApproval(input: {
    readonly botId: string;
    readonly chatId: string | null;
    readonly taskId: string | null;
    readonly turnId: string | null;
    readonly origin: "chat" | "task";
    readonly call: ApprovalCall;
    readonly request?: ConnectorApprovalRequest | undefined;
    readonly choice?: ChoiceRequest | undefined;
    readonly now: string;
  }): Approval {
    const id = newId();
    const base = {
      id,
      botId: input.botId,
      chatId: input.chatId,
      taskId: input.taskId,
      turnId: input.turnId,
      origin: input.origin,
      callId: input.call.id,
      callName: input.call.name,
      callArguments: input.call.arguments,
      status: "pending" as const,
      execution: "none" as const,
      createdAt: input.now,
      expiresAt: this.expiryFor(input.now),
      answeredAt: null,
      executedAt: null,
    };
    if (input.request !== undefined) {
      const request = input.request;
      const presented = presentAction({
        connectorId: request.connectorId,
        connectorName: request.connectorName,
        toolName: request.toolName,
        toolTitle: request.toolTitle,
        toolClass: request.toolClass,
        args: request.args,
      });
      return {
        ...base,
        kind: "action",
        title: presented.title,
        detail: presented.detail,
        facts: presented.facts,
        factsCut: presented.factsCut,
        options: [],
        recommendedOptionId: null,
        selectedOptionId: null,
        actionLabel: presented.actionLabel,
        risk: presented.risk,
        connectorId: request.connectorId,
        connectorName: request.connectorName,
        toolName: request.toolName,
        arguments: request.args,
        connectionHash: request.connectionHash,
      };
    }
    const choice = input.choice;
    if (choice === undefined) throw new Error("An approval needs a request or a choice.");
    return {
      ...base,
      kind: "choice",
      title: choice.question,
      detail: choice.detail,
      facts: [],
      factsCut: false,
      options: choice.options,
      recommendedOptionId: choice.recommendedOptionId,
      selectedOptionId: null,
      actionLabel: choice.actionLabel,
      risk: "normal" as ApprovalRisk,
      connectorId: null,
      connectorName: null,
      toolName: null,
      arguments: null,
      connectionHash: null,
    };
  }

  requestForChat(input: ChatApprovalInput): { readonly approval: Approval | null; readonly output: string } {
    if (this.shuttingDown) {
      return { approval: null, output: "error: the server is shutting down" };
    }
    if (input.request === undefined && input.choice === undefined) {
      throw new Error("An approval needs a request or a choice.");
    }
    const now = this.nowIso();
    const output = input.request !== undefined ? WAITING_ACTION_OUTPUT : WAITING_CHOICE_OUTPUT;
    if (input.request !== undefined) {
      const request = input.request;
      const canonical = canonicalJson(request.args);
      const result = this.db.transaction((): { readonly kind: "full" } | { readonly kind: "existing" | "created"; readonly approval: Approval } => {
        const existing = approvalStore.findPendingChatAction(this.db, {
          chatId: input.chatId,
          connectorId: request.connectorId,
          toolName: request.toolName,
          canonicalArguments: canonical,
        });
        if (existing !== null) return { kind: "existing", approval: existing };
        if (approvalStore.countPendingApprovals(this.db, input.botId) >= APPROVAL_PENDING_CAP) {
          return { kind: "full" };
        }
        const approval = this.buildApproval({
          botId: input.botId,
          chatId: input.chatId,
          taskId: null,
          turnId: input.turnId,
          origin: "chat",
          call: input.call,
          request,
          now,
        });
        approvalStore.insertApproval(this.db, approval);
        return { kind: "created", approval };
      })();
      if (result.kind === "full") return { approval: null, output: PENDING_CAP_OUTPUT };
      if (result.kind === "created") this.emitApproval("approval.created", result.approval);
      return { approval: result.approval, output };
    }
    const choice = input.choice;
    if (choice === undefined) throw new Error("An approval needs a request or a choice.");
    const created = this.db.transaction((): Approval | null => {
      if (approvalStore.countPendingApprovals(this.db, input.botId) >= APPROVAL_PENDING_CAP) return null;
      const approval = this.buildApproval({
        botId: input.botId,
        chatId: input.chatId,
        taskId: null,
        turnId: input.turnId,
        origin: "chat",
        call: input.call,
        choice,
        now,
      });
      approvalStore.insertApproval(this.db, approval);
      return approval;
    })();
    if (created === null) return { approval: null, output: PENDING_CAP_OUTPUT };
    this.emitApproval("approval.created", created);
    return { approval: created, output };
  }

  requestForTask(input: TaskApprovalInput): Approval | null {
    if (this.shuttingDown) return null;
    if (input.request === undefined && input.choice === undefined) {
      throw new Error("An approval needs a request or a choice.");
    }
    const now = this.nowIso();
    const outcome = this.db.transaction((): { readonly approval: Approval; readonly progress: { task: Task; event: TaskEventRecord } } | null => {
      const current = taskStore.getTask(this.db, input.task.id);
      if (current === null || current.status !== "running") return null;
      if (approvalStore.countPendingApprovals(this.db, current.botId) >= APPROVAL_PENDING_CAP) return null;
      const approval = this.buildApproval({
        botId: current.botId,
        chatId: current.chatId,
        taskId: current.id,
        turnId: null,
        origin: "task",
        call: input.call,
        ...(input.request === undefined ? {} : { request: input.request }),
        ...(input.choice === undefined ? {} : { choice: input.choice }),
        now,
      });
      const progress = taskStore.markTaskWaitingForApproval(this.db, current.id, `Asked you: ${approval.title}`, now);
      if (progress === null) return null;
      approvalStore.insertApproval(this.db, approval);
      approvalStore.putCheckpoint(this.db, {
        taskId: current.id,
        approvalId: approval.id,
        state: checkpointToJson(input.checkpoint),
        updatedAt: now,
      });
      return { approval, progress };
    })();
    if (outcome === null) return null;
    const progressEvent: TaskProgressEvent = {
      taskId: outcome.progress.task.id,
      botId: outcome.progress.task.botId,
      chatId: outcome.progress.task.chatId,
      event: outcome.progress.event,
    };
    this.emitTaskProgress(progressEvent);
    this.events.emit({ type: "task.updated", task: toTaskListItem(outcome.progress.task) });
    this.emitApproval("approval.created", outcome.approval);
    return outcome.approval;
  }

  list(query: approvalStore.ApprovalListQuery = {}): Approval[] {
    return approvalStore.listApprovals(this.db, query);
  }

  get(id: string): Approval | null {
    return approvalStore.getApproval(this.db, id);
  }

  answer(id: string, input: AnswerInput): Approval {
    if (this.shuttingDown) throw new ApiError(503, "shutting_down", "The server is shutting down.");
    const now = this.nowIso();
    const existing = approvalStore.getApproval(this.db, id);
    if (existing === null) throw new ApiError(404, "not_found", "Not found.");
    if (existing.status === "pending" && existing.expiresAt <= now) {
      const expired = this.expireOne(id, now);
      if (expired !== null) throw conflictForStatus("expired");
      const latest = approvalStore.getApproval(this.db, id);
      throw conflictForStatus(latest?.status ?? "expired");
    }
    if (existing.status !== "pending") throw conflictForStatus(existing.status);
    const optionId = input.optionId;
    if (input.decision === "deny" && optionId !== undefined) {
      throw new ApiError(400, "invalid_request", 'Field "optionId" must not be given when denying.');
    }
    if (input.decision === "approve" && existing.kind === "action" && optionId !== undefined) {
      throw new ApiError(400, "invalid_request", 'Field "optionId" must not be given for an action.');
    }
    if (input.decision === "approve" && existing.kind === "choice") {
      if (optionId === undefined || !existing.options.some((option) => option.id === optionId)) {
        throw new ApiError(400, "invalid_request", 'Field "optionId" must name one of the offered options.');
      }
    }
    const outcome = this.db.transaction((): AnswerOutcome | { readonly conflict: ApprovalStatus } => {
      const fresh = approvalStore.getApproval(this.db, id);
      if (fresh === null) throw new ApiError(404, "not_found", "Not found.");
      if (fresh.status !== "pending") return { conflict: fresh.status };
      if (fresh.expiresAt <= now) return { conflict: "expired" };
      const status: "approved" | "denied" = input.decision === "approve" ? "approved" : "denied";
      const execution: ApprovalExecution =
        status === "approved" && fresh.kind === "action" ? "ready" : "none";
      const selected = status === "approved" && fresh.kind === "choice" ? (optionId ?? null) : null;
      if (!approvalStore.markApprovalAnswered(this.db, id, { status, execution, selectedOptionId: selected, answeredAt: now })) {
        const latest = approvalStore.getApproval(this.db, id);
        return { conflict: latest?.status ?? "approved" };
      }
      const chosenLabel = optionLabel(fresh.options, selected);
      this.insertRecordLine(this.db, fresh, {
        state: status,
        answeredAt: now,
        ...(chosenLabel === null ? {} : { choice: chosenLabel }),
      });
      let createdTask: Task | null = null;
      let taskUpdate: { readonly task: Task; readonly event: TaskEventRecord } | null = null;
      if (fresh.origin === "task" && fresh.taskId !== null) {
        const progressMessage =
          status === "denied"
            ? `You said no: ${fresh.title}`
            : fresh.kind === "choice"
              ? `You chose: ${chosenLabel ?? ""}`
              : `You approved: ${fresh.title}`;
        taskUpdate = taskStore.requeueTaskForApproval(this.db, fresh.taskId, progressMessage, now);
      } else if (fresh.origin === "chat" && status === "approved") {
        createdTask = this.createChatTask(this.db, fresh, chosenLabel, now);
      }
      const approval = approvalStore.getApproval(this.db, id);
      if (approval === null) throw new ApiError(404, "not_found", "Not found.");
      return { approval, createdTask, taskUpdate };
    })();
    if ("conflict" in outcome) throw conflictForStatus(outcome.conflict);
    if (outcome.createdTask !== null) {
      this.events.emit({ type: "task.created", task: toTaskListItem(outcome.createdTask) });
    }
    if (outcome.taskUpdate !== null) {
      this.emitTaskProgress({
        taskId: outcome.taskUpdate.task.id,
        botId: outcome.taskUpdate.task.botId,
        chatId: outcome.taskUpdate.task.chatId,
        event: outcome.taskUpdate.event,
      });
      this.events.emit({ type: "task.updated", task: toTaskListItem(outcome.taskUpdate.task) });
    }
    this.emitApproval("approval.updated", outcome.approval);
    if (outcome.createdTask !== null || outcome.taskUpdate !== null) this.scheduleWake();
    return outcome.approval;
  }

  cancel(id: string): Approval {
    if (this.shuttingDown) throw new ApiError(503, "shutting_down", "The server is shutting down.");
    const now = this.nowIso();
    const existing = approvalStore.getApproval(this.db, id);
    if (existing === null) throw new ApiError(404, "not_found", "Not found.");
    if (existing.status === "pending" && existing.expiresAt <= now) {
      const expired = this.expireOne(id, now);
      if (expired !== null) throw conflictForStatus("expired");
      const latest = approvalStore.getApproval(this.db, id);
      throw conflictForStatus(latest?.status ?? "expired");
    }
    if (existing.status !== "pending") throw conflictForStatus(existing.status);
    const outcome = this.db.transaction(():
      | { readonly approval: Approval; readonly canceledTask: Task | null }
      | { readonly conflict: ApprovalStatus } => {
      const fresh = approvalStore.getApproval(this.db, id);
      if (fresh === null) throw new ApiError(404, "not_found", "Not found.");
      if (fresh.status !== "pending") return { conflict: fresh.status };
      if (!approvalStore.cancelPendingApproval(this.db, id)) {
        const latest = approvalStore.getApproval(this.db, id);
        return { conflict: latest?.status ?? "canceled" };
      }
      let canceledTask: Task | null = null;
      if (fresh.origin === "task" && fresh.taskId !== null) {
        canceledTask = taskStore.cancelTask(this.db, fresh.taskId);
      }
      const approval = approvalStore.getApproval(this.db, id);
      if (approval === null) throw new ApiError(404, "not_found", "Not found.");
      return { approval, canceledTask };
    })();
    if ("conflict" in outcome) throw conflictForStatus(outcome.conflict);
    if (outcome.canceledTask !== null) {
      this.target?.postTaskEnd(outcome.canceledTask.id, "canceled");
      this.events.emit({ type: "task.canceled", task: toTaskListItem(outcome.canceledTask) });
    }
    this.emitApproval("approval.updated", outcome.approval);
    return outcome.approval;
  }

  cancelForTask(taskId: string): Approval[] {
    const changedIds = approvalStore.listTaskApprovalsForCancel(this.db, taskId).map((approval) => approval.id);
    const approvals = this.db.transaction(() => {
      approvalStore.cancelPendingApprovalsForTask(this.db, taskId);
      approvalStore.skipReadyApprovalsForTask(this.db, taskId);
      approvalStore.deleteCheckpoint(this.db, taskId);
      return changedIds
        .map((id) => approvalStore.getApproval(this.db, id))
        .filter((approval): approval is Approval => approval !== null);
    })();
    for (const approval of approvals) this.emitApproval("approval.updated", approval);
    return approvals;
  }

  expireDue(): void {
    const now = this.nowIso();
    for (const id of approvalStore.listDuePendingApprovalIds(this.db, now)) {
      this.expireOne(id, now);
    }
  }

  private expireOne(id: string, now: string): Approval | null {
    const outcome = this.db.transaction(():
      | { readonly approval: Approval; readonly failedTask: Task | null }
      | null => {
      const fresh = approvalStore.getApproval(this.db, id);
      if (fresh === null || fresh.status !== "pending" || fresh.expiresAt > now) return null;
      if (!approvalStore.expirePendingApproval(this.db, id)) return null;
      this.insertRecordLine(this.db, fresh, { state: "denied", outcome: "expired" });
      let failedTask: Task | null = null;
      if (fresh.origin === "task" && fresh.taskId !== null) {
        approvalStore.deleteCheckpoint(this.db, fresh.taskId);
        failedTask = taskStore.failTask(
          this.db,
          fresh.taskId,
          APPROVAL_EXPIRED_CODE,
          APPROVAL_EXPIRED_MESSAGE,
        );
      }
      const approval = approvalStore.getApproval(this.db, id);
      if (approval === null) return null;
      return { approval, failedTask };
    })();
    if (outcome === null) return null;
    if (outcome.failedTask !== null) {
      this.target?.postTaskEnd(outcome.failedTask.id, "failed");
      this.events.emit({ type: "task.failed", task: toTaskListItem(outcome.failedTask) });
    }
    this.emitApproval("approval.updated", outcome.approval);
    return outcome.approval;
  }

  beginAnswer(taskId: string): BeginAnswerResult | null {
    const result = this.db.transaction((): BeginAnswerResult | null => {
      const checkpoint = approvalStore.getCheckpoint(this.db, taskId);
      if (checkpoint === null) return null;
      const approval = approvalStore.getApproval(this.db, checkpoint.approvalId);
      approvalStore.deleteCheckpoint(this.db, taskId);
      if (approval === null) return null;
      if (
        approval.status === "approved" &&
        approval.kind === "action" &&
        approval.execution === "ready"
      ) {
        const claimed = approvalStore.claimApprovalExecution(this.db, approval.id);
        const updated = approvalStore.getApproval(this.db, approval.id) ?? approval;
        return { approval: updated, run: claimed };
      }
      return { approval, run: false };
    })();
    if (result !== null && result.run) this.emitApproval("approval.updated", result.approval);
    return result;
  }

  async execute(approval: Approval, signal: AbortSignal): Promise<ExecuteResult> {
    if (
      approval.status !== "approved" ||
      approval.kind !== "action" ||
      approval.connectorId === null ||
      approval.toolName === null ||
      approval.arguments === null ||
      approval.connectionHash === null
    ) {
      return { approval, output: "error: this approval cannot run" };
    }
    const now = this.nowIso();
    if (approval.answeredAt === null || Date.parse(now) - Date.parse(approval.answeredAt) > this.ttlMs) {
      approvalStore.finishApprovalExecution(this.db, approval.id, "skipped", now);
      const skipped = approvalStore.getApproval(this.db, approval.id) ?? approval;
      this.emitApproval("approval.updated", skipped);
      return { approval: skipped, output: OLD_APPROVAL_OUTPUT };
    }
    let result: ConnectorCallResult;
    try {
      result = await this.connectors.runApproved(
        {
          connectorId: approval.connectorId,
          toolName: approval.toolName,
          args: approval.arguments,
          connectionHash: approval.connectionHash,
        },
        signal,
      );
    } catch {
      result = {
        valid: true,
        ok: false,
        output: "error: the connector could not be reached: The connector failed.",
        uncertain: true,
      };
    }
    const finishedAt = this.nowIso();
    const execution: ApprovalExecution = result.ok
      ? "succeeded"
      : signal.aborted || result.uncertain === true
        ? "unknown"
        : "failed";
    approvalStore.finishApprovalExecution(this.db, approval.id, execution, finishedAt);
    const final = approvalStore.getApproval(this.db, approval.id) ?? approval;
    this.emitApproval("approval.updated", final);
    const output = result.uncertain === true ? `${result.output}${UNCERTAIN_NOTE}` : result.output;
    return { approval: final, output };
  }

  /** Marks executions interrupted by a restart or shutdown as unknown. */
  interruptRunningExecutions(): void {
    const running = approvalStore.listRunningExecutionApprovals(this.db);
    if (running.length === 0) return;
    const now = this.nowIso();
    const updated: Approval[] = [];
    for (const approval of running) {
      approvalStore.markApprovalExecutionUnknown(this.db, approval.id, now);
      const final = approvalStore.getApproval(this.db, approval.id);
      if (final !== null) updated.push(final);
    }
    for (const approval of updated) this.emitApproval("approval.updated", approval);
  }

  private insertRecordLine(
    db: Database,
    approval: Approval,
    options: {
      readonly state: "approved" | "denied";
      readonly answeredAt?: string | undefined;
      readonly outcome?: "expired" | undefined;
      readonly choice?: string | undefined;
    },
  ): void {
    if (approval.chatId === null) return;
    let turnId = approval.turnId;
    if (turnId === null || turnsStore.getTurn(db, turnId) === null) {
      const latest = turnsStore.latestTurn(db, approval.chatId);
      if (latest === null) return;
      turnId = latest.id;
    }
    const block: MessageBlock = {
      type: "approval",
      approvalId: approval.id,
      title: plainTitle(approval.title),
      state: options.state,
      ...(options.answeredAt === undefined ? {} : { answeredAt: options.answeredAt }),
      ...(options.outcome === undefined ? {} : { outcome: options.outcome }),
      ...(options.choice === undefined ? {} : { choice: options.choice }),
    };
    const at = options.answeredAt ?? this.nowIso();
    messagesStore.insertMessage(db, {
      chatId: approval.chatId,
      turnId,
      role: "assistant",
      visibility: "visible",
      status: "complete",
      blocks: [block],
    });
    chatsStore.touchChat(db, approval.chatId, at);
  }

  private createChatTask(db: Database, approval: Approval, chosenLabel: string | null, now: string): Task {
    let userText = "";
    if (approval.turnId !== null) {
      const message = messagesStore.getTurnUserMessage(db, approval.turnId);
      if (message !== null) userText = wellFormedSlice(userTextFromBlocks(message.blocks), CHAT_CONTEXT_MAX);
    }
    const context =
      approval.kind === "choice"
        ? `In the chat you asked the user to choose between the options below, and they chose: ${chosenLabel ?? ""}. Continue the request with the chosen option. Finish with a short message for the chat that says what happened, in one to three sentences. Do not start other work unless the user's request needs this result.`
        : "In the chat you asked the user before doing the action below, and they said yes. Its result follows. Finish with a short message for the chat that says what happened, in one to three sentences. Do not start other work unless the user's request needs this result.";
    const prompt = userText === "" ? context : `${userText}\n\n${context}`;
    const title = plainTitle(approval.title) || "Continue";
    const task = taskStore.insertTask(db, {
      botId: approval.botId,
      chatId: approval.chatId,
      title,
      prompt,
    });
    approvalStore.setApprovalTaskId(db, approval.id, task.id);
    const call = { id: approval.callId, name: approval.callName, arguments: approval.callArguments };
    const state: CheckpointState = {
      version: 1,
      transcript: [
        { role: "user", text: `${title}\n\n${prompt}` },
        { role: "assistant", text: "", toolCalls: [call] },
      ],
      steps: 0,
      nudged: false,
      reply: { text: "", calls: [call], outputs: [], index: 0 },
    };
    approvalStore.putCheckpoint(db, {
      taskId: task.id,
      approvalId: approval.id,
      state: checkpointToJson(state),
      updatedAt: now,
    });
    return task;
  }
}

