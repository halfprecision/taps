import type { Database } from "bun:sqlite";
import { ApiError } from "../api/errors.ts";
import { isRecord, parseJsonObject, type JsonObject, type MessageBlock } from "../domain/blocks.ts";
import { isImageMimeType, type Attachment } from "../domain/attachments.ts";
import type { Bot, Chat, Message, Turn } from "../domain/types.ts";
import { nowIso, toApiMessage } from "../domain/types.ts";
import type { ProviderRegistry } from "../providers/registry.ts";
import {
  ProviderError,
  type FinishReason,
  type ProviderDriver,
  type ProviderEvent,
  type ProviderMessage,
  type ProviderRequest,
} from "../providers/types.ts";
import * as attachmentsStore from "../store/attachments.ts";
import type { AttachmentFiles } from "../store/attachment-files.ts";
import * as chats from "../store/chats.ts";
import * as messages from "../store/messages.ts";
import * as turns from "../store/turns.ts";
import { buildUserMessages } from "./attachments.ts";
import type { TaskRunner } from "../tasks/runner.ts";
import type { ApprovalService } from "../approvals/service.ts";
import { ASK_CHOICE_TOOL, ASK_CHOICE_TOOL_NAME, parseAskChoice } from "../approvals/choice-tool.ts";
import { approvalPrompt } from "./approval-prompt.ts";
import { EMPTY_TOOLSET, parseConnectorToolArguments, type ConnectorToolset } from "../mcp/manager.ts";
import type { TurnEvent } from "./events.ts";
import { memoryPrompt } from "./memory-prompt.ts";
import { isMemoryTool, MEMORY_TOOLS, runMemoryTool, type MemoryToolResult } from "./memory-tools.ts";
import { isPageTool, PAGE_TOOLS, runPageTool, type PageToolResult } from "./page-tools.ts";
import { PartialTextReader, SEND_MESSAGE_TOOL, SEND_MESSAGE_TOOL_NAME, parseSendMessage, systemPrompt } from "./send-message.ts";
import { isTaskTool, runTaskTool, TASK_TOOLS, type TaskToolResult } from "./task-tools.ts";
import {
  isWebTool,
  parseWebToolArguments,
  runWebTool,
  WEB_TOOLS,
  type WebToolResult,
} from "./web-tools.ts";
import {
  BROWSER_TOOLS,
  isBrowserTool,
  parseBrowserToolArguments,
  runBrowserTool,
  type BrowserToolResult,
} from "./browser-tools.ts";
import type { SandboxManager } from "../sandbox/manager.ts";
import { WebService } from "../web/service.ts";

export const MAX_STEPS = 8;
const MAX_ARGUMENTS_LENGTH = 256 * 1024;
const HISTORY_LIMIT = 100;

const NUDGE_TEXT = "You have not sent the user a message yet. Send your reply with the send_message tool.";
const ABORTED_MESSAGE = "The turn was aborted.";

export interface StartTurnArgs {
  readonly chat: Chat;
  readonly bot: Bot;
  readonly text: string;
  readonly attachmentIds?: readonly string[] | undefined;
  readonly signal: AbortSignal;
  readonly emit: (event: TurnEvent) => void;
}

interface TurnContext {
  readonly chat: Chat;
  readonly bot: Bot;
  readonly turn: Turn;
  readonly userMessageId: string;
  readonly userText: string;
  readonly signal: AbortSignal;
  readonly emit: (event: TurnEvent) => void;
}

export interface CompletedTurnInfo {
  readonly bot: Bot;
  readonly chat: Chat;
  readonly turn: Turn;
  readonly userMessageId: string;
}

interface StreamingCall {
  readonly index: number;
  readonly id: string;
  readonly name: string;
  arguments: string;
  readonly reader: PartialTextReader;
  decodedText: string;
  emittedText: string;
  messageId: string | null;
  ended: boolean;
  valid: boolean | null;
  resultOutput: string | null;
  terminal: boolean;
  extra?: JsonObject | undefined;
}

interface TurnState {
  finalised: boolean;
  steps: number;
  completedMessages: number;
  nudged: boolean;
  /** Provider messages added since the turn began; they accumulate over its steps. */
  readonly transcript: ProviderMessage[];
  internalMessageId: string | null;
  streaming: StreamingCall[];
  toolset: ConnectorToolset;
}

interface ActiveTurn {
  readonly controller: AbortController;
  done: Promise<void>;
}

type RaceResult<T> =
  | { readonly kind: "value"; readonly value: T }
  | { readonly kind: "error"; readonly error: unknown }
  | { readonly kind: "aborted" };

/** Arguments of any tool call as stored in the internal tool_call block. */
function storedArguments(raw: string): JsonObject {
  let args: JsonObject = {};
  try {
    const parsed: unknown = JSON.parse(raw);
    if (isRecord(parsed)) args = parseJsonObject(parsed);
  } catch {
    // Arguments that are not a JSON object are stored as {}.
  }
  return args;
}

/** Races a promise against an abort signal; late rejections are swallowed. */
export function raceWithSignal<T>(promise: Promise<T>, signal: AbortSignal): Promise<RaceResult<T>> {
  if (signal.aborted) {
    promise.catch(() => {});
    return Promise.resolve({ kind: "aborted" });
  }
  return new Promise((resolve) => {
    const onAbort = (): void => resolve({ kind: "aborted" });
    signal.addEventListener("abort", onAbort, { once: true });
    promise.then(
      (value) => {
        signal.removeEventListener("abort", onAbort);
        resolve({ kind: "value", value });
      },
      (error: unknown) => {
        signal.removeEventListener("abort", onAbort);
        resolve({ kind: "error", error });
      },
    );
  });
}

function safeEmit(emit: (event: TurnEvent) => void, event: TurnEvent): void {
  try {
    emit(event);
  } catch {
    // A broken listener must not break the turn.
  }
}

function messageText(message: Message): string {
  let text = "";
  for (const block of message.blocks) {
    if (block.type === "text") text += block.text;
  }
  return text;
}

/** Builds the provider messages from the chat's visible history, oldest first. */
function buildProviderMessages(
  db: Database,
  chatId: string,
  files: AttachmentFiles | undefined,
): ProviderMessage[] {
  const history = messages.listRecentVisibleMessages(db, chatId, HISTORY_LIMIT);
  let attachments = new Map<string, Attachment>();
  if (files !== undefined) {
    const ids: string[] = [];
    const seen = new Set<string>();
    for (const message of history) {
      if (message.role !== "user") continue;
      for (const block of message.blocks) {
        if ((block.type === "image" || block.type === "file") && !seen.has(block.attachmentId)) {
          seen.add(block.attachmentId);
          ids.push(block.attachmentId);
        }
      }
    }
    if (ids.length > 0) attachments = attachmentsStore.getAttachments(db, ids);
  }
  const userMessages = buildUserMessages(history, files, attachments);
  const out: ProviderMessage[] = [];
  for (const message of history) {
    if (message.role === "user") {
      const built = userMessages.get(message.id);
      if (built !== undefined) out.push(built);
      continue;
    }
    const text = messageText(message);
    if (/\S/.test(text)) {
      // Assistant replies are replayed as the send_message call that produced them,
      // so the model sees one consistent pattern.
      out.push({
        role: "assistant",
        text: "",
        toolCalls: [{ id: message.id, name: SEND_MESSAGE_TOOL_NAME, arguments: JSON.stringify({ text }) }],
      });
      out.push({ role: "tool", callId: message.id, output: "sent" });
    }
  }
  return out;
}

function hasParts(history: readonly ProviderMessage[]): boolean {
  return history.some((message) => message.role === "user" && message.parts !== undefined);
}

function withoutParts(history: readonly ProviderMessage[]): ProviderMessage[] {
  return history.map((message) =>
    message.role === "user" && message.parts !== undefined
      ? { role: "user", text: message.text }
      : message,
  );
}

type StepOutcome =
  | { readonly kind: "aborted" }
  | { readonly kind: "error"; readonly error: unknown }
  | { readonly kind: "finished"; readonly reason: FinishReason; readonly calls: StreamingCall[]; readonly privateText: string };

export class TurnRunner {
  private readonly db: Database;
  private readonly providers: ProviderRegistry;
  private readonly maxSteps: number;
  private readonly attachments: AttachmentFiles | undefined;
  private readonly tasks: TaskRunner | null;
  private readonly connectors: { prepare(signal: AbortSignal): Promise<ConnectorToolset> } | undefined;
  private readonly approvals: ApprovalService | null;
  private readonly onTurnCompleted: ((info: CompletedTurnInfo) => void) | undefined;
  private readonly web: WebService;
  private readonly sandbox: SandboxManager | undefined;
  private readonly active = new Map<string, ActiveTurn>();
  private readonly shutdownController = new AbortController();
  private shuttingDown = false;
  private shutdownPromise: Promise<void> | null = null;

  constructor(options: {
    db: Database;
    providers: ProviderRegistry;
    maxSteps?: number | undefined;
    attachments?: AttachmentFiles | undefined;
    tasks?: TaskRunner | undefined;
    connectors?: { prepare(signal: AbortSignal): Promise<ConnectorToolset> } | undefined;
    approvals?: ApprovalService | null | undefined;
    onTurnCompleted?: ((info: CompletedTurnInfo) => void) | undefined;
    web?: WebService | undefined;
    sandbox?: SandboxManager | undefined;
  }) {
    this.db = options.db;
    this.providers = options.providers;
    this.maxSteps = options.maxSteps ?? MAX_STEPS;
    this.attachments = options.attachments;
    this.tasks = options.tasks ?? null;
    this.connectors = options.connectors;
    this.approvals = options.approvals ?? null;
    this.onTurnCompleted = options.onTurnCompleted;
    this.web = options.web ?? new WebService();
    this.sandbox = options.sandbox;
  }

  get isShuttingDown(): boolean {
    return this.shuttingDown;
  }

  /**
   * Creates the turn and the user message in one transaction, emits turn.started,
   * then runs the turn in the background. Throws ApiError synchronously when the
   * chat already has a running turn or the server is shutting down, before any
   * stream starts and without storing the message.
   */
  start(args: StartTurnArgs): Turn {
    if (this.shuttingDown) {
      throw new ApiError(503, "shutting_down", "The server is shutting down.");
    }
    if (turns.findRunningTurn(this.db, args.chat.id) !== null) {
      throw new ApiError(409, "turn_in_progress", "A turn is already running for this chat.");
    }

    const attachmentIds = args.attachmentIds ?? [];
    const loadedAttachments = this.loadAttachments(args.chat.id, attachmentIds);

    const controller = new AbortController();
    const onAbort = (): void => controller.abort();
    if (args.signal.aborted) controller.abort();
    else args.signal.addEventListener("abort", onAbort);
    const onShutdown = (): void => controller.abort();
    if (this.shutdownController.signal.aborted) controller.abort();
    else this.shutdownController.signal.addEventListener("abort", onShutdown);

    const blocks: MessageBlock[] = [];
    if (loadedAttachments.length === 0) {
      blocks.push({ type: "text", text: args.text });
    } else {
      if (/\S/.test(args.text)) blocks.push({ type: "text", text: args.text });
      for (const attachment of loadedAttachments) {
        if (isImageMimeType(attachment.mimeType)) {
          blocks.push({
            type: "image",
            attachmentId: attachment.id,
            mimeType: attachment.mimeType,
            filename: attachment.filename,
            sizeBytes: attachment.sizeBytes,
          });
        } else {
          blocks.push({
            type: "file",
            attachmentId: attachment.id,
            mimeType: attachment.mimeType,
            filename: attachment.filename,
            sizeBytes: attachment.sizeBytes,
          });
        }
      }
    }

    const { turn, userMessage } = this.db.transaction(() => {
      const turn = turns.insertTurn(this.db, {
        chatId: args.chat.id,
        provider: args.bot.provider,
        model: args.bot.model,
      });
      const userMessage = messages.insertMessage(this.db, {
        chatId: args.chat.id,
        turnId: turn.id,
        role: "user",
        visibility: "visible",
        status: "complete",
        blocks,
      });
      if (attachmentIds.length > 0) {
        attachmentsStore.linkAttachments(this.db, attachmentIds, args.chat.id, userMessage.id);
      }
      chats.touchChat(this.db, args.chat.id, userMessage.createdAt);
      return { turn, userMessage };
    })();

    safeEmit(args.emit, {
      type: "turn.started",
      turnId: turn.id,
      chatId: args.chat.id,
      message: toApiMessage(userMessage, { id: turn.id, status: turn.status, error: null }),
    });

    const active: ActiveTurn = { controller, done: Promise.resolve() };
    this.active.set(turn.id, active);
    const ctx: TurnContext = {
      chat: args.chat,
      bot: args.bot,
      turn,
      userMessageId: userMessage.id,
      userText: args.text,
      signal: controller.signal,
      emit: args.emit,
    };
    active.done = this.runTurn(ctx)
      .catch((error: unknown) => {
        console.error("turn runner crashed", error);
      })
      .finally(() => {
        args.signal.removeEventListener("abort", onAbort);
        this.shutdownController.signal.removeEventListener("abort", onShutdown);
        this.active.delete(turn.id);
      });
    return turn;
  }

  /** Aborts the active turn with the given id. Returns false when it is not running here. */
  cancel(turnId: string): boolean {
    const active = this.active.get(turnId);
    if (active === undefined) return false;
    active.controller.abort();
    return true;
  }

  private loadAttachments(chatId: string, ids: readonly string[]): Attachment[] {
    if (ids.length === 0) return [];
    if (this.attachments === undefined) {
      const id = ids[0] ?? "";
      throw new ApiError(404, "not_found", `Unknown attachment "${id}".`);
    }
    const map = attachmentsStore.getAttachments(this.db, ids);
    const loaded: Attachment[] = [];
    for (const id of ids) {
      const attachment = map.get(id);
      if (attachment === undefined) {
        throw new ApiError(404, "not_found", `Unknown attachment "${id}".`);
      }
      if (attachment.chatId !== null && attachment.chatId !== chatId) {
        throw new ApiError(400, "invalid_request", "An attachment belongs to another chat.");
      }
      if (attachment.messageId !== null) {
        throw new ApiError(400, "invalid_request", "An attachment is already used in a message.");
      }
      loaded.push(attachment);
    }
    return loaded;
  }

  /** Turns left running by a previous process are failed; their streaming messages aborted. */
  recoverInterruptedTurns(): void {
    const running = this.db.query<{ id: string; chat_id: string }, []>(
      "SELECT id, chat_id FROM turns WHERE status = 'running'",
    ).all();
    for (const row of running) {
      this.db.transaction(() => {
        const now = nowIso();
        this.db.run("UPDATE messages SET status = 'aborted', completed_at = ? WHERE turn_id = ? AND status = 'streaming'", [
          now,
          row.id,
        ]);
        this.db.run(
          "UPDATE turns SET status = 'failed', error_code = 'interrupted', error_message = ?, finished_at = ? WHERE id = ?",
          ["The server restarted while the turn was running.", now, row.id],
        );
        chats.touchChat(this.db, row.chat_id, now);
      })();
    }
  }

  /** Refuses new turns, aborts the active ones and resolves once all are finalised. */
  shutdown(): Promise<void> {
    if (this.shutdownPromise !== null) return this.shutdownPromise;
    this.shuttingDown = true;
    this.shutdownController.abort();
    const pending = [...this.active.values()].map((active) => active.done);
    this.shutdownPromise = Promise.all(pending).then(() => {});
    return this.shutdownPromise;
  }

  private async runTurn(ctx: TurnContext): Promise<void> {
    const state: TurnState = {
      finalised: false,
      steps: 0,
      completedMessages: 0,
      nudged: false,
      transcript: [],
      internalMessageId: null,
      streaming: [],
      toolset: EMPTY_TOOLSET,
    };
    try {
      // Read once: messages sent during this turn reach the model through the transcript.
      let history = buildProviderMessages(this.db, ctx.chat.id, this.attachments);
      if (this.connectors !== undefined) state.toolset = await this.connectors.prepare(ctx.signal);
      while (true) {
        if (ctx.signal.aborted) {
          this.abortTurn(ctx, state);
          return;
        }
        if (state.steps >= this.maxSteps) {
          this.failTurn(ctx, state, "step_limit", "The turn reached its step limit.");
          return;
        }
        state.steps += 1;

        const provider = this.providers.get(ctx.bot.provider);
        if (provider === undefined) {
          this.failTurn(ctx, state, "provider_not_configured", "The bot's provider is not configured.");
          return;
        }

        // Rebuilt every call so a memory written in an earlier step reaches the next prompt.
        const system = `${systemPrompt(ctx.bot, this.sandbox?.enabled === true)}\n\n${memoryPrompt(this.db, ctx.bot.id, {
          query: ctx.userText,
          chatId: ctx.chat.id,
        })}${approvalPrompt(this.db, ctx.chat.id)}`;
        const tools = [
          SEND_MESSAGE_TOOL,
          ...MEMORY_TOOLS,
          ...(this.tasks === null ? [] : TASK_TOOLS),
          ...PAGE_TOOLS,
          ...WEB_TOOLS,
          ...(this.sandbox?.enabled === true ? BROWSER_TOOLS : []),
          ...(this.approvals === null ? [] : [ASK_CHOICE_TOOL]),
          ...state.toolset.definitions,
        ];
        const call = (): Promise<StepOutcome> =>
          this.streamStep(ctx, state, provider, {
            model: ctx.bot.model,
            system,
            messages: [...history, ...state.transcript],
            tools,
          });

        let outcome = await call();
        if (outcome.kind === "aborted") {
          this.abortTurn(ctx, state);
          return;
        }
        if (
          outcome.kind === "error" &&
          outcome.error instanceof ProviderError &&
          outcome.error.code === "provider_rejected" &&
          hasParts(history)
        ) {
          // Some models reject image or array content; repeat once with plain text for the rest of the turn.
          history = withoutParts(history);
          outcome = await call();
          if (outcome.kind === "aborted") {
            this.abortTurn(ctx, state);
            return;
          }
        }
        if (outcome.kind === "error") throw outcome.error;
        if ((await this.decideFinish(ctx, state, outcome.reason, outcome.calls, outcome.privateText)) === "stop") return;
      }
    } catch (error) {
      if (ctx.signal.aborted) {
        this.abortTurn(ctx, state);
        return;
      }
      if (error instanceof ProviderError) {
        this.failTurn(ctx, state, error.code, error.message);
      } else {
        console.error("turn failed with an unexpected error", error);
        this.failTurn(ctx, state, "internal_error", "The turn failed because of an internal error.");
      }
    }
  }

  /** Streams one provider call, applying every event to the database and the emit callback. */
  private async streamStep(
    ctx: TurnContext,
    state: TurnState,
    provider: ProviderDriver,
    request: ProviderRequest,
  ): Promise<StepOutcome> {
    const calls = new Map<number, StreamingCall>();
    let privateText = "";
    let finishReason: FinishReason | null = null;
    const iterator = provider.stream(request, ctx.signal)[Symbol.asyncIterator]();
    try {
      while (true) {
        const raced = await raceWithSignal(iterator.next(), ctx.signal);
        if (raced.kind === "aborted") return { kind: "aborted" };
        if (raced.kind === "error") {
          if (ctx.signal.aborted) return { kind: "aborted" };
          return { kind: "error", error: raced.error };
        }
        if (ctx.signal.aborted) return { kind: "aborted" };
        const result = raced.value;
        if (result.done) break;
        const event = result.value;
        if (event.type === "finish") {
          finishReason = event.reason;
          break;
        }
        this.handleEvent(ctx, state, calls, event, (text) => {
          privateText += text;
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
      calls: [...calls.values()].sort((a, b) => a.index - b.index),
      privateText,
    };
  }

  private handleEvent(
    ctx: TurnContext,
    state: TurnState,
    calls: Map<number, StreamingCall>,
    event: ProviderEvent,
    addPrivateText: (text: string) => void,
  ): void {
    switch (event.type) {
      case "text_delta":
        // Private working text: never stored, never streamed, never logged.
        addPrivateText(event.text);
        return;
      case "tool_call_start": {
        if (calls.has(event.index)) {
          throw new ProviderError("provider_protocol", "The provider started a tool call twice.");
        }
        calls.set(event.index, {
          index: event.index,
          id: event.id,
          name: event.name,
          arguments: "",
          reader: new PartialTextReader(),
          decodedText: "",
          emittedText: "",
          messageId: null,
          ended: false,
          valid: null,
          resultOutput: null,
          terminal: false,
        });
        return;
      }
      case "tool_call_delta": {
        const call = calls.get(event.index);
        if (call === undefined) {
          throw new ProviderError("provider_protocol", "The provider sent a fragment for an unknown tool call.");
        }
        call.arguments += event.argumentsDelta;
        if (call.arguments.length > MAX_ARGUMENTS_LENGTH) {
          throw new ProviderError("provider_protocol", "The provider sent tool call arguments that are too long.");
        }
        if (call.name !== SEND_MESSAGE_TOOL_NAME) return;
        const newText = call.reader.push(event.argumentsDelta);
        call.decodedText += newText;
        if (call.messageId === null) {
          // Hold the leading whitespace until the first non-whitespace character arrives.
          if (!/\S/.test(call.decodedText)) return;
          const message = this.db.transaction(() => {
            const created = messages.insertMessage(this.db, {
              chatId: ctx.chat.id,
              turnId: ctx.turn.id,
              role: "assistant",
              visibility: "visible",
              status: "streaming",
              blocks: [],
            });
            messages.insertBlock(this.db, created.id, 0, { type: "text", text: "" });
            return created;
          })();
          call.messageId = message.id;
          call.emittedText = call.decodedText;
          state.streaming.push(call);
          safeEmit(ctx.emit, { type: "message.started", turnId: ctx.turn.id, message: toApiMessage(message) });
          safeEmit(ctx.emit, {
            type: "block.started",
            turnId: ctx.turn.id,
            messageId: message.id,
            index: 0,
            block: { type: "text", text: "" },
          });
          safeEmit(ctx.emit, {
            type: "block.delta",
            turnId: ctx.turn.id,
            messageId: message.id,
            index: 0,
            delta: { type: "text", text: call.decodedText },
          });
        } else if (newText !== "") {
          call.emittedText += newText;
          safeEmit(ctx.emit, {
            type: "block.delta",
            turnId: ctx.turn.id,
            messageId: call.messageId,
            index: 0,
            delta: { type: "text", text: newText },
          });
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
        if (call.name === SEND_MESSAGE_TOOL_NAME) {
          this.endSendMessageCall(ctx, state, call);
        } else if (isMemoryTool(call.name)) {
          this.endMemoryToolCall(ctx, state, call);
        } else if (this.tasks !== null && isTaskTool(call.name)) {
          this.endTaskToolCall(ctx, state, call);
        } else if (isPageTool(call.name)) {
          this.endPageToolCall(ctx, state, call);
        } else if (isWebTool(call.name)) {
          this.endWebToolCall(ctx, state, call);
        } else if (this.sandbox?.enabled === true && isBrowserTool(call.name)) {
          this.endBrowserToolCall(ctx, state, call);
        } else if (this.approvals !== null && call.name === ASK_CHOICE_TOOL_NAME) {
          this.endChoiceToolCall(ctx, state, call);
        } else if (state.toolset.has(call.name)) {
          this.endConnectorToolCall(ctx, state, call);
        } else {
          this.endUnknownToolCall(ctx, state, call);
        }
        return;
      }
      case "finish":
        return;
    }
  }

  private endSendMessageCall(ctx: TurnContext, state: TurnState, call: StreamingCall): void {
    const parsed = parseSendMessage(call.arguments);
    if (!parsed.ok) {
      call.valid = false;
      call.resultOutput = `error: ${parsed.reason}`;
      if (call.messageId !== null && !call.terminal) {
        call.terminal = true;
        const messageId = call.messageId;
        const message = this.db.transaction(() => {
          messages.updateBlock(this.db, messageId, 0, { type: "text", text: call.decodedText });
          messages.setMessageStatus(this.db, messageId, "failed", nowIso());
          return messages.getMessage(this.db, messageId);
        })();
        if (message !== null) {
          safeEmit(ctx.emit, {
            type: "message.failed",
            turnId: ctx.turn.id,
            message: toApiMessage(message),
            error: { code: "invalid_tool_call", message: parsed.reason },
          });
        }
      }
      return;
    }

    call.valid = true;
    call.resultOutput = "sent";
    const text = parsed.text;
    const wasStarted = call.messageId !== null;
    const message = this.db.transaction(() => {
      if (call.messageId === null) {
        return messages.insertMessage(this.db, {
          chatId: ctx.chat.id,
          turnId: ctx.turn.id,
          role: "assistant",
          visibility: "visible",
          status: "complete",
          blocks: [{ type: "text", text }],
        });
      }
      const messageId = call.messageId;
      messages.updateBlock(this.db, messageId, 0, { type: "text", text });
      messages.setMessageStatus(this.db, messageId, "complete", nowIso());
      return messages.getMessage(this.db, messageId);
    })();
    if (message === null) throw new Error("message disappeared while completing it");
    call.messageId = message.id;
    call.terminal = true;
    if (!wasStarted) {
      // The message was never streamed: introduce it so the event order stays coherent.
      safeEmit(ctx.emit, {
        type: "message.started",
        turnId: ctx.turn.id,
        message: toApiMessage({ ...message, blocks: [] }),
      });
      safeEmit(ctx.emit, {
        type: "block.started",
        turnId: ctx.turn.id,
        messageId: message.id,
        index: 0,
        block: { type: "text", text: "" },
      });
      call.emittedText = "";
    }
    // The parsed text is authoritative: emit anything the stream has not shown yet.
    if (text.length > call.emittedText.length && text.startsWith(call.emittedText)) {
      const rest = text.slice(call.emittedText.length);
      call.emittedText = text;
      safeEmit(ctx.emit, {
        type: "block.delta",
        turnId: ctx.turn.id,
        messageId: message.id,
        index: 0,
        delta: { type: "text", text: rest },
      });
    }
    safeEmit(ctx.emit, {
      type: "block.completed",
      turnId: ctx.turn.id,
      messageId: message.id,
      index: 0,
      block: { type: "text", text },
    });
    safeEmit(ctx.emit, { type: "message.completed", turnId: ctx.turn.id, message: toApiMessage(message) });
    state.completedMessages += 1;
  }

  private endMemoryToolCall(ctx: TurnContext, state: TurnState, call: StreamingCall): void {
    const args = storedArguments(call.arguments);
    this.db.transaction(() => {
      let result: MemoryToolResult;
      try {
        result = this.db.transaction(() => runMemoryTool(this.db, ctx.bot.id, call.name, call.arguments))();
      } catch (error) {
        console.error(error);
        result = { valid: true, ok: false, output: "error: the memory could not be used right now" };
      }
      call.valid = result.valid;
      call.resultOutput = result.output;
      this.recordToolBlocks(ctx, state, call, args, result.ok, result.output);
    })();
  }

  private endTaskToolCall(ctx: TurnContext, state: TurnState, call: StreamingCall): void {
    const args = storedArguments(call.arguments);
    const tasks = this.tasks;
    if (tasks === null) {
      this.endUnknownToolCall(ctx, state, call);
      return;
    }
    let result: TaskToolResult;
    try {
      // Not inside the transaction: a rollback must not undo scheduled work or sent events.
      result = runTaskTool(this.db, tasks, { botId: ctx.bot.id, chatId: ctx.chat.id }, call.name, call.arguments);
    } catch (error) {
      console.error(error);
      result = { valid: true, ok: false, output: "error: tasks could not be used right now" };
    }
    call.valid = result.valid;
    call.resultOutput = result.output;
    this.db.transaction(() => {
      this.recordToolBlocks(ctx, state, call, args, result.ok, result.output);
    })();
  }

  private endPageToolCall(ctx: TurnContext, state: TurnState, call: StreamingCall): void {
    const args = storedArguments(call.arguments);
    this.db.transaction(() => {
      let result: PageToolResult;
      try {
        result = this.db.transaction(() =>
          runPageTool(this.db, { botId: ctx.bot.id, chatId: ctx.chat.id }, call.name, call.arguments),
        )();
      } catch (error) {
        console.error(error);
        result = { valid: true, ok: false, output: "error: pages could not be used right now" };
      }
      call.valid = result.valid;
      call.resultOutput = result.output;
      this.recordToolBlocks(ctx, state, call, args, result.ok, result.output);
    })();
  }


  private endWebToolCall(ctx: TurnContext, state: TurnState, call: StreamingCall): void {
    const parsed = parseWebToolArguments(call.name, call.arguments);
    if (parsed.ok) {
      call.valid = true;
      return;
    }
    call.valid = false;
    const output = `error: ${parsed.reason}`;
    call.resultOutput = output;
    const args = storedArguments(call.arguments);
    this.db.transaction(() => {
      this.recordToolBlocks(ctx, state, call, args, false, output);
    })();
  }

  private endBrowserToolCall(ctx: TurnContext, state: TurnState, call: StreamingCall): void {
    const parsed = parseBrowserToolArguments(call.name, call.arguments);
    if (parsed.ok) {
      call.valid = true;
      return;
    }
    call.valid = false;
    const output = `error: ${parsed.reason}`;
    call.resultOutput = output;
    const args = storedArguments(call.arguments);
    this.db.transaction(() => {
      this.recordToolBlocks(ctx, state, call, args, false, output);
    })();
  }

  private endChoiceToolCall(ctx: TurnContext, state: TurnState, call: StreamingCall): void {
    const args = storedArguments(call.arguments);
    const parsed = parseAskChoice(call.arguments);
    if (!parsed.ok) {
      call.valid = false;
      const output = `error: ${parsed.reason}`;
      call.resultOutput = output;
      this.db.transaction(() => {
        this.recordToolBlocks(ctx, state, call, args, false, output);
      })();
      return;
    }
    call.valid = true;
    let output = "error: the question could not be asked right now";
    try {
      if (this.approvals !== null) {
        const requested = this.approvals.requestForChat({
          botId: ctx.bot.id,
          chatId: ctx.chat.id,
          turnId: ctx.turn.id,
          call: { id: call.id, name: call.name, arguments: call.arguments },
          choice: parsed.value,
        });
        output = requested.output;
      }
    } catch (error) {
      console.error(error);
    }
    call.resultOutput = output;
    this.db.transaction(() => {
      this.recordToolBlocks(ctx, state, call, args, false, output);
    })();
  }

  private endConnectorToolCall(ctx: TurnContext, state: TurnState, call: StreamingCall): void {
    const parsed = parseConnectorToolArguments(call.arguments);
    if (parsed.ok) {
      call.valid = true;
      return;
    }
    call.valid = false;
    const output = `error: ${parsed.message}`;
    call.resultOutput = output;
    const args = storedArguments(call.arguments);
    this.db.transaction(() => {
      this.recordToolBlocks(ctx, state, call, args, false, output);
    })();
  }

  private endUnknownToolCall(ctx: TurnContext, state: TurnState, call: StreamingCall): void {
    call.valid = false;
    const output = `error: unknown tool "${call.name}"`;
    call.resultOutput = output;
    const args = storedArguments(call.arguments);
    this.db.transaction(() => {
      this.recordToolBlocks(ctx, state, call, args, false, output);
    })();
  }

  private recordToolBlocks(
    ctx: TurnContext,
    state: TurnState,
    call: StreamingCall,
    args: JsonObject,
    ok: boolean,
    output: string,
  ): void {
    if (state.internalMessageId === null) {
      const created = messages.insertMessage(this.db, {
        chatId: ctx.chat.id,
        turnId: ctx.turn.id,
        role: "assistant",
        visibility: "internal",
        status: "complete",
        blocks: [],
      });
      state.internalMessageId = created.id;
    }
    const messageId = state.internalMessageId;
    const position = messages.nextBlockPosition(this.db, messageId);
    messages.insertBlock(this.db, messageId, position, {
      type: "tool_call",
      callId: call.id,
      name: call.name,
      arguments: args,
    });
    messages.insertBlock(this.db, messageId, position + 1, {
      type: "tool_result",
      callId: call.id,
      name: call.name,
      ok,
      output,
    });
  }

  /** Applies the finish reason. Returns "continue" when another provider call should follow. */
  private async decideFinish(
    ctx: TurnContext,
    state: TurnState,
    reason: FinishReason,
    calls: readonly StreamingCall[],
    privateText: string,
  ): Promise<"stop" | "continue"> {
    if (reason === "content_filter") {
      this.failTurn(ctx, state, "content_filtered", "The provider filtered its output.");
      return "stop";
    }
    const anyInvalid = calls.some((call) => call.valid === false);
    const anyUnfinished = calls.some((call) => !call.ended);
    if (reason === "length" && (anyInvalid || anyUnfinished || calls.length === 0)) {
      this.failTurn(ctx, state, "output_truncated", "The provider output was cut off.");
      return "stop";
    }
    if (anyUnfinished) {
      throw new ProviderError("provider_protocol", "The provider did not finish a tool call.");
    }
    if (calls.length === 0) {
      if (state.completedMessages > 0) {
        this.completeTurn(ctx, state);
        return "stop";
      }
      if (!state.nudged) {
        state.nudged = true;
        if (/\S/.test(privateText)) {
          state.transcript.push({ role: "assistant", text: privateText, toolCalls: [] });
        }
        state.transcript.push({ role: "user", text: NUDGE_TEXT });
        return "continue";
      }
      this.failTurn(ctx, state, "no_reply", "The model finished without sending a message.");
      return "stop";
    }
    const allValid = calls.every((call) => call.name === SEND_MESSAGE_TOOL_NAME && call.valid === true);
    if (allValid) {
      this.completeTurn(ctx, state);
      return "stop";
    }
    for (const call of calls) {
      if (isWebTool(call.name) && call.valid === true) {
        if (ctx.signal.aborted) {
          this.abortTurn(ctx, state);
          return "stop";
        }
        let result: WebToolResult;
        try {
          result = await runWebTool(this.web, call.name, call.arguments, ctx.signal);
        } catch (error) {
          console.error(error);
          result = { valid: true, ok: false, output: "error: web tools could not be used right now" };
        }
        call.resultOutput = result.output;
        const webArgs = storedArguments(call.arguments);
        this.db.transaction(() => {
          this.recordToolBlocks(ctx, state, call, webArgs, result.ok, result.output);
        })();
        if (ctx.signal.aborted) {
          this.abortTurn(ctx, state);
          return "stop";
        }
        continue;
      }
      if (this.sandbox?.enabled === true && isBrowserTool(call.name) && call.valid === true) {
        if (ctx.signal.aborted) {
          this.abortTurn(ctx, state);
          return "stop";
        }
        let result: BrowserToolResult;
        try {
          result = await runBrowserTool(this.sandbox, call.name, call.arguments, ctx.signal);
        } catch (error) {
          console.error(error);
          result = { valid: true, ok: false, output: "error: browser tools could not be used right now" };
        }
        call.resultOutput = result.output;
        const browserArgs = storedArguments(call.arguments);
        this.db.transaction(() => {
          this.recordToolBlocks(ctx, state, call, browserArgs, result.ok, result.output);
        })();
        if (ctx.signal.aborted) {
          this.abortTurn(ctx, state);
          return "stop";
        }
        continue;
      }
      if (!state.toolset.has(call.name) || call.valid === false) continue;
      if (ctx.signal.aborted) {
        this.abortTurn(ctx, state);
        return "stop";
      }
      const result = await state.toolset.call(call.name, call.arguments, ctx.signal);
      let output = result.output;
      let ok = result.ok;
      if (result.approval !== undefined) {
        ok = false;
        if (this.approvals !== null) {
          try {
            const requested = this.approvals.requestForChat({
              botId: ctx.bot.id,
              chatId: ctx.chat.id,
              turnId: ctx.turn.id,
              call: { id: call.id, name: call.name, arguments: call.arguments },
              request: result.approval,
            });
            output = requested.output;
          } catch (error) {
            console.error(error);
            output = "error: the approval could not be asked right now";
          }
        }
      }
      call.resultOutput = output;
      const args = storedArguments(call.arguments);
      this.db.transaction(() => {
        this.recordToolBlocks(ctx, state, call, args, ok, output);
      })();
      if (ctx.signal.aborted) {
        this.abortTurn(ctx, state);
        return "stop";
      }
    }
    state.transcript.push(
      {
        role: "assistant",
        text: privateText,
        toolCalls: calls.map((call) => ({
          id: call.id,
          name: call.name,
          arguments: call.arguments,
          ...(call.extra === undefined ? {} : { extra: call.extra }),
        })),
      },
      ...calls.map(
        (call): ProviderMessage => ({
          role: "tool",
          callId: call.id,
          output: call.resultOutput ?? "error: unknown tool",
        }),
      ),
    );
    return "continue";
  }

  /** Stores the partial text of every streaming message with the given terminal status. */
  private finaliseStreamingMessages(
    ctx: TurnContext,
    state: TurnState,
    status: "failed" | "aborted",
    code: string,
    message: string,
  ): void {
    for (const call of state.streaming) {
      if (call.messageId === null || call.terminal) continue;
      call.terminal = true;
      const messageId = call.messageId;
      const stored = this.db.transaction(() => {
        messages.updateBlock(this.db, messageId, 0, { type: "text", text: call.decodedText });
        messages.setMessageStatus(this.db, messageId, status, nowIso());
        return messages.getMessage(this.db, messageId);
      })();
      if (stored !== null) {
        safeEmit(ctx.emit, {
          type: "message.failed",
          turnId: ctx.turn.id,
          message: toApiMessage(stored),
          error: { code, message },
        });
      }
    }
  }

  private failTurn(ctx: TurnContext, state: TurnState, code: string, message: string): void {
    if (state.finalised) return;
    state.finalised = true;
    try {
      this.finaliseStreamingMessages(ctx, state, "failed", code, message);
      const turn = turns.finishTurn(this.db, ctx.turn.id, "failed", code, message);
      if (turn !== null) chats.touchChat(this.db, ctx.chat.id, turn.finishedAt ?? nowIso());
      safeEmit(ctx.emit, { type: "turn.failed", turnId: ctx.turn.id, error: { code, message } });
    } catch (error) {
      console.error("could not finalise the turn", error);
      this.forceRelease(ctx);
    }
  }

  private abortTurn(ctx: TurnContext, state: TurnState): void {
    if (state.finalised) return;
    state.finalised = true;
    try {
      this.finaliseStreamingMessages(ctx, state, "aborted", "aborted", ABORTED_MESSAGE);
      const turn = turns.finishTurn(this.db, ctx.turn.id, "aborted", "aborted", ABORTED_MESSAGE);
      if (turn !== null) chats.touchChat(this.db, ctx.chat.id, turn.finishedAt ?? nowIso());
      safeEmit(ctx.emit, {
        type: "turn.failed",
        turnId: ctx.turn.id,
        error: { code: "aborted", message: ABORTED_MESSAGE },
      });
    } catch (error) {
      console.error("could not finalise the aborted turn", error);
      this.forceRelease(ctx);
    }
  }

  private completeTurn(ctx: TurnContext, state: TurnState): void {
    if (state.finalised) return;
    state.finalised = true;
    try {
      const turn = turns.finishTurn(this.db, ctx.turn.id, "completed", null, null);
      if (turn !== null) chats.touchChat(this.db, ctx.chat.id, turn.finishedAt ?? nowIso());
      safeEmit(ctx.emit, { type: "turn.completed", turnId: ctx.turn.id });
      try {
        this.onTurnCompleted?.({
          bot: ctx.bot,
          chat: ctx.chat,
          turn: ctx.turn,
          userMessageId: ctx.userMessageId,
        });
      } catch (error) {
        console.error("post-turn hook failed", error);
      }
    } catch (error) {
      console.error("could not finalise the completed turn", error);
      this.forceRelease(ctx);
    }
  }

  /** Best effort: if finalising threw, still release the chat for the next turn. */
  private forceRelease(ctx: TurnContext): void {
    try {
      this.db.run(
        "UPDATE turns SET status = 'failed', error_code = 'internal_error', error_message = ?, finished_at = ? WHERE id = ? AND status = 'running'",
        ["The turn could not be finalised.", nowIso(), ctx.turn.id],
      );
    } catch (error) {
      console.error("could not release the turn", error);
    }
    // Without a final event the client's stream would stay open for good.
    safeEmit(ctx.emit, {
      type: "turn.failed",
      turnId: ctx.turn.id,
      error: { code: "internal_error", message: "The turn could not be finalised." },
    });
  }
}
