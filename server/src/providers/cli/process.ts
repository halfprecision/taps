import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { accessSync, chmodSync, constants, mkdirSync, mkdtempSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

export const PROMPT_LIMIT_BYTES = 1_000_000;
export const MAX_STDOUT_BYTES = 4 * 1024 * 1024;
export const MAX_PARTIAL_BYTES = 64 * 1024 * 1024;
export const STDERR_TAIL_BYTES = 16 * 1024;
export const KILL_GRACE_MS = 2_000;
export const DRAIN_GRACE_MS = 1_000;

const ALLOWED_ENV = [
  "HOME",
  "PATH",
  "USER",
  "LOGNAME",
  "SHELL",
  "LANG",
  "LANGUAGE",
  "TZ",
  "TMPDIR",
  "TERM",
  "SSL_CERT_FILE",
  "SSL_CERT_DIR",
  "NODE_EXTRA_CA_CERTS",
  "HTTP_PROXY",
  "HTTPS_PROXY",
  "NO_PROXY",
  "ALL_PROXY",
  "http_proxy",
  "https_proxy",
  "no_proxy",
  "all_proxy",
] as const;

export interface Scratch {
  readonly dir: string;
  readonly workDir: string;
  readonly ioDir: string;
  writeIoFile(name: string, text: string): string;
  writeIoBytes(name: string, bytes: Uint8Array): string;
  remove(): void;
}

export function createScratch(): Scratch {
  const dir = mkdtempSync(join(tmpdir(), "taps-cli-"));
  chmodSync(dir, 0o700);
  const workDir = join(dir, "work");
  const ioDir = join(dir, "io");
  mkdirSync(workDir, { mode: 0o700 });
  chmodSync(workDir, 0o700);
  mkdirSync(ioDir, { mode: 0o700 });
  chmodSync(ioDir, 0o700);
  let removed = false;
  return {
    dir,
    workDir,
    ioDir,
    writeIoFile(name: string, text: string): string {
      const path = join(ioDir, name);
      writeFileSync(path, text, { mode: 0o600 });
      chmodSync(path, 0o600);
      return path;
    },
    writeIoBytes(name: string, bytes: Uint8Array): string {
      const path = join(ioDir, name);
      writeFileSync(path, bytes, { mode: 0o600 });
      chmodSync(path, 0o600);
      return path;
    },
    remove(): void {
      if (removed) return;
      removed = true;
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch {
        // Best effort cleanup.
      }
    },
  };
}

function isExecutableFile(path: string): boolean {
  try {
    if (!statSync(path).isFile()) return false;
    accessSync(path, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

/** Resolves a configured command to an absolute path, or null when it cannot be found. */
export function findCommand(command: string, pathVar: string | undefined): string | null {
  if (command.startsWith("/")) {
    return isExecutableFile(command) ? command : null;
  }
  if (command.includes("/")) return null;
  const path = pathVar ?? "";
  for (const entry of path.split(":")) {
    if (entry === "" || !entry.startsWith("/")) continue;
    const candidate = join(entry, command);
    if (isExecutableFile(candidate)) return candidate;
  }
  return null;
}

export interface ChildEnvAdapter {
  readonly configHomeEnv: string;
  readonly fixedEnv: Readonly<Record<string, string>>;
}

/** Builds the child environment from the allowlist, config home, passEnv and fixed variables. */
export function buildChildEnv(
  adapter: ChildEnvAdapter,
  passEnv: readonly string[],
  source: Readonly<Record<string, string | undefined>> = process.env,
): Record<string, string> {
  const env: Record<string, string> = {};
  for (const name of ALLOWED_ENV) {
    const value = source[name];
    if (value !== undefined) env[name] = value;
  }
  for (const [name, value] of Object.entries(source)) {
    if (value === undefined) continue;
    if (name.startsWith("LC_") || name.startsWith("XDG_")) env[name] = value;
  }
  const home = source[adapter.configHomeEnv];
  if (home !== undefined) env[adapter.configHomeEnv] = home;
  for (const name of passEnv) {
    const value = source[name];
    if (value !== undefined) env[name] = value;
  }
  for (const [name, value] of Object.entries(adapter.fixedEnv)) {
    env[name] = value;
  }
  return env;
}

export interface CommandOptions {
  readonly file: string;
  readonly args: readonly string[];
  readonly cwd: string;
  readonly env: Readonly<Record<string, string>>;
  readonly stdinText: string;
  readonly timeoutMs: number;
  readonly signal: AbortSignal;
  readonly scratch: Scratch;
  readonly onLine: (line: string) => { readonly stop?: boolean; readonly partial?: boolean } | undefined | void;
}

export type CommandResultKind = "exited" | "spawn_error" | "timeout" | "aborted" | "stopped";

export interface CommandResult {
  readonly kind: CommandResultKind;
  readonly exitCode: number | null;
  readonly termSignal: string | null;
  readonly signaledByUs: boolean;
  readonly stdoutLimitExceeded: boolean;
  readonly stderrTail: string;
}

export interface CommandHandle {
  readonly result: Promise<CommandResult>;
  readonly done: Promise<void>;
  stop(): void;
}

interface ActiveCommand {
  stop(): void;
  readonly done: Promise<void>;
}

const activeCommands = new Set<ActiveCommand>();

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

/**
 * Starts a command in its own process group and streams its stdout lines to
 * `onLine`. `result` settles with the outcome; `done` settles after the child
 * and its group are gone and the scratch directory is removed.
 */
export function startCommand(options: CommandOptions): CommandHandle {
  let resolveResult!: (result: CommandResult) => void;
  const result = new Promise<CommandResult>((resolve) => {
    resolveResult = resolve;
  });
  let resolveDone!: () => void;
  const done = new Promise<void>((resolve) => {
    resolveDone = resolve;
  });

  let resultResolved = false;
  const settleResult = (value: CommandResult): void => {
    if (resultResolved) return;
    resultResolved = true;
    resolveResult(value);
  };

  const scratch = options.scratch;
  const emptyResult = (kind: CommandResultKind): CommandResult => ({
    kind,
    exitCode: null,
    termSignal: null,
    signaledByUs: false,
    stdoutLimitExceeded: false,
    stderrTail: "",
  });

  if (options.signal.aborted) {
    scratch.remove();
    settleResult(emptyResult("aborted"));
    resolveDone();
    return { result, done, stop: () => {} };
  }

  let child: ChildProcessWithoutNullStreams | null = null;
  let pid = 0;
  let exited = false;
  let spawnFailed = false;
  let exitCode: number | null = null;
  let termSignal: string | null = null;
  let resolveExit!: () => void;
  const exitPromise = new Promise<void>((resolve) => {
    resolveExit = resolve;
  });

  let stdoutEnded = false;
  let stderrEnded = false;
  let drainDone = false;
  let resolveDrain!: () => void;
  const drainPromise = new Promise<void>((resolve) => {
    resolveDrain = resolve;
  });
  let drainTimer: ReturnType<typeof setTimeout> | undefined;

  let stdoutBytes = 0;
  let partialBytes = 0;
  let stdoutLimitExceeded = false;
  let lineBuffer = "";
  const decoder = new TextDecoder();
  const stderrChunks: Buffer[] = [];
  let stderrSize = 0;

  let timeoutFired = false;
  let stoppedByDriver = false;
  let handleStopRequested = false;
  let leaderSignaledByUs = false;
  let groupStopStarted = false;
  let killSent = false;
  let killSentAt = 0;
  let killTimer: ReturnType<typeof setTimeout> | undefined;
  let groupWaitTimer: ReturnType<typeof setTimeout> | undefined;
  let cleanupStarted = false;
  let finished = false;

  const tailText = (): string => Buffer.concat(stderrChunks).toString("utf8");

  const clearKillTimer = (): void => {
    if (killTimer !== undefined) {
      clearTimeout(killTimer);
      killTimer = undefined;
    }
  };

  const clearDrainTimer = (): void => {
    if (drainTimer !== undefined) {
      clearTimeout(drainTimer);
      drainTimer = undefined;
    }
  };

  const startGroupStop = (): void => {
    if (groupStopStarted || pid <= 0) return;
    if (!groupExists(pid)) return;
    groupStopStarted = true;
    if (!exited && signalGroup(pid, "SIGTERM")) leaderSignaledByUs = true;
    else signalGroup(pid, "SIGTERM");
    killTimer = setTimeout(() => {
      killTimer = undefined;
      if (groupExists(pid)) {
        if (!exited && signalGroup(pid, "SIGKILL")) leaderSignaledByUs = true;
        else signalGroup(pid, "SIGKILL");
        killSent = true;
        killSentAt = Date.now();
      }
    }, KILL_GRACE_MS);
  };

  const requestStop = (): void => {
    if (pid <= 0) return;
    if (!exited) {
      if (!groupStopStarted) startGroupStop();
      else if (!groupExists(pid)) clearKillTimer();
      return;
    }
    startGroupStop();
  };

  let timeoutTimer: ReturnType<typeof setTimeout> | undefined;

  const startCleanup = (): void => {
    if (cleanupStarted) return;
    cleanupStarted = true;
    void cleanup();
  };

  const finishStdout = (): void => {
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
  };

  const finishStderr = (): void => {
    stderrEnded = true;
    checkDrain();
  };

  const checkDrain = (): void => {
    if (drainDone || !exited) return;
    if (stdoutEnded && stderrEnded) {
      drainDone = true;
      clearDrainTimer();
      resolveDrain();
    }
  };

  const emitLine = (line: string): void => {
    if (line.trim() === "") return;
    if (stoppedByDriver || stdoutLimitExceeded) return;
    const action = options.onLine(line);
    if (action !== undefined && action.partial === true && !stdoutLimitExceeded) {
      const bytes = Buffer.byteLength(line, "utf8") + 1;
      stdoutBytes = Math.max(0, stdoutBytes - bytes);
      partialBytes += bytes;
      if (partialBytes > MAX_PARTIAL_BYTES) {
        stdoutLimitExceeded = true;
        requestStop();
        startCleanup();
        return;
      }
    }
    if (action !== undefined && action.stop === true && !stoppedByDriver) {
      stoppedByDriver = true;
      requestStop();
      startCleanup();
    }
  };

  const feedStdout = (text: string): void => {
    lineBuffer += text;
    let newline = lineBuffer.indexOf("\n");
    while (newline !== -1) {
      let line = lineBuffer.slice(0, newline);
      lineBuffer = lineBuffer.slice(newline + 1);
      if (line.endsWith("\r")) line = line.slice(0, -1);
      emitLine(line);
      newline = lineBuffer.indexOf("\n");
    }
  };

  const makeResult = (): CommandResult => ({
    kind: spawnFailed
      ? "spawn_error"
      : timeoutFired
        ? "timeout"
        : stoppedByDriver || stdoutLimitExceeded || handleStopRequested
          ? "stopped"
          : "exited",
    exitCode,
    termSignal,
    signaledByUs: leaderSignaledByUs,
    stdoutLimitExceeded,
    stderrTail: tailText(),
  });

  const waitForGroupGone = (): Promise<void> => {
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
  };

  const cleanup = async (): Promise<void> => {
    try {
      if (!spawnFailed) {
        await exitPromise;
        if (!drainDone) await drainPromise;
        await waitForGroupGone();
      }
    } finally {
      clearTimeout(timeoutTimer);
      clearDrainTimer();
      clearKillTimer();
      if (groupWaitTimer !== undefined) clearTimeout(groupWaitTimer);
      options.signal.removeEventListener("abort", onAbort);
      scratch.remove();
      activeCommands.delete(active);
      if (!resultResolved) settleResult(makeResult());
      if (!finished) {
        finished = true;
        resolveDone();
      }
    }
  };

  const onAbort = (): void => {
    // Signal synchronously, then let the pending stream reject right away.
    requestStop();
    clearTimeout(timeoutTimer);
    settleResult({
      kind: "aborted",
      exitCode,
      termSignal,
      signaledByUs: leaderSignaledByUs,
      stdoutLimitExceeded,
      stderrTail: tailText(),
    });
    startCleanup();
  };

  const active: ActiveCommand = {
    stop: () => {
      handleStopRequested = true;
      requestStop();
      startCleanup();
    },
    done,
  };
  activeCommands.add(active);

  try {
    child = spawn(options.file, [...options.args], {
      cwd: options.cwd,
      env: { ...options.env },
      detached: true,
      stdio: ["pipe", "pipe", "pipe"],
    });
    pid = child.pid ?? 0;
  } catch {
    spawnFailed = true;
    exited = true;
    resolveExit();
    settleResult(emptyResult("spawn_error"));
    scratch.remove();
    activeCommands.delete(active);
    finished = true;
    resolveDone();
    return { result, done, stop: () => {} };
  }

  const spawnedChild = child;
  spawnedChild.stdin.on("error", () => {});
  try {
    spawnedChild.stdin.end(options.stdinText);
  } catch {
    // The exit status tells the story.
  }
  spawnedChild.stdout.on("error", () => {});
  spawnedChild.stderr.on("error", () => {});

  spawnedChild.stdout.on("data", (chunk: Buffer) => {
    if (stdoutLimitExceeded || stdoutEnded) return;
    if (stdoutBytes + chunk.length > MAX_STDOUT_BYTES) {
      stdoutLimitExceeded = true;
      requestStop();
      startCleanup();
      return;
    }
    stdoutBytes += chunk.length;
    feedStdout(decoder.decode(chunk, { stream: true }));
  });
  spawnedChild.stdout.on("end", () => {
    finishStdout();
  });
  spawnedChild.stderr.on("data", (chunk: Buffer) => {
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
  });
  spawnedChild.stderr.on("end", () => {
    finishStderr();
  });

  spawnedChild.on("error", () => {
    if (exited) return;
    spawnFailed = true;
    exited = true;
    clearTimeout(timeoutTimer);
    resolveExit();
    startCleanup();
  });

  spawnedChild.on("exit", (code, signal) => {
    if (exited) return;
    exited = true;
    exitCode = code;
    termSignal = signal;
    clearTimeout(timeoutTimer);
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
          finishStderr();
          spawnedChild.stderr.destroy();
        }
        checkDrain();
      }, DRAIN_GRACE_MS);
    }
    checkDrain();
    startCleanup();
  });

  if (options.timeoutMs > 0 && Number.isFinite(options.timeoutMs)) {
    timeoutTimer = setTimeout(() => {
      timeoutFired = true;
      requestStop();
      startCleanup();
    }, options.timeoutMs);
  } else if (options.timeoutMs <= 0) {
    timeoutTimer = setTimeout(() => {
      timeoutFired = true;
      requestStop();
      startCleanup();
    }, 0);
  }

  options.signal.addEventListener("abort", onAbort, { once: true });
  if (options.signal.aborted) onAbort();

  return {
    result,
    done,
    stop: () => active.stop(),
  };
}

/** Stops every running command and resolves once they are gone and cleaned up. */
export async function stopAllCommands(): Promise<void> {
  const entries = [...activeCommands];
  if (entries.length === 0) return;
  for (const entry of entries) entry.stop();
  await new Promise<void>((resolve) => {
    let settled = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const finish = (): void => {
      if (settled) return;
      settled = true;
      if (timer !== undefined) clearTimeout(timer);
      resolve();
    };
    timer = setTimeout(finish, KILL_GRACE_MS + DRAIN_GRACE_MS + 500);
    void Promise.all(entries.map((entry) => entry.done)).then(finish, finish);
  });
}
