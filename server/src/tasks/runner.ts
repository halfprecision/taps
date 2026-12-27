import type { Database } from "bun:sqlite";
import { ApiError } from "../api/errors.ts";
import type { Approval } from "../domain/approvals.ts";
import { toApprovalView } from "../domain/approvals.ts";
import type { JsonObject } from "../domain/blocks.ts";
import {
  cutTaskText,
  isFinished,
  MAX_TASK_RESULT_LENGTH,
  MAX_TASK_SUMMARY_LENGTH,
  toTaskListItem,
  type Task,
} from "../domain/tasks.ts";
import type { ProviderRegistry } from "../providers/registry.ts";
import {
  ProviderError,
  type FinishReason,
  type ProviderDriver,
  type ProviderMessage,
  type ProviderRequest,
  type ProviderEvent,
} from "../providers/types.ts";
import * as bots from "../store/bots.ts";
import * as approvalStore from "../store/approvals.ts";
import * as chatsStore from "../store/chats.ts";
import * as messagesStore from "../store/messages.ts";
import * as taskStore from "../store/tasks.ts";
import * as turnsStore from "../store/turns.ts";
import { EMPTY_TOOLSET, type ConnectorToolset } from "../mcp/manager.ts";
import { memoryPrompt } from "../turns/memory-prompt.ts";
import { isMemoryTool, MEMORY_TOOLS, runMemoryTool } from "../turns/memory-tools.ts";
import { isPageTool, PAGE_TOOLS, runPageTool } from "../turns/page-tools.ts";
import { raceWithSignal } from "../turns/runner.ts";
import { isWebTool, runWebTool, WEB_TOOLS } from "../turns/web-tools.ts";
import { BROWSER_TOOLS, isBrowserTool, runBrowserTool } from "../turns/browser-tools.ts";
import type { SandboxManager } from "../sandbox/manager.ts";
import { WebService } from "../web/service.ts";
import {
  ASK_CHOICE_TOOL,
  ASK_CHOICE_TOOL_NAME,
  parseAskChoice,
} from "../approvals/choice-tool.ts";
import {
  parseCheckpointState,
  type CheckpointCall,
  type CheckpointState,
} from "../approvals/checkpoint.ts";
import {
  DENIED_ACTION_OUTPUT,
  DENIED_CHOICE_OUTPUT,
  PENDING_CAP_OUTPUT,
  type ApprovalService,
  type BeginAnswerResult,
} from "../approvals/service.ts";
import type { TaskEvents } from "./events.ts";
import {
  FINISH_TASK_TOOL,
  FINISH_TASK_TOOL_NAME,
  parseFinishTask,
  parseReportProgress,
  REPORT_PROGRESS_TOOL,
  REPORT_PROGRESS_TOOL_NAME,
  taskSystemPrompt,
} from "./task-prompt.ts";

export const DEFAULT_TASK_CONCURRENCY = 2;
export const MAX_TASK_STEPS = 16;
const MAX_ARGUMENTS_LENGTH = 256 * 1024;
const NUDGE_TEXT = "You have not finished the task yet. Call finish_task with the result.";
const FINISH_WAITING_ERROR =
  "error: an action was waiting for an answer, so the task is not finished. Look at the results and call finish_task again.";
const CHAT_MESSAGE_MAX = 32_000;

export interface CreateTaskInput {
  readonly botId: string;
  readonly chatId?: string | null | undefined;
  readonly routineId?: string | null | undefined;
  readonly title: string;
  readonly prompt: string;
}

interface ActiveRun {
  readonly controller: AbortController;
  done: Promise<void>;
  providerId: string | null;
}

interface CollectedCall {
  readonly index: number;
  readonly id: string;
  readonly name: string;
  arguments: string;
  ended: boolean;
  extra?: JsonObject | undefined;
}

interface RunningReply {
  readonly text: string;
  readonly calls: readonly CheckpointCall[];
  outputs: string[];
  readonly nextIndex: number;
  readonly hadWaiting: boolean;
  readonly restored: boolean;
}

type ReplyOutcome =
  | { readonly kind: "aborted" }
  | { readonly kind: "error"; readonly error: unknown }
  | {
      readonly kind: "finished";
      readonly reason: FinishReason;
      readonly text: string;
      readonly calls: CollectedCall[];
    };

function defaultSummary(result: string): string {
  return cutTaskText(result.replace(/\s+/g, " ").trim(), MAX_TASK_SUMMARY_LENGTH);
}

function assistantMessage(text: string, calls: readonly CheckpointCall[]): ProviderMessage {
  return {
    role: "assistant",
    text,
    toolCalls: calls.map((call) => ({
      id: call.id,
      name: call.name,
      arguments: call.arguments,
      ...(call.extra === undefined ? {} : { extra: call.extra }),
    })),
  };
}

export class TaskRunner {
  private readonly db: Database;
  private readonly providers: ProviderRegistry;
  private readonly events: TaskEvents;
  private readonly concurrency: number;
  private readonly maxSteps: number;
  private readonly connectors: { prepare(signal: AbortSignal): Promise<ConnectorToolset> } | undefined;
  private readonly approvals: ApprovalService | null;
  private readonly web: WebService;
  private readonly sandbox: SandboxManager | undefined;
  private readonly active = new Map<string, ActiveRun>();
  private shuttingDown = false;
  private shutdownPromise: Promise<void> | null = null;
  private pumping = false;

  constructor(options: {
    db: Database;
    providers: ProviderRegistry;
    events: TaskEvents;
    concurrency?: number | undefined;
    maxSteps?: number | undefined;
    connectors?: { prepare(signal: AbortSignal): Promise<ConnectorToolset> } | undefined;
    approvals?: ApprovalService | null | undefined;
    web?: WebService | undefined;
    sandbox?: SandboxManager | undefined;
  }) {
    this.db = options.db;
    this.providers = options.providers;
    this.events = options.events;
    this.concurrency = options.concurrency ?? DEFAULT_TASK_CONCURRENCY;
    this.maxSteps = options.maxSteps ?? MAX_TASK_STEPS;
    this.connectors = options.connectors;
    this.approvals = options.approvals ?? null;
    this.web = options.web ?? new WebService();
    this.sandbox = options.sandbox;
  }

  get isShuttingDown(): boolean {
    return this.shuttingDown;
  }

  wake(): void {
    this.pump();
  }

  create(input: CreateTaskInput): Task {
    if (this.shuttingDown) {
      throw new ApiError(503, "shutting_down", "The server is shutting down.");
    }
    const task = taskStore.insertTask(this.db, {
      botId: input.botId,
      chatId: input.chatId ?? null,
      routineId: input.routineId ?? null,
      title: input.title,
      prompt: input.prompt,
    });
    this.notifyCreated(task);
    return task;
  }

  /** Emits a task created outside this runner (for example by a routine) and wakes the pump. */
  notifyCreated(task: Task): void {
    this.events.emit({ type: "task.created", task: toTaskListItem(task) });
    queueMicrotask(() => this.pump());
  }

  cancel(id: string): Task | null {
    const existing = taskStore.getTask(this.db, id);
    if (existing === null) return null;
    if (isFinished(existing.status)) {
      throw new ApiError(409, "task_finished", "The task has already finished.");
    }
    const affectedIds = approvalStore.listTaskApprovalsForCancel(this.db, id).map((approval) => approval.id);
    const canceled = taskStore.cancelTask(this.db, id);
    if (canceled === null) {
      const latest = taskStore.getTask(this.db, id);
      if (latest === null) return null;
      if (isFinished(latest.status)) {
        throw new ApiError(409, "task_finished", "The task has already finished.");
      }
      return null;
    }
    this.postChatApprovalSummary(canceled.id, "canceled");
    this.events.emit({ type: "task.canceled", task: toTaskListItem(canceled) });
    for (const approvalId of affectedIds) {
      const approval = approvalStore.getApproval(this.db, approvalId);
      if (approval !== null) {
        this.events.emit({ type: "approval.updated", approval: toApprovalView(approval) });
      }
    }
    this.active.get(id)?.controller.abort();
    return canceled;
  }

  remove(id: string): boolean {
    const existing = taskStore.getTask(this.db, id);
    if (existing === null) return false;
    if (!isFinished(existing.status)) {
      throw new ApiError(409, "task_active", "The task has not finished. Cancel it first.");
    }
    const removed = taskStore.removeTask(this.db, id);
    if (removed) {
      this.events.emit({
        type: "task.deleted",
        taskId: existing.id,
        botId: existing.botId,
        chatId: existing.chatId,
      });
    }
    return removed;
  }

  usesProvider(id: string): boolean {
    for (const run of this.active.values()) {
      if (run.providerId === id) return true;
    }
    return false;
  }

  /** Resumes tasks that still have a checkpoint; fails the rest of the running ones. */
  recover(): void {
    const requeued = taskStore.requeueRunningTasksWithCheckpoint(this.db);
    for (const task of requeued) {
      this.events.emit({ type: "task.updated", task: toTaskListItem(task) });
    }
    this.approvals?.interruptRunningExecutions();
    const failed = taskStore.failRunningTasks(
      this.db,
      "interrupted",
      "The server restarted while the task was running.",
    );
    for (const task of failed) {
      this.postChatApprovalSummary(task.id, "failed");
      this.events.emit({ type: "task.failed", task: toTaskListItem(task) });
    }
    this.pump();
  }

  /** Refuses new tasks, fails and aborts running ones, waits for them, then closes events. */
  shutdown(): Promise<void> {
    if (this.shutdownPromise !== null) return this.shutdownPromise;
    this.shuttingDown = true;
    try {
      const requeued = taskStore.requeueRunningTasksWithCheckpoint(this.db);
      for (const task of requeued) {
        this.events.emit({ type: "task.updated", task: toTaskListItem(task) });
      }
      this.approvals?.interruptRunningExecutions();
      const failed = taskStore.failRunningTasks(
        this.db,
        "interrupted",
        "The server stopped while the task was running.",
      );
      for (const task of failed) {
        this.postChatApprovalSummary(task.id, "failed");
        this.events.emit({ type: "task.failed", task: toTaskListItem(task) });
      }
    } catch (error) {
      console.error("could not fail running tasks", error);
    }
    for (const active of this.active.values()) {
      active.controller.abort();
    }
    const pending = [...this.active.values()].map((active) => active.done);
    this.shutdownPromise = Promise.all(pending)
      .then(() => {})
      .finally(() => {
        this.events.close();
      });
    return this.shutdownPromise;
  }

  private pump(): void {
    if (this.shuttingDown) return;
    if (this.pumping) return;
    this.pumping = true;
    try {
      while (!this.shuttingDown && this.active.size < this.concurrency) {
        let task: Task | null;
        try {
          task = taskStore.claimNextQueuedTask(this.db);
        } catch (error) {
          console.error("task pump failed", error);
          return;
        }
        if (task === null) return;
        this.events.emit({ type: "task.updated", task: toTaskListItem(task) });
        this.startRun(task);
      }
    } finally {
      this.pumping = false;
    }
  }

  private startRun(task: Task): void {
    const controller = new AbortController();
    const active: ActiveRun = { controller, done: Promise.resolve(), providerId: null };
    this.active.set(task.id, active);
    active.done = this.runTask(task, controller.signal, active)
      .catch((error: unknown) => {
        console.error("task runner crashed", error);
      })
      .finally(() => {
        this.active.delete(task.id);
        this.pump();
      });
  }

  private async resolveCheckpointAnswer(
    begin: BeginAnswerResult,
    signal: AbortSignal,
  ): Promise<string | null> {
    const approval = begin.approval;
    if (approval.kind === "choice") {
      if (approval.status === "approved" && approval.selectedOptionId !== null) {
        const option = approval.options.find((item) => item.id === approval.selectedOptionId);
        const label = option?.label ?? approval.selectedOptionId;
        return `The user chose: ${label} (option ${approval.selectedOptionId}).`;
      }
      return DENIED_CHOICE_OUTPUT;
    }
    if (approval.status === "denied") return DENIED_ACTION_OUTPUT;
    if (approval.status === "approved" && this.approvals !== null) {
      if (!begin.run) return "error: the action was not done";
      const result = await this.approvals.execute(approval, signal);
      if (signal.aborted) return null;
      return result.output;
    }
    return "error: this approval is no longer open, so this was not done";
  }

  private saveCheckpoint(
    task: Task,
    reply: RunningReply,
    index: number,
    transcript: readonly ProviderMessage[],
    steps: number,
    nudged: boolean,
    finishedCandidateIndex: number | null,
    call: CheckpointCall,
    request?: Parameters<ApprovalService["requestForTask"]>[0]["request"],
    choice?: Parameters<ApprovalService["requestForTask"]>[0]["choice"],
  ): Approval | null {
    if (this.approvals === null) return null;
    if (finishedCandidateIndex !== null) {
      reply.outputs[finishedCandidateIndex] = FINISH_WAITING_ERROR;
    }
    const checkpointTranscript: ProviderMessage[] = reply.restored
      ? [...transcript]
      : [...transcript, assistantMessage(reply.text, reply.calls)];
    const checkpoint: CheckpointState = {
      version: 1,
      transcript: checkpointTranscript,
      steps,
      nudged,
      reply: { text: reply.text, calls: reply.calls, outputs: [...reply.outputs], index },
    };
    return this.approvals.requestForTask({
      task,
      call: { id: call.id, name: call.name, arguments: call.arguments },
      ...(request === undefined ? {} : { request }),
      ...(choice === undefined ? {} : { choice }),
      checkpoint,
    });
  }

  private async runTask(task: Task, signal: AbortSignal, active: ActiveRun): Promise<void> {
    let transcript: ProviderMessage[] = [{ role: "user", text: `${task.title}\n\n${task.prompt}` }];
    let steps = 0;
    let nudged = false;
    let pendingReply: RunningReply | null = null;
    try {
      // Loaded when the run starts, so changes made while the task was queued apply.
      const bot = bots.getBot(this.db, task.botId);
      if (bot === null) return;
      active.providerId = bot.provider;
      const rawCheckpoint = approvalStore.getCheckpoint(this.db, task.id);
      let parsedCheckpoint = null;
      if (rawCheckpoint !== null) {
        parsedCheckpoint = parseCheckpointState(rawCheckpoint.stateJson);
        if (parsedCheckpoint === null || this.approvals === null) {
          const affected = approvalStore.listTaskApprovalsForCancel(this.db, task.id).map((item) => item.id);
          approvalStore.skipReadyApprovalsForTask(this.db, task.id);
          approvalStore.deleteCheckpoint(this.db, task.id);
          this.fail(task, "internal_error", "The task failed because of an internal error.");
          for (const approvalId of affected) {
            const approval = approvalStore.getApproval(this.db, approvalId);
            if (approval !== null) {
              this.events.emit({ type: "approval.updated", approval: toApprovalView(approval) });
            }
          }
          return;
        }
      }
      const toolset = this.connectors === undefined ? EMPTY_TOOLSET : await this.connectors.prepare(signal);
      if (parsedCheckpoint !== null && this.approvals !== null) {
        transcript = [...parsedCheckpoint.transcript];
        steps = parsedCheckpoint.steps;
        nudged = parsedCheckpoint.nudged;
        // Still safe to resume later: the answer is only used up once the run really continues.
        if (signal.aborted) return;
        const begin = this.approvals.beginAnswer(task.id);
        if (begin === null) {
          this.fail(task, "internal_error", "The task failed because of an internal error.");
          return;
        }
        const answer = await this.resolveCheckpointAnswer(begin, signal);
        if (answer === null) return;
        const outputs = [...parsedCheckpoint.reply.outputs, answer];
        pendingReply = {
          text: parsedCheckpoint.reply.text,
          calls: parsedCheckpoint.reply.calls,
          outputs,
          nextIndex: parsedCheckpoint.reply.index + 1,
          hadWaiting: true,
          restored: true,
        };
      }

      const processReply = async (
        reply: RunningReply,
      ): Promise<"done" | "finished" | "waiting" | "stopped"> => {
        let finishedCandidate: { index: number; result: string; summary: string | null } | null = null;
        for (let index = reply.nextIndex; index < reply.calls.length; index += 1) {
          if (signal.aborted) return "stopped";
          const call = reply.calls[index];
          if (call === undefined) return "stopped";
          let output: string;
          if (toolset.has(call.name)) {
            const result = await toolset.call(call.name, call.arguments, signal);
            if (signal.aborted) return "stopped";
            if (result.approval !== undefined) {
              if (this.approvals === null) {
                output = result.output;
              } else {
                const approval = this.saveCheckpoint(
                  task,
                  reply,
                  index,
                  transcript,
                  steps,
                  nudged,
                  finishedCandidate?.index ?? null,
                  call,
                  result.approval,
                );
                if (approval !== null) return "waiting";
                const current = taskStore.getTask(this.db, task.id);
                if (current === null || current.status !== "running") return "stopped";
                output = PENDING_CAP_OUTPUT;
              }
            } else {
              output = result.output;
            }
          } else if (isWebTool(call.name)) {
            if (signal.aborted) return "stopped";
            const result = await runWebTool(this.web, call.name, call.arguments, signal);
            if (signal.aborted) return "stopped";
            output = result.output;
          } else if (this.sandbox?.enabled === true && isBrowserTool(call.name)) {
            if (signal.aborted) return "stopped";
            const result = await runBrowserTool(this.sandbox, call.name, call.arguments, signal);
            if (signal.aborted) return "stopped";
            output = result.output;
          } else if (call.name === FINISH_TASK_TOOL_NAME) {
            const parsed = parseFinishTask(call.arguments);
            if (!parsed.ok) {
              output = `error: ${parsed.reason}`;
            } else if (reply.hadWaiting) {
              output = FINISH_WAITING_ERROR;
            } else {
              if (finishedCandidate === null) {
                finishedCandidate = { index, result: parsed.value.result, summary: parsed.value.summary };
              }
              output = "finished";
            }
          } else if (call.name === ASK_CHOICE_TOOL_NAME && this.approvals !== null) {
            const parsed = parseAskChoice(call.arguments);
            if (!parsed.ok) {
              output = `error: ${parsed.reason}`;
            } else {
              const approval = this.saveCheckpoint(
                task,
                reply,
                index,
                transcript,
                steps,
                nudged,
                finishedCandidate?.index ?? null,
                call,
                undefined,
                parsed.value,
              );
              if (approval !== null) return "waiting";
              const current = taskStore.getTask(this.db, task.id);
              if (current === null || current.status !== "running") return "stopped";
              output = PENDING_CAP_OUTPUT;
            }
          } else {
            const result = this.runTool(task, bot.id, call, (resultText, summary) => {
              if (finishedCandidate === null) {
                finishedCandidate = { index, result: resultText, summary };
              }
            });
            if (result === null) return "stopped";
            output = result;
          }
          if (signal.aborted) return "stopped";
          reply.outputs.push(output);
        }
        if (finishedCandidate !== null) {
          this.complete(task, finishedCandidate.result, finishedCandidate.summary);
          return "finished";
        }
        if (!reply.restored) transcript.push(assistantMessage(reply.text, reply.calls));
        for (let index = 0; index < reply.calls.length; index += 1) {
          const call = reply.calls[index];
          if (call === undefined) continue;
          transcript.push({ role: "tool", callId: call.id, output: reply.outputs[index] ?? "" });
        }
        return "done";
      };

      while (true) {
        if (signal.aborted) return;
        if (pendingReply !== null) {
          const reply = pendingReply;
          pendingReply = null;
          const result = await processReply(reply);
          if (result !== "done") return;
          continue;
        }
        if (steps >= this.maxSteps) {
          this.fail(task, "step_limit", "The task reached its step limit.");
          return;
        }
        steps += 1;
        const provider = this.providers.get(bot.provider);
        if (provider === undefined) {
          this.fail(task, "provider_not_configured", "The bot's provider is not configured.");
          return;
        }
        const request: ProviderRequest = {
          model: bot.model,
          // Rebuilt every step so a memory written in an earlier step reaches the next prompt.
          system: `${taskSystemPrompt(bot, this.approvals !== null, this.sandbox?.enabled === true)}\n\n${memoryPrompt(this.db, bot.id, {
            query: `${task.title} ${task.prompt}`,
            chatId: task.chatId ?? undefined,
          })}`,
          messages: [...transcript],
          tools: [
            REPORT_PROGRESS_TOOL,
            FINISH_TASK_TOOL,
            ...MEMORY_TOOLS,
            ...PAGE_TOOLS,
            ...WEB_TOOLS,
            ...(this.sandbox?.enabled === true ? BROWSER_TOOLS : []),
            ...(this.approvals === null ? [] : [ASK_CHOICE_TOOL]),
            ...toolset.definitions,
          ],
        };
        const outcome = await this.readReply(provider, request, signal);
        if (outcome.kind === "aborted") return;
        if (outcome.kind === "error") throw outcome.error;

        if (outcome.reason === "content_filter") {
          this.fail(task, "content_filtered", "The provider filtered its output.");
          return;
        }
        const unfinished = outcome.calls.some((call) => !call.ended);
        if (outcome.reason === "length" && (unfinished || outcome.calls.length === 0)) {
          this.fail(task, "output_truncated", "The provider output was cut off.");
          return;
        }
        if (unfinished) {
          throw new ProviderError("provider_protocol", "The provider did not finish a tool call.");
        }
        if (outcome.calls.length === 0) {
          if (/\S/.test(outcome.text)) {
            this.complete(task, outcome.text, null);
            return;
          }
          if (!nudged) {
            nudged = true;
            transcript.push({ role: "user", text: NUDGE_TEXT });
            continue;
          }
          this.fail(task, "no_reply", "The model finished without a result.");
          return;
        }
        const calls: CheckpointCall[] = outcome.calls.map((call) => ({
          id: call.id,
          name: call.name,
          arguments: call.arguments,
          ...(call.extra === undefined ? {} : { extra: call.extra }),
        }));
        pendingReply = {
          text: outcome.text,
          calls,
          outputs: [],
          nextIndex: 0,
          hadWaiting: false,
          restored: false,
        };
      }
    } catch (error) {
      if (signal.aborted) return;
      if (error instanceof ProviderError) {
        this.fail(task, error.code, error.message);
      } else {
        console.error("task failed with an unexpected error", error);
        this.fail(task, "internal_error", "The task failed because of an internal error.");
      }
    }
  }

  /** Runs one task tool call. Returns null when the task is no longer running. */
  private runTool(
    task: Task,
    botId: string,
    call: { readonly id: string; readonly name: string; readonly arguments: string },
    onFinish: (result: string, summary: string | null) => void,
  ): string | null {
    if (call.name === REPORT_PROGRESS_TOOL_NAME) {
      const parsed = parseReportProgress(call.arguments);
      if (!parsed.ok) return `error: ${parsed.reason}`;
      const event = taskStore.addTaskProgress(this.db, task.id, parsed.value.text);
      if (event === null) return null;
      const current = taskStore.getTask(this.db, task.id);
      this.events.emit({
        type: "task.progress",
        taskId: task.id,
        botId: task.botId,
        chatId: current?.chatId ?? task.chatId,
        event,
      });
      return "noted";
    }
    if (call.name === FINISH_TASK_TOOL_NAME) {
      const parsed = parseFinishTask(call.arguments);
      if (!parsed.ok) return `error: ${parsed.reason}`;
      onFinish(parsed.value.result, parsed.value.summary);
      return "finished";
    }
    if (isMemoryTool(call.name)) {
      try {
        return this.db.transaction(() => runMemoryTool(this.db, botId, call.name, call.arguments))().output;
      } catch (error) {
        console.error(error);
        return "error: the memory could not be used right now";
      }
    }
    if (isPageTool(call.name)) {
      try {
        return this.db.transaction(() => {
          const current = taskStore.getTask(this.db, task.id);
          return runPageTool(this.db, { botId, chatId: current?.chatId ?? null }, call.name, call.arguments);
        })().output;
      } catch (error) {
        console.error(error);
        return "error: pages could not be used right now";
      }
    }
    return `error: unknown tool "${call.name}"`;
  }

  /** Posts the closing chat message of a task that the approval service ended. */
  postTaskEnd(taskId: string, status: "failed" | "canceled"): void {
    this.postChatApprovalSummary(taskId, status);
  }

  private postChatApprovalSummary(taskId: string, status: "completed" | "failed" | "canceled", result?: string): void {
    const approval = approvalStore.getChatApprovalForTask(this.db, taskId);
    if (approval === null || approval.chatId === null) return;
    let turnId = approval.turnId;
    if (turnId === null || turnsStore.getTurn(this.db, turnId) === null) {
      const latest = turnsStore.latestTurn(this.db, approval.chatId);
      if (latest === null) return;
      turnId = latest.id;
    }
    let text: string;
    if (status === "completed") {
      text = cutTaskText(result ?? "", CHAT_MESSAGE_MAX);
    } else if (approval.execution === "succeeded") {
      text = "The action was done, but I couldn't write a summary.";
    } else if (approval.execution === "failed") {
      text = "The action didn't work.";
    } else if (approval.execution === "unknown" || approval.execution === "running") {
      text = "The action was interrupted. Check whether it was done before you try again.";
    } else {
      text = "The action was not done.";
    }
    const now = new Date().toISOString();
    messagesStore.insertMessage(this.db, {
      chatId: approval.chatId,
      turnId,
      role: "assistant",
      visibility: "visible",
      status: "complete",
      blocks: [{ type: "text", text }],
    });
    chatsStore.touchChat(this.db, approval.chatId, now);
  }

  private complete(task: Task, rawResult: string, summary: string | null): void {
    const result = cutTaskText(rawResult, MAX_TASK_RESULT_LENGTH);
    const updated = taskStore.completeTask(this.db, task.id, {
      summary: summary ?? defaultSummary(rawResult),
      result,
    });
    if (updated !== null) {
      this.postChatApprovalSummary(updated.id, "completed", rawResult);
      this.events.emit({ type: "task.completed", task: toTaskListItem(updated) });
    }
  }

  private fail(task: Task, code: string, message: string): void {
    try {
      const updated = taskStore.failTask(this.db, task.id, code, message);
      if (updated !== null) {
        this.postChatApprovalSummary(updated.id, "failed");
        this.events.emit({ type: "task.failed", task: toTaskListItem(updated) });
      }
    } catch (error) {
      console.error("could not fail the task", error);
    }
  }

  /** Reads a whole provider reply before any tool runs, then reports protocol or abort errors. */
  private async readReply(
    provider: ProviderDriver,
    request: ProviderRequest,
    signal: AbortSignal,
  ): Promise<ReplyOutcome> {
    const calls = new Map<number, CollectedCall>();
    let text = "";
    let finishReason: FinishReason | null = null;
    const iterator = provider.stream(request, signal)[Symbol.asyncIterator]();
    try {
      while (true) {
        const raced = await raceWithSignal(iterator.next(), signal);
        if (raced.kind === "aborted") return { kind: "aborted" };
        if (raced.kind === "error") {
          if (signal.aborted) return { kind: "aborted" };
          return { kind: "error", error: raced.error };
        }
        if (signal.aborted) return { kind: "aborted" };
        const result = raced.value;
        if (result.done) break;
        const event: ProviderEvent = result.value;
        if (event.type === "finish") {
          finishReason = event.reason;
          break;
        }
        this.handleProviderEvent(calls, event, (delta) => {
          text += delta;
        });
      }
    } finally {
      // Do not wait for the driver to wind down; late rejections are swallowed.
      try {
        void iterator.return?.().catch(() => {});
      } catch {
        // Ignore: the iterator may already be closed.
      }
    }
    if (finishReason === null) {
      return {
        kind: "error",
        error: new ProviderError("provider_protocol", "The provider stream ended before it finished."),
      };
    }
    return {
      kind: "finished",
      reason: finishReason,
      text,
      calls: [...calls.values()].sort((a, b) => a.index - b.index),
    };
  }

  private handleProviderEvent(
    calls: Map<number, CollectedCall>,
    event: ProviderEvent,
    addText: (text: string) => void,
  ): void {
    switch (event.type) {
      case "text_delta":
        addText(event.text);
        return;
      case "tool_call_start":
        if (calls.has(event.index)) {
          throw new ProviderError("provider_protocol", "The provider started a tool call twice.");
        }
        calls.set(event.index, {
          index: event.index,
          id: event.id,
          name: event.name,
          arguments: "",
          ended: false,
        });
        return;
      case "tool_call_delta": {
        const call = calls.get(event.index);
        if (call === undefined) {
          throw new ProviderError("provider_protocol", "The provider sent a fragment for an unknown tool call.");
        }
        call.arguments += event.argumentsDelta;
        if (call.arguments.length > MAX_ARGUMENTS_LENGTH) {
          throw new ProviderError("provider_protocol", "The provider sent tool call arguments that are too long.");
        }
        return;
      }
      case "tool_call_end": {
        const call = calls.get(event.index);
        if (call === undefined) {
          throw new ProviderError("provider_protocol", "The provider ended an unknown tool call.");
        }
        call.ended = true;
        if (event.extra !== undefined) call.extra = event.extra;
        return;
      }
      case "finish":
        return;
    }
  }
}
