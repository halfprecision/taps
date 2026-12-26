import type { Database } from "bun:sqlite";
import { ApiError } from "../api/errors.ts";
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
  type ProviderRequest,
  type ProviderMessage,
  type ProviderEvent,
} from "../providers/types.ts";
import * as bots from "../store/bots.ts";
import * as taskStore from "../store/tasks.ts";
import { EMPTY_TOOLSET, type ConnectorToolset } from "../mcp/manager.ts";
import { memoryPrompt } from "../turns/memory-prompt.ts";
import { isMemoryTool, MEMORY_TOOLS, runMemoryTool } from "../turns/memory-tools.ts";
import { isPageTool, PAGE_TOOLS, runPageTool } from "../turns/page-tools.ts";
import { raceWithSignal } from "../turns/runner.ts";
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

export interface CreateTaskInput {
  readonly botId: string;
  readonly chatId?: string | null | undefined;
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

export class TaskRunner {
  private readonly db: Database;
  private readonly providers: ProviderRegistry;
  private readonly events: TaskEvents;
  private readonly concurrency: number;
  private readonly maxSteps: number;
  private readonly connectors: { prepare(signal: AbortSignal): Promise<ConnectorToolset> } | undefined;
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
  }) {
    this.db = options.db;
    this.providers = options.providers;
    this.events = options.events;
    this.concurrency = options.concurrency ?? DEFAULT_TASK_CONCURRENCY;
    this.maxSteps = options.maxSteps ?? MAX_TASK_STEPS;
    this.connectors = options.connectors;
  }

  get isShuttingDown(): boolean {
    return this.shuttingDown;
  }

  create(input: CreateTaskInput): Task {
    if (this.shuttingDown) {
      throw new ApiError(503, "shutting_down", "The server is shutting down.");
    }
    const task = taskStore.insertTask(this.db, {
      botId: input.botId,
      chatId: input.chatId ?? null,
      title: input.title,
      prompt: input.prompt,
    });
    this.events.emit({ type: "task.created", task: toTaskListItem(task) });
    queueMicrotask(() => this.pump());
    return task;
  }

  cancel(id: string): Task | null {
    const existing = taskStore.getTask(this.db, id);
    if (existing === null) return null;
    if (isFinished(existing.status)) {
      throw new ApiError(409, "task_finished", "The task has already finished.");
    }
    const canceled = taskStore.cancelTask(this.db, id);
    if (canceled === null) {
      const latest = taskStore.getTask(this.db, id);
      if (latest === null) return null;
      if (isFinished(latest.status)) {
        throw new ApiError(409, "task_finished", "The task has already finished.");
      }
      return null;
    }
    this.events.emit({ type: "task.canceled", task: toTaskListItem(canceled) });
    this.active.get(id)?.controller.abort();
    return canceled;
  }

  remove(id: string): boolean {
    const existing = taskStore.getTask(this.db, id);
    if (existing === null) return false;
    if (!isFinished(existing.status)) {
      throw new ApiError(409, "task_active", "The task has not finished. Cancel it first.");
    }
    return taskStore.removeTask(this.db, id);
  }

  usesProvider(id: string): boolean {
    for (const run of this.active.values()) {
      if (run.providerId === id) return true;
    }
    return false;
  }

  /** Fails tasks left running by a previous process; they are never re-run. Queued tasks resume. */
  recover(): void {
    const failed = taskStore.failRunningTasks(
      this.db,
      "interrupted",
      "The server restarted while the task was running.",
    );
    for (const task of failed) {
      this.events.emit({ type: "task.failed", task: toTaskListItem(task) });
    }
    this.pump();
  }

  /** Refuses new tasks, fails and aborts running ones, waits for them, then closes events. */
  shutdown(): Promise<void> {
    if (this.shutdownPromise !== null) return this.shutdownPromise;
    this.shuttingDown = true;
    try {
      const failed = taskStore.failRunningTasks(
        this.db,
        "interrupted",
        "The server stopped while the task was running.",
      );
      for (const task of failed) {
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

  private async runTask(task: Task, signal: AbortSignal, active: ActiveRun): Promise<void> {
    const transcript: ProviderMessage[] = [{ role: "user", text: `${task.title}\n\n${task.prompt}` }];
    let steps = 0;
    let nudged = false;
    try {
      // Loaded when the run starts, so changes made while the task was queued apply.
      const bot = bots.getBot(this.db, task.botId);
      if (bot === null) return;
      active.providerId = bot.provider;
      const toolset = this.connectors === undefined ? EMPTY_TOOLSET : await this.connectors.prepare(signal);
      while (true) {
        if (signal.aborted) return;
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
          system: `${taskSystemPrompt(bot)}\n\n${memoryPrompt(this.db, bot.id)}`,
          messages: [...transcript],
          tools: [REPORT_PROGRESS_TOOL, FINISH_TASK_TOOL, ...MEMORY_TOOLS, ...PAGE_TOOLS, ...toolset.definitions],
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

        let finishedCall: { readonly result: string; readonly summary: string | null } | null = null;
        const outputs: ProviderMessage[] = [];
        for (const call of outcome.calls) {
          if (signal.aborted) return;
          let output: string | null;
          if (toolset.has(call.name)) {
            const result = await toolset.call(call.name, call.arguments, signal);
            if (signal.aborted) return;
            output = result.output;
          } else {
            output = this.runTool(task, bot.id, call, (result, summary) => {
              if (finishedCall === null) finishedCall = { result, summary };
            });
          }
          if (output === null) return;
          outputs.push({ role: "tool", callId: call.id, output });
        }
        if (finishedCall !== null) {
          const chosen: { readonly result: string; readonly summary: string | null } = finishedCall;
          this.complete(task, chosen.result, chosen.summary);
          return;
        }
        transcript.push(
          {
            role: "assistant",
            text: outcome.text,
            toolCalls: outcome.calls.map((call) => ({
              id: call.id,
              name: call.name,
              arguments: call.arguments,
              ...(call.extra === undefined ? {} : { extra: call.extra }),
            })),
          },
          ...outputs,
        );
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
    call: CollectedCall,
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

  private complete(task: Task, rawResult: string, summary: string | null): void {
    const result = cutTaskText(rawResult, MAX_TASK_RESULT_LENGTH);
    const updated = taskStore.completeTask(this.db, task.id, {
      summary: summary ?? defaultSummary(rawResult),
      result,
    });
    if (updated !== null) {
      this.events.emit({ type: "task.completed", task: toTaskListItem(updated) });
    }
  }

  private fail(task: Task, code: string, message: string): void {
    try {
      const updated = taskStore.failTask(this.db, task.id, code, message);
      if (updated !== null) {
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
