import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { tmpdir } from "node:os";
import { buildChildEnv, findCommand } from "../providers/cli/process.ts";
import { McpError, rpcError } from "./errors.ts";
import {
  parseIncomingMessage,
  serverRequestResponse,
  type JsonRpcNotification,
  type JsonRpcRequest,
  type JsonRpcServerResponse,
  type McpTransport,
} from "./session.ts";
import { DEFAULT_MAX_RESPONSE_BYTES } from "./http.ts";

const STDIN_END_WAIT_MS = 500;
const TERM_GRACE_MS = 2000;
const KILL_WAIT_MS = 1000;
const POLL_MS = 20;

export interface StdioTransportOptions {
  readonly command: string;
  readonly args: readonly string[];
  readonly env: Readonly<Record<string, string>>;
  readonly passEnv?: readonly string[] | undefined;
  readonly maxResponseBytes?: number | undefined;
}

interface PendingEntry {
  readonly resolve: (value: unknown) => void;
  readonly reject: (error: McpError) => void;
  readonly cleanup: () => void;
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

function signalGroup(pid: number, signal: NodeJS.Signals): void {
  if (pid <= 0) return;
  try {
    process.kill(-pid, signal);
  } catch {
    // The group is already gone.
  }
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/** A stdio MCP transport: newline-delimited JSON over a child process in its own process group. */
export class McpStdioTransport implements McpTransport {
  onClosed: (() => void) | undefined = undefined;
  private readonly maxResponseBytes: number;
  private readonly initialError: McpError | null;
  private readonly child: ChildProcessWithoutNullStreams | null;
  private readonly pid: number;
  private dead = false;
  private closeRequested = false;
  private closePromise: Promise<void> | null = null;
  private exited = false;
  private resolveExit: (() => void) | null = null;
  private readonly exitPromise: Promise<void>;
  private readonly pending = new Map<number, PendingEntry>();
  private lineChunks: Buffer[] = [];
  private lineLength = 0;
  private closedNotified = false;
  private groupTermination: Promise<void> | null = null;

  constructor(options: StdioTransportOptions) {
    this.maxResponseBytes = options.maxResponseBytes ?? DEFAULT_MAX_RESPONSE_BYTES;
    let resolveExit: () => void = () => {};
    this.exitPromise = new Promise<void>((resolve) => {
      resolveExit = resolve;
    });
    this.resolveExit = resolveExit;

    const resolved = findCommand(options.command, process.env["PATH"]);
    if (resolved === null) {
      this.initialError = new McpError("unreachable");
      this.child = null;
      this.pid = 0;
      return;
    }
    const passEnv = (options.passEnv ?? []).filter((name) => !name.startsWith("TAPS_"));
    const env = buildChildEnv({ configHomeEnv: "", fixedEnv: options.env }, passEnv);
    let child: ChildProcessWithoutNullStreams | null = null;
    try {
      child = spawn(resolved, [...options.args], {
        cwd: tmpdir(),
        env,
        detached: true,
        shell: false,
        stdio: ["pipe", "pipe", "pipe"],
      });
    } catch {
      this.initialError = new McpError("closed");
      this.child = null;
      this.pid = 0;
      this.dead = true;
      queueMicrotask(() => this.notifyClosed());
      return;
    }
    this.initialError = null;
    this.child = child;
    this.pid = child.pid ?? 0;
    this.attach(child);
  }

  setProtocolVersion(_version: string): void {
    // stdio has no protocol version header.
  }

  async request(message: JsonRpcRequest, signal: AbortSignal): Promise<unknown> {
    this.ensureUsable();
    if (signal.aborted) throw new McpError("aborted");
    return new Promise<unknown>((resolve, reject) => {
      let onAbort = (): void => {};
      const cleanup = (): void => signal.removeEventListener("abort", onAbort);
      const entry: PendingEntry = { resolve, reject, cleanup };
      onAbort = (): void => {
        const current = this.pending.get(message.id);
        if (current !== entry) return;
        this.pending.delete(message.id);
        cleanup();
        reject(new McpError("aborted"));
      };
      this.pending.set(message.id, entry);
      signal.addEventListener("abort", onAbort, { once: true });
      this.writeLine(message, (error) => {
        if (error === null) return;
        const current = this.pending.get(message.id);
        if (current !== entry) return;
        this.pending.delete(message.id);
        cleanup();
        reject(new McpError("closed"));
      });
    });
  }

  async notify(message: JsonRpcNotification, signal?: AbortSignal): Promise<void> {
    await this.writeMessage(message, signal);
  }

  async respond(message: JsonRpcServerResponse): Promise<void> {
    await this.writeMessage(message, undefined);
  }

  close(): Promise<void> {
    if (this.closePromise !== null) return this.closePromise;
    this.closeRequested = true;
    this.rejectAll(new McpError("closed"));
    this.closePromise = this.doClose();
    return this.closePromise;
  }

  private async doClose(): Promise<void> {
    if (this.child === null) {
      this.dead = true;
      return;
    }
    try {
      this.child.stdin.end();
    } catch {
      // Stdin may already be closed.
    }
    if (!this.exited) {
      let timer: ReturnType<typeof setTimeout> | undefined;
      await Promise.race([
        this.exitPromise,
        new Promise<void>((resolve) => {
          timer = setTimeout(resolve, STDIN_END_WAIT_MS);
        }),
      ]);
      if (timer !== undefined) clearTimeout(timer);
    }
    await this.terminateGroup();
    this.dead = true;
    this.rejectAll(new McpError("closed"));
  }

  private ensureUsable(): void {
    if (this.initialError !== null) throw this.initialError;
    if (this.dead || this.closeRequested) throw new McpError("closed");
  }

  private writeMessage(message: JsonRpcNotification | JsonRpcServerResponse, signal: AbortSignal | undefined): Promise<void> {
    this.ensureUsable();
    if (signal?.aborted) return Promise.reject(new McpError("aborted"));
    return new Promise<void>((resolve, reject) => {
      let settled = false;
      const finish = (error: McpError | null): void => {
        if (settled) return;
        settled = true;
        signal?.removeEventListener("abort", onAbort);
        if (error === null) resolve();
        else reject(error);
      };
      const onAbort = (): void => finish(new McpError("aborted"));
      signal?.addEventListener("abort", onAbort, { once: true });
      this.writeLine(message, (error) => {
        finish(error === null ? null : new McpError("closed"));
      });
    });
  }

  private writeLine(message: unknown, callback: (error: Error | null) => void): void {
    const child = this.child;
    if (child === null || this.dead) {
      callback(new Error("closed"));
      return;
    }
    let line: string;
    try {
      line = `${JSON.stringify(message)}\n`;
    } catch {
      callback(new Error("closed"));
      return;
    }
    try {
      child.stdin.write(line, (error: Error | null | undefined) => {
        callback(error === undefined ? null : error);
      });
    } catch (error) {
      callback(error instanceof Error ? error : new Error("closed"));
    }
  }

  private attach(child: ChildProcessWithoutNullStreams): void {
    child.stdin.on("error", () => {});
    child.stdout.on("error", () => {});
    child.stderr.on("error", () => {});
    child.stderr.on("data", () => {});

    child.stdout.on("data", (chunk: Buffer | string) => {
      if (this.dead) return;
      const buffer = typeof chunk === "string" ? Buffer.from(chunk) : chunk;
      this.feedBuffer(buffer);
    });

    child.on("error", () => {
      this.handleDeath();
    });
    child.on("exit", () => {
      if (!this.exited) {
        this.exited = true;
        this.resolveExit?.();
      }
      if (!this.closeRequested) this.handleDeath();
    });
  }

  private handleDeath(): void {
    if (this.dead) return;
    this.dead = true;
    this.resolveExit?.();
    this.rejectAll(new McpError("closed"));
    this.notifyClosed();
    if (this.pid > 0 && groupExists(this.pid)) {
      void this.terminateGroup();
    }
  }

  private feedBuffer(chunk: Buffer): void {
    this.lineChunks.push(chunk);
    this.lineLength += chunk.length;
    while (!this.dead) {
      let newlineIndex = -1;
      let pos = 0;
      for (const part of this.lineChunks) {
        const index = part.indexOf(0x0a);
        if (index !== -1) {
          newlineIndex = pos + index;
          break;
        }
        pos += part.length;
      }
      if (newlineIndex === -1) {
        if (this.lineLength > this.maxResponseBytes) this.failTooLarge();
        return;
      }
      const lineParts: Buffer[] = [];
      let remaining = newlineIndex;
      while (remaining > 0) {
        const first = this.lineChunks[0];
        if (first === undefined) break;
        if (first.length <= remaining) {
          lineParts.push(first);
          this.lineChunks.shift();
          remaining -= first.length;
        } else {
          lineParts.push(first.subarray(0, remaining));
          this.lineChunks[0] = first.subarray(remaining);
          remaining = 0;
        }
      }
      const next = this.lineChunks[0];
      if (next !== undefined) {
        if (next.length === 1) this.lineChunks.shift();
        else this.lineChunks[0] = next.subarray(1);
      }
      const lineBuffer =
        lineParts.length === 0
          ? Buffer.alloc(0)
          : lineParts.length === 1
            ? (lineParts[0] as Buffer)
            : Buffer.concat(lineParts);
      this.lineLength -= lineBuffer.length + 1;
      if (lineBuffer.length > this.maxResponseBytes) {
        this.failTooLarge();
        return;
      }
      const line = new TextDecoder("utf-8").decode(lineBuffer);
      this.handleLine(line);
    }
  }

  private handleLine(line: string): void {
    let parsed: unknown;
    try {
      parsed = JSON.parse(line);
    } catch {
      // Banners and other non-JSON lines are ignored.
      return;
    }
    const incoming = parseIncomingMessage(parsed);
    if (incoming.kind === "invalid") {
      this.rejectAll(new McpError("protocol"));
      return;
    }
    if (incoming.kind === "notification") return;
    if (incoming.kind === "server_request") {
      const reply = serverRequestResponse(incoming);
      void this.respond(reply).catch(() => {});
      return;
    }
    if (typeof incoming.id !== "number") return;
    const entry = this.pending.get(incoming.id);
    if (entry === undefined) return;
    this.pending.delete(incoming.id);
    entry.cleanup();
    if (incoming.error !== null) {
      entry.reject(rpcError(incoming.error.code, incoming.error.message));
      return;
    }
    entry.resolve(incoming.result);
  }

  private failTooLarge(): void {
    if (this.dead) return;
    this.dead = true;
    this.closeRequested = true;
    this.rejectAll(new McpError("too_large"));
    this.notifyClosed();
    if (this.pid > 0) {
      signalGroup(this.pid, "SIGKILL");
    }
  }

  private terminateGroup(): Promise<void> {
    if (this.groupTermination !== null) return this.groupTermination;
    const pid = this.pid;
    if (pid <= 0 || !groupExists(pid)) {
      this.groupTermination = Promise.resolve();
      return this.groupTermination;
    }
    this.groupTermination = this.terminateGroupNow(pid);
    return this.groupTermination;
  }

  private async terminateGroupNow(pid: number): Promise<void> {
    signalGroup(pid, "SIGTERM");
    const termDeadline = Date.now() + TERM_GRACE_MS;
    while (groupExists(pid) && Date.now() < termDeadline) {
      await sleep(POLL_MS);
    }
    if (groupExists(pid)) {
      signalGroup(pid, "SIGKILL");
      const killDeadline = Date.now() + KILL_WAIT_MS;
      while (groupExists(pid) && Date.now() < killDeadline) {
        await sleep(POLL_MS);
      }
    }
  }

  private rejectAll(error: McpError): void {
    const entries = [...this.pending.values()];
    this.pending.clear();
    for (const entry of entries) {
      entry.cleanup();
      entry.reject(error);
    }
  }

  private notifyClosed(): void {
    if (this.closedNotified) return;
    this.closedNotified = true;
    const callback = this.onClosed;
    this.onClosed = undefined;
    callback?.();
  }
}
