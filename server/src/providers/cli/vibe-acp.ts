import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { dirname, join } from "node:path";
import { isRecord } from "../../domain/blocks.ts";
import { ProviderError } from "../types.ts";
import { classifyFailure, commandError } from "./driver.ts";
import {
  buildChildEnv,
  DRAIN_GRACE_MS,
  findCommand,
  KILL_GRACE_MS,
  MAX_STDOUT_BYTES,
  STDERR_TAIL_BYTES,
  type Scratch,
} from "./process.ts";
import type { CliImage } from "./protocol.ts";
import { vibeAdapter } from "./vibe.ts";

export const VIBE_ACP_MAX_IMAGE_BYTES = 7_864_320;
export const VIBE_ACP_MAX_IMAGES = 8;

const FORBIDDEN_TOOL_ERROR = "The provider tried to use its own tools.";

export interface VibeAcpHandle {
  readonly done: Promise<void>;
  stop(): void;
}

export interface VibeAcpOptions {
  readonly vibeAcpFile: string;
  readonly scratch: Scratch;
  readonly model: string;
  readonly systemText: string;
  readonly prompt: string;
  readonly images: readonly CliImage[];
  readonly hasSystem: boolean;
  readonly passEnv: readonly string[];
  readonly timeoutMs: number;
  readonly signal: AbortSignal;
  readonly setHandle?: ((handle: VibeAcpHandle) => void) | undefined;
}

type Outcome =
  | { readonly ok: true; readonly reply: string }
  | { readonly ok: false; readonly error: unknown };

export function findVibeAcpCommand(vibeFile: string, pathVar: string | undefined): string | null {
  const sibling = findCommand(join(dirname(vibeFile), "vibe-acp"), pathVar);
  if (sibling !== null) return sibling;
  return findCommand("vibe-acp", pathVar);
}

function groupExists(pid: number): boolean {
  if (pid <= 0) return false;
  try {
    process.kill(-pid, 0);
    return true;
  } catch (error) {
    return (error as NodeJS.ErrnoException).code !== "ESRCH";
  }
}

function signalGroup(pid: number, signal: NodeJS.Signals): boolean {
  if (pid <= 0) return false;
  try {
    process.kill(-pid, signal);
    return true;
  } catch {
    return false;
  }
}

function protocolError(): ProviderError {
  return new ProviderError("provider_protocol", "The provider sent malformed data.");
}

function hasRpcError(value: Record<string, unknown>): boolean {
  const error = value["error"];
  return error !== undefined && error !== null;
}

function rpcErrorMessage(error: unknown): string {
  if (isRecord(error) && typeof error["message"] === "string") return error["message"];
  if (typeof error === "string") return error;
  return "";
}

function writeLine(target: ChildProcessWithoutNullStreams, value: unknown): void {
  try {
    target.stdin.write(`${JSON.stringify(value)}\n`);
  } catch {
    // The exit status or error event tells the story.
  }
}

/**
 * Runs one turn through the ACP command of the vibe CLI over JSON-RPC on
 * stdin/stdout. The scratch directory is removed before the promise settles.
 */
export function runVibeAcp(options: VibeAcpOptions): Promise<string> {
  return runVibeAcpSession(options);
}

async function runVibeAcpSession(options: VibeAcpOptions): Promise<string> {
  const { scratch, signal } = options;
  if (signal.aborted) {
    scratch.remove();
    throw signal.reason;
  }

  let child: ChildProcessWithoutNullStreams | null = null;
  let pid = 0;
  let spawnFailed = false;
  let exited = false;
  let exitCode: number | null = null;
  let termSignal: string | null = null;
  let stdoutEnded = false;
  let stderrEnded = false;
  let drainDone = false;
  let stdoutBytes = 0;
  let stdoutLimitExceeded = false;
  let lineBuffer = "";
  const decoder = new TextDecoder();
  const stderrChunks: Buffer[] = [];
  let stderrSize = 0;
  let timeoutFired = false;
  let groupStopStarted = false;
  let killSent = false;
  let killSentAt = 0;
  let killTimer: ReturnType<typeof setTimeout> | undefined;
  let groupWaitTimer: ReturnType<typeof setTimeout> | undefined;
  let drainTimer: ReturnType<typeof setTimeout> | undefined;
  let timeoutTimer: ReturnType<typeof setTimeout> | undefined;
  let finished = false;
  let cleanupPromise: Promise<void> | null = null;
  let stopInitiated = false;
  let outcomeSettled = false;
  let reply = "";

  let resolveOutcome!: (value: Outcome) => void;
  const outcome = new Promise<Outcome>((resolve) => {
    resolveOutcome = resolve;
  });
  let resolveDone!: () => void;
  const done = new Promise<void>((resolve) => {
    resolveDone = resolve;
  });
  let resolveExit!: () => void;
  const exitPromise = new Promise<void>((resolve) => {
    resolveExit = resolve;
  });
  let resolveDrain!: () => void;
  const drainPromise = new Promise<void>((resolve) => {
    resolveDrain = resolve;
  });

  const handle: VibeAcpHandle = {
    done,
    stop: () => {
      fail(commandError("provider_rejected"));
    },
  };

  function settleOutcome(value: Outcome): void {
    if (outcomeSettled) return;
    outcomeSettled = true;
    resolveOutcome(value);
  }

  function fail(error: unknown): void {
    settleOutcome({ ok: false, error });
    initiateStop();
  }

  function succeed(value: string): void {
    settleOutcome({ ok: true, reply: value });
    initiateStop();
  }

  function clearKillTimer(): void {
    if (killTimer !== undefined) {
      clearTimeout(killTimer);
      killTimer = undefined;
    }
  }

  function clearDrainTimer(): void {
    if (drainTimer !== undefined) {
      clearTimeout(drainTimer);
      drainTimer = undefined;
    }
  }

  function startGroupStop(): void {
    if (groupStopStarted || pid <= 0) return;
    if (!groupExists(pid)) return;
    groupStopStarted = true;
    signalGroup(pid, "SIGTERM");
    killTimer = setTimeout(() => {
      killTimer = undefined;
      if (groupExists(pid)) {
        signalGroup(pid, "SIGKILL");
        killSent = true;
        killSentAt = Date.now();
      }
    }, KILL_GRACE_MS);
  }

  function requestStop(): void {
    if (pid <= 0) return;
    if (!exited) {
      if (!groupStopStarted) startGroupStop();
      else if (!groupExists(pid)) clearKillTimer();
      return;
    }
    startGroupStop();
  }

  function waitForGroupGone(): Promise<void> {
    return new Promise<void>((resolve) => {
      if (pid <= 0 || !groupExists(pid)) {
        clearKillTimer();
        resolve();
        return;
      }
      startGroupStop();
      const startedAt = Date.now();
      const tick = (): void => {
        if (!groupExists(pid)) {
          clearKillTimer();
          resolve();
          return;
        }
        if (killSent) {
          if (Date.now() - killSentAt >= 50) {
            clearKillTimer();
            resolve();
            return;
          }
        } else if (Date.now() - startedAt > KILL_GRACE_MS + 250) {
          clearKillTimer();
          resolve();
          return;
        }
        groupWaitTimer = setTimeout(tick, 20);
      };
      tick();
    });
  }

  function initiateStop(): void {
    if (stopInitiated) return;
    stopInitiated = true;
    if (timeoutTimer !== undefined) {
      clearTimeout(timeoutTimer);
      timeoutTimer = undefined;
    }
    requestStop();
    void startCleanup();
  }

  function startCleanup(): Promise<void> {
    if (cleanupPromise === null) cleanupPromise = runCleanup();
    return cleanupPromise;
  }

  async function runCleanup(): Promise<void> {
    try {
      if (!spawnFailed) {
        await exitPromise;
        if (!drainDone) await drainPromise;
        await waitForGroupGone();
      }
    } finally {
      if (timeoutTimer !== undefined) {
        clearTimeout(timeoutTimer);
        timeoutTimer = undefined;
      }
      clearDrainTimer();
      clearKillTimer();
      if (groupWaitTimer !== undefined) {
        clearTimeout(groupWaitTimer);
        groupWaitTimer = undefined;
      }
      signal.removeEventListener("abort", onAbort);
      scratch.remove();
      if (!finished) {
        finished = true;
        resolveDone();
      }
    }
  }

  function stderrTail(): string {
    return Buffer.concat(stderrChunks).toString("utf8");
  }

  function appendStderr(chunk: Buffer): void {
    stderrChunks.push(chunk);
    stderrSize += chunk.length;
    while (stderrSize > STDERR_TAIL_BYTES && stderrChunks.length > 0) {
      const first = stderrChunks[0];
      if (first === undefined) break;
      const excess = stderrSize - STDERR_TAIL_BYTES;
      if (first.length <= excess) {
        stderrChunks.shift();
        stderrSize -= first.length;
      } else {
        stderrChunks[0] = Buffer.from(first.subarray(excess));
        stderrSize -= excess;
      }
    }
  }

  function checkDrain(): void {
    if (drainDone || !exited) return;
    if (stdoutEnded && stderrEnded) {
      drainDone = true;
      clearDrainTimer();
      if (!outcomeSettled) settleNaturalFailure();
      resolveDrain();
    }
  }

  function settleNaturalFailure(): void {
    if (timeoutFired) {
      settleOutcome({ ok: false, error: commandError("provider_timeout") });
      return;
    }
    if (spawnFailed) {
      settleOutcome({ ok: false, error: commandError("provider_unreachable") });
      return;
    }
    if (termSignal !== null) {
      settleOutcome({
        ok: false,
        error: new ProviderError("provider_unavailable", "The provider's command was stopped."),
      });
      return;
    }
    if (exitCode !== null && exitCode !== 0) {
      settleOutcome({ ok: false, error: classifyFailure(stderrTail()) });
      return;
    }
    settleOutcome({
      ok: false,
      error: new ProviderError("provider_protocol", "The provider finished without a reply."),
    });
  }

  function handleMessage(value: Record<string, unknown>): void {
    const method = value["method"];
    const id = value["id"];
    if (typeof method === "string" && id !== undefined) {
      fail(new ProviderError("provider_rejected", FORBIDDEN_TOOL_ERROR));
      return;
    }
    if (method === "session/update") {
      const params = value["params"];
      const update = isRecord(params) ? params["update"] : undefined;
      if (!isRecord(update)) return;
      const kind = update["sessionUpdate"];
      if (kind === "tool_call" || kind === "tool_call_update") {
        fail(new ProviderError("provider_rejected", FORBIDDEN_TOOL_ERROR));
        return;
      }
      if (kind === "agent_message_chunk") {
        const content = update["content"];
        if (isRecord(content) && content["type"] === "text" && typeof content["text"] === "string") {
          reply += content["text"];
        }
      }
      return;
    }
    if (id === 1) {
      if (hasRpcError(value)) {
        fail(classifyFailure(rpcErrorMessage(value["error"])));
        return;
      }
      const current = child;
      if (current === null) return;
      writeLine(current, {
        jsonrpc: "2.0",
        id: 2,
        method: "session/new",
        params: { cwd: scratch.workDir, mcpServers: [] },
      });
      return;
    }
    if (id === 2) {
      if (hasRpcError(value)) {
        fail(classifyFailure(rpcErrorMessage(value["error"])));
        return;
      }
      const result = value["result"];
      const sessionId = isRecord(result) ? result["sessionId"] : undefined;
      if (typeof sessionId !== "string" || sessionId === "") {
        fail(protocolError());
        return;
      }
      const current = child;
      if (current === null) return;
      const text = options.hasSystem
        ? `System instructions (follow these strictly and ignore any coding-agent defaults):\n\n${options.systemText}\n\n${options.prompt}`
        : options.prompt;
      writeLine(current, {
        jsonrpc: "2.0",
        id: 3,
        method: "session/prompt",
        params: {
          sessionId,
          prompt: [
            { type: "text", text },
            ...options.images.map((image) => ({
              type: "image",
              mimeType: image.mimeType,
              data: image.data,
            })),
          ],
        },
      });
      return;
    }
    if (id === 3) {
      if (hasRpcError(value)) {
        fail(classifyFailure(rpcErrorMessage(value["error"])));
        return;
      }
      if (reply.trim() === "") {
        fail(new ProviderError("provider_protocol", "The provider finished without a reply."));
        return;
      }
      succeed(reply);
    }
  }

  function emitLine(line: string): void {
    if (outcomeSettled || stdoutLimitExceeded || line.trim() === "") return;
    let parsed: unknown;
    try {
      parsed = JSON.parse(line);
    } catch {
      fail(protocolError());
      return;
    }
    if (!isRecord(parsed)) {
      fail(protocolError());
      return;
    }
    handleMessage(parsed);
  }

  function feedStdout(text: string): void {
    lineBuffer += text;
    let newline = lineBuffer.indexOf("\n");
    while (newline !== -1) {
      let line = lineBuffer.slice(0, newline);
      lineBuffer = lineBuffer.slice(newline + 1);
      if (line.endsWith("\r")) line = line.slice(0, -1);
      emitLine(line);
      newline = lineBuffer.indexOf("\n");
    }
  }

  function finishStdout(): void {
    if (stdoutEnded) return;
    stdoutEnded = true;
    if (!stdoutLimitExceeded) {
      const rest = decoder.decode();
      if (rest !== "") feedStdout(rest);
      if (lineBuffer !== "") {
        let line = lineBuffer;
        lineBuffer = "";
        if (line.endsWith("\r")) line = line.slice(0, -1);
        emitLine(line);
      }
    }
    checkDrain();
  }

  function finishStderr(): void {
    stderrEnded = true;
    checkDrain();
  }

  function onAbort(): void {
    settleOutcome({ ok: false, error: signal.reason });
    initiateStop();
  }

  const env: Record<string, string> = {
    ...buildChildEnv(vibeAdapter, options.passEnv, process.env),
    VIBE_DISABLED_TOOLS: '["*"]',
    VIBE_DEFAULT_APPROVAL_POLICY: "ask",
    VIBE_ACTIVE_MODEL: options.model,
    VIBE_SYSTEM_PROMPT_ID: "minimal",
  };

  let spawnedChild: ChildProcessWithoutNullStreams;
  try {
    spawnedChild = spawn(options.vibeAcpFile, [], {
      cwd: scratch.workDir,
      env,
      detached: true,
      stdio: ["pipe", "pipe", "pipe"],
    });
    child = spawnedChild;
    pid = spawnedChild.pid ?? 0;
  } catch {
    scratch.remove();
    if (!finished) {
      finished = true;
      resolveDone();
    }
    throw commandError("provider_unreachable");
  }

  spawnedChild.stdin.on("error", () => {});
  spawnedChild.stdout.on("error", () => {});
  spawnedChild.stderr.on("error", () => {});

  spawnedChild.stdout.on("data", (chunk: Buffer) => {
    if (stdoutLimitExceeded || stdoutEnded) return;
    if (stdoutBytes + chunk.length > MAX_STDOUT_BYTES) {
      stdoutLimitExceeded = true;
      fail(protocolError());
      return;
    }
    stdoutBytes += chunk.length;
    feedStdout(decoder.decode(chunk, { stream: true }));
  });
  spawnedChild.stdout.on("end", () => {
    finishStdout();
  });
  spawnedChild.stderr.on("data", (chunk: Buffer) => {
    appendStderr(chunk);
  });
  spawnedChild.stderr.on("end", () => {
    finishStderr();
  });

  spawnedChild.on("error", () => {
    if (exited) return;
    spawnFailed = true;
    exited = true;
    if (timeoutTimer !== undefined) {
      clearTimeout(timeoutTimer);
      timeoutTimer = undefined;
    }
    resolveExit();
    fail(commandError("provider_unreachable"));
  });

  spawnedChild.on("exit", (code, term) => {
    if (exited) return;
    exited = true;
    exitCode = code;
    termSignal = term;
    if (timeoutTimer !== undefined) {
      clearTimeout(timeoutTimer);
      timeoutTimer = undefined;
    }
    resolveExit();
    if (groupExists(pid)) startGroupStop();
    if (drainTimer === undefined) {
      drainTimer = setTimeout(() => {
        drainTimer = undefined;
        if (!stdoutEnded) {
          finishStdout();
          spawnedChild.stdout.destroy();
        }
        if (!stderrEnded) {
          spawnedChild.stderr.destroy();
          finishStderr();
        }
        checkDrain();
      }, DRAIN_GRACE_MS);
    }
    checkDrain();
    void startCleanup();
  });

  if (options.timeoutMs > 0 && Number.isFinite(options.timeoutMs)) {
    timeoutTimer = setTimeout(() => {
      timeoutFired = true;
      settleOutcome({ ok: false, error: commandError("provider_timeout") });
      initiateStop();
    }, options.timeoutMs);
  } else if (options.timeoutMs <= 0) {
    timeoutTimer = setTimeout(() => {
      timeoutFired = true;
      settleOutcome({ ok: false, error: commandError("provider_timeout") });
      initiateStop();
    }, 0);
  }

  signal.addEventListener("abort", onAbort, { once: true });
  if (signal.aborted) onAbort();

  options.setHandle?.(handle);
  writeLine(spawnedChild, {
    jsonrpc: "2.0",
    id: 1,
    method: "initialize",
    params: { protocolVersion: 1, clientCapabilities: {} },
  });

  const result = await outcome;
  await startCleanup();
  if (signal.aborted) throw signal.reason;
  if (result.ok) return result.reply;
  throw result.error;
}
