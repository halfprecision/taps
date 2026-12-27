import { isRecord, type JsonObject } from "../../domain/blocks.ts";
import { MAX_IMAGE_TOTAL_BYTES } from "../../turns/attachments.ts";
import type { ProviderCapabilities, ProviderDriver, ProviderErrorCode, ProviderEvent, ProviderInfo, ProviderRequest } from "../types.ts";
import { ProviderError } from "../types.ts";
import { buildChildEnv, createScratch, findCommand, PROMPT_LIMIT_BYTES, startCommand, type Scratch } from "./process.ts";
import {
  buildClaudeStreamJsonInput,
  buildImageUnavailablePrompt,
  buildPrompt,
  buildPromptWithImages,
  buildSystem,
  extensionForImageMime,
  replyEvents,
  replySchema,
  requestHasImageParts,
  type CliImage,
} from "./protocol.ts";
import { findVibeAcpCommand, runVibeAcp, VIBE_ACP_MAX_IMAGE_BYTES, VIBE_ACP_MAX_IMAGES } from "./vibe-acp.ts";
import { ReplyDraft } from "./draft.ts";

export interface RunningHandle {
  readonly done: Promise<void>;
  stop(): void;
}

export interface ParserFailure {
  readonly code: ProviderErrorCode;
  readonly message: string;
}

export interface ParserUpdate {
  readonly reply?: string;
  readonly success?: boolean;
  readonly forbidden?: boolean;
  readonly errorText?: string;
  readonly failure?: ParserFailure;
  /** A new attempt at the reply begins in the partial output. */
  readonly draftStart?: boolean;
  /** The next raw piece of the reply, before it is validated. */
  readonly draft?: string;
  /** The line only carries partial output, so it does not count towards the reply size limit. */
  readonly partial?: boolean;
}

export interface CliOutputParser {
  parse(value: Record<string, unknown>): ParserUpdate;
}

export interface CliBuildContext {
  readonly scratch: Scratch;
  readonly model: string;
  readonly extraArgs: readonly string[];
  readonly systemPath: string;
  readonly hasSystem: boolean;
  readonly schemaPath: string;
  readonly schema: JsonObject | null;
  readonly hasTools: boolean;
  readonly imagePaths: readonly string[];
  readonly hasImages: boolean;
}

export interface CliAdapter {
  readonly kind: "codex-cli" | "claude-cli" | "vibe-cli";
  readonly defaultName: string;
  readonly defaultCommand: string;
  readonly configHomeEnv: string;
  readonly fixedEnv: Readonly<Record<string, string>>;
  readonly imageInput: "none" | "files" | "stream-json" | "vibe-acp";
  readonly capabilities: ProviderCapabilities;
  readonly requiresSuccessEvent: boolean;
  readonly schemaFile: boolean;
  buildArgs(context: CliBuildContext): string[];
  createParser(): CliOutputParser;
}

export interface CliDriverOptions {
  readonly id: string;
  readonly name?: string;
  readonly command: string;
  readonly extraArgs?: readonly string[];
  readonly passEnv?: readonly string[];
  readonly timeoutSeconds?: number;
}

const DEFAULT_TIMEOUT_SECONDS = 300;

const ERROR_MESSAGES: Readonly<Record<ProviderErrorCode, string>> = {
  provider_unreachable: "The provider's command could not be started.",
  provider_auth: "The provider's command is not signed in.",
  provider_rate_limited: "The provider's command is rate limited.",
  provider_rejected: "The provider's command failed.",
  provider_unavailable: "The provider's command is unavailable.",
  provider_timeout: "The provider took too long to respond.",
  provider_protocol: "The provider sent malformed data.",
};

export function commandError(code: ProviderErrorCode): ProviderError {
  return new ProviderError(code, ERROR_MESSAGES[code]);
}

export function failureOf(error: ProviderError): ParserFailure {
  return { code: error.code, message: error.message };
}

/** Maps a failure text from an error field or stderr to a fixed ProviderError. */
export function classifyFailure(text: string, fallback: ProviderErrorCode = "provider_rejected"): ProviderError {
  const lower = text.toLowerCase();
  if (
    /\b429\b/.test(lower) ||
    lower.includes("rate limit") ||
    lower.includes("usage limit") ||
    lower.includes("quota") ||
    lower.includes("too many requests")
  ) {
    return commandError("provider_rate_limited");
  }
  if (
    /\b401\b/.test(lower) ||
    /\b403\b/.test(lower) ||
    lower.includes("unauthorized") ||
    lower.includes("not logged in") ||
    lower.includes("log in") ||
    lower.includes("login") ||
    lower.includes("sign in") ||
    lower.includes("authentication") ||
    lower.includes("api key")
  ) {
    return commandError("provider_auth");
  }
  if (
    /\b5\d\d\b/.test(lower) ||
    lower.includes("overloaded") ||
    lower.includes("unavailable") ||
    lower.includes("connection") ||
    lower.includes("network") ||
    lower.includes("timed out")
  ) {
    return commandError("provider_unavailable");
  }
  return commandError(fallback);
}

export function errorForStatus(status: number): ProviderError {
  if (status === 401 || status === 403) return commandError("provider_auth");
  if (status === 429) return commandError("provider_rate_limited");
  if (status >= 400 && status < 500) return commandError("provider_rejected");
  if (status >= 500 && status < 600) return commandError("provider_unavailable");
  return commandError("provider_unreachable");
}

function protocolError(): ProviderError {
  return new ProviderError("provider_protocol", "The provider sent malformed data.");
}

function malformedReplyError(): ProviderError {
  return new ProviderError("provider_protocol", "The provider finished without a reply.");
}

const COMMAND_NOT_INSTALLED = "The provider's command is not installed.";
const COMMAND_NOT_STARTED = "The provider's command could not be started.";
const CONVERSATION_TOO_LONG = "The conversation is too long for this provider.";
const FORBIDDEN_TOOL_ERROR = "The provider tried to use its own tools.";

export class CliDriver implements ProviderDriver {
  readonly id: string;
  private readonly adapter: CliAdapter;
  private readonly name: string;
  private readonly command: string;
  private readonly extraArgs: readonly string[];
  private readonly passEnv: readonly string[];
  private readonly timeoutSeconds: number;

  constructor(adapter: CliAdapter, options: CliDriverOptions) {
    this.adapter = adapter;
    this.id = options.id;
    this.name = options.name ?? adapter.defaultName;
    this.command = options.command;
    this.extraArgs = options.extraArgs ?? [];
    this.passEnv = options.passEnv ?? [];
    this.timeoutSeconds = options.timeoutSeconds ?? DEFAULT_TIMEOUT_SECONDS;
  }

  describe(): ProviderInfo {
    return {
      name: this.name,
      kind: this.adapter.kind,
      available: findCommand(this.command, process.env["PATH"] ?? "") !== null,
      capabilities: this.adapter.capabilities,
    };
  }

  stream(request: ProviderRequest, signal: AbortSignal): AsyncIterable<ProviderEvent> {
    return createCliStream(this.adapter, request, signal, {
      command: this.command,
      extraArgs: this.extraArgs,
      passEnv: this.passEnv,
      timeoutSeconds: this.timeoutSeconds,
    });
  }
}

interface StreamInternals {
  readonly command: string;
  readonly extraArgs: readonly string[];
  readonly passEnv: readonly string[];
  readonly timeoutSeconds: number;
}

function createCliStream(
  adapter: CliAdapter,
  request: ProviderRequest,
  signal: AbortSignal,
  internals: StreamInternals,
): AsyncIterable<ProviderEvent> {
  return {
    [Symbol.asyncIterator](): AsyncIterator<ProviderEvent> {
      let started = false;
      let done = false;
      let cancelled = false;
      let successEnded = false;
      let queue: ProviderEvent[] = [];
      let failure: { readonly error: unknown } | null = null;
      let waiters: Array<() => void> = [];
      let handle: RunningHandle | null = null;

      const notify = (): void => {
        const pending = waiters;
        waiters = [];
        for (const wake of pending) wake();
      };

      const emit = (event: ProviderEvent): void => {
        if (cancelled || done || failure !== null) return;
        if (event.type === "finish") successEnded = true;
        queue.push(event);
        notify();
      };

      const start = (): void => {
        started = true;
        runDriver(
          adapter,
          request,
          signal,
          internals,
          (value) => {
            handle = value;
          },
          emit,
        ).then(
          () => {
            if (cancelled) return;
            successEnded = true;
            notify();
          },
          (error: unknown) => {
            if (cancelled) return;
            if (signal.aborted) {
              queue = [];
              failure = { error: signal.reason };
            } else {
              failure = { error };
            }
            notify();
          },
        );
      };

      return {
        async next(): Promise<IteratorResult<ProviderEvent>> {
          if (done) return { value: undefined, done: true };
          if (!started) start();
          while (true) {
            if (done || cancelled) {
              done = true;
              return { value: undefined, done: true };
            }
            if (signal.aborted && !successEnded) {
              queue = [];
              failure = { error: signal.reason };
            }
            if (queue.length > 0) {
              const value = queue.shift();
              if (value === undefined) continue;
              return { value, done: false };
            }
            if (failure !== null) {
              done = true;
              throw failure.error;
            }
            if (successEnded) {
              done = true;
              return { value: undefined, done: true };
            }
            await new Promise<void>((resolve) => {
              waiters.push(resolve);
            });
          }
        },
        async return(): Promise<IteratorResult<ProviderEvent>> {
          if (!done) {
            done = true;
            cancelled = true;
            queue = [];
            notify();
            const current = handle;
            if (current !== null) {
              current.stop();
              await current.done;
            }
          }
          return { value: undefined, done: true };
        },
        async throw(error?: unknown): Promise<IteratorResult<ProviderEvent>> {
          done = true;
          cancelled = true;
          queue = [];
          notify();
          const current = handle;
          if (current !== null) current.stop();
          throw error;
        },
      };
    },
  };
}

async function runDriver(
  adapter: CliAdapter,
  request: ProviderRequest,
  signal: AbortSignal,
  internals: StreamInternals,
  setHandle: (handle: RunningHandle) => void,
  emit: (event: ProviderEvent) => void,
): Promise<void> {
  if (signal.aborted) throw signal.reason;
  let scratch: Scratch | null = null;
  let owned = false;
  try {
    const systemText = buildSystem(request);
    let prompt: string;
    let images: readonly CliImage[] = [];
    if (adapter.imageInput === "vibe-acp") {
      const hadImageParts = requestHasImageParts(request);
      const built = buildPromptWithImages(request, MAX_IMAGE_TOTAL_BYTES, {
        maxImages: VIBE_ACP_MAX_IMAGES,
        maxSingleImageBytes: VIBE_ACP_MAX_IMAGE_BYTES,
      });
      images = built.images;
      if (images.length > 0) {
        prompt = built.prompt;
      } else if (hadImageParts) {
        prompt = buildImageUnavailablePrompt(request);
      } else {
        prompt = buildPrompt(request);
      }
    } else if (adapter.imageInput === "none") {
      prompt = buildPrompt(request);
    } else {
      const built = buildPromptWithImages(request, MAX_IMAGE_TOTAL_BYTES);
      prompt = built.prompt;
      images = built.images;
    }
    if (
      Buffer.byteLength(systemText, "utf8") > PROMPT_LIMIT_BYTES ||
      Buffer.byteLength(prompt, "utf8") > PROMPT_LIMIT_BYTES
    ) {
      throw new ProviderError("provider_rejected", CONVERSATION_TOO_LONG);
    }
    const pathVar = process.env["PATH"] ?? "";
    const file = findCommand(internals.command, pathVar);
    if (file === null) {
      throw new ProviderError("provider_unreachable", COMMAND_NOT_INSTALLED);
    }
    let vibeAcpFile: string | null = null;
    if (adapter.imageInput === "vibe-acp" && images.length > 0) {
      vibeAcpFile = findVibeAcpCommand(file, pathVar);
      if (vibeAcpFile === null) {
        images = [];
        prompt = buildImageUnavailablePrompt(request);
        if (Buffer.byteLength(prompt, "utf8") > PROMPT_LIMIT_BYTES) {
          throw new ProviderError("provider_rejected", CONVERSATION_TOO_LONG);
        }
      }
    }

    const activeScratch = createScratch();
    scratch = activeScratch;
    const hasTools = request.tools.length > 0;
    const hasSystem = systemText.trim() !== "";
    const draft = hasTools ? new ReplyDraft() : null;

    if (adapter.imageInput === "vibe-acp" && vibeAcpFile !== null && images.length > 0) {
      const reply = await runVibeAcp({
        vibeAcpFile,
        scratch: activeScratch,
        model: request.model,
        systemText,
        prompt,
        images,
        hasSystem,
        passEnv: internals.passEnv,
        timeoutMs: internals.timeoutSeconds * 1000,
        signal,
        setHandle: (value) => {
          owned = true;
          setHandle(value);
        },
      });
      if (signal.aborted) throw signal.reason;
      if (!hasTools || draft === null) {
        emit({ type: "text_delta", text: reply });
        emit({ type: "finish", reason: "stop" });
        return;
      }
      for (const event of draft.finish(replyEvents(reply))) emit(event);
      return;
    }

    const systemPath = hasSystem ? activeScratch.writeIoFile("system.txt", systemText) : "";
    const schema = hasTools ? replySchema(request.tools) : null;
    let schemaPath = "";
    if (adapter.schemaFile && schema !== null) {
      schemaPath = activeScratch.writeIoFile("schema.json", JSON.stringify(schema));
    }
    let imagePaths: string[] = [];
    if (adapter.imageInput === "files" && images.length > 0) {
      imagePaths = images.map((image, index) =>
        activeScratch.writeIoBytes(`image-${index + 1}${extensionForImageMime(image.mimeType)}`, image.bytes),
      );
    }
    const hasImages = images.length > 0;
    const args = adapter.buildArgs({
      scratch: activeScratch,
      model: request.model,
      extraArgs: internals.extraArgs,
      systemPath,
      hasSystem,
      schemaPath,
      schema,
      hasTools,
      imagePaths,
      hasImages,
    });
    const stdinText =
      adapter.imageInput === "stream-json" && hasImages ? buildClaudeStreamJsonInput(prompt, images) : prompt;
    const env = buildChildEnv(adapter, internals.passEnv, process.env);
    const parser = adapter.createParser();

    let reply: string | undefined;
    let successSeen = false;
    let pendingError: ProviderError | null = null;
    let rememberedError = "";

    const handle = startCommand({
      file,
      args,
      cwd: activeScratch.workDir,
      env,
      stdinText,
      timeoutMs: internals.timeoutSeconds * 1000,
      signal,
      scratch: activeScratch,
      onLine: (line) => {
        if (pendingError !== null) return { stop: true };
        let parsed: unknown;
        try {
          parsed = JSON.parse(line);
        } catch {
          pendingError = protocolError();
          return { stop: true };
        }
        if (!isRecord(parsed)) {
          pendingError = protocolError();
          return { stop: true };
        }
        let update: ParserUpdate;
        try {
          update = parser.parse(parsed);
        } catch {
          pendingError = new ProviderError("provider_rejected", ERROR_MESSAGES["provider_rejected"]);
          return { stop: true };
        }
        if (update.errorText !== undefined && update.errorText !== "") {
          rememberedError = rememberedError === "" ? update.errorText : `${rememberedError}\n${update.errorText}`;
        }
        if (update.reply !== undefined) reply = update.reply;
        if (update.success === true) successSeen = true;
        if (update.forbidden === true) {
          pendingError = new ProviderError("provider_rejected", FORBIDDEN_TOOL_ERROR);
          return { stop: true };
        }
        if (update.failure !== undefined) {
          pendingError = new ProviderError(update.failure.code, update.failure.message);
          return { stop: true };
        }
        if (draft !== null) {
          if (update.draftStart === true) draft.restart();
          if (update.draft !== undefined) {
            for (const event of draft.push(update.draft)) emit(event);
          }
        }
        if (update.partial === true) return { partial: true };
        return undefined;
      },
    });
    owned = true;
    setHandle(handle);
    const result = await handle.result;
    if (result.kind === "aborted" || signal.aborted) throw signal.reason;
    if (pendingError !== null) throw pendingError;
    if (result.stdoutLimitExceeded) throw protocolError();
    if (result.kind === "spawn_error") {
      throw new ProviderError("provider_unreachable", COMMAND_NOT_STARTED);
    }
    if (result.kind === "timeout") {
      throw new ProviderError("provider_timeout", ERROR_MESSAGES["provider_timeout"]);
    }
    if (result.kind === "stopped") {
      throw new ProviderError("provider_rejected", ERROR_MESSAGES["provider_rejected"]);
    }

    const stderrTail = result.stderrTail;
    const errorText =
      rememberedError === "" ? stderrTail : stderrTail === "" ? rememberedError : `${rememberedError}\n${stderrTail}`;

    if (result.termSignal !== null) {
      throw new ProviderError("provider_unavailable", "The provider's command was stopped.");
    }
    if (result.exitCode !== 0) {
      if (adapter.kind === "vibe-cli" && result.exitCode === 2) {
        throw classifyFailure(errorText, "provider_unavailable");
      }
      if (adapter.kind === "vibe-cli" && result.exitCode === 3) {
        throw new ProviderError("provider_rejected", "The provider stopped before it finished its reply.");
      }
      throw classifyFailure(errorText);
    }
    if (adapter.requiresSuccessEvent && !successSeen) throw malformedReplyError();
    if (reply === undefined || reply.trim() === "") throw malformedReplyError();
    if (!hasTools || draft === null) {
      emit({ type: "text_delta", text: reply });
      emit({ type: "finish", reason: "stop" });
      return;
    }
    for (const event of draft.finish(replyEvents(reply))) emit(event);
  } catch (error) {
    if (!owned && scratch !== null) scratch.remove();
    if (signal.aborted) throw signal.reason;
    if (error instanceof ProviderError) throw error;
    throw new ProviderError("provider_rejected", ERROR_MESSAGES["provider_rejected"]);
  }
}
