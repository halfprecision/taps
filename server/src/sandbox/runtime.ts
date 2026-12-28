import { existsSync, statSync } from "node:fs";
import { resolve } from "node:path";
import type { ConfiguredSandboxRuntime, DetectedSandboxRuntime } from "../config/sandbox.ts";
import { SandboxError } from "./types.ts";

export interface CommandResult {
  readonly exitCode: number;
  readonly stdout: Uint8Array;
  readonly stderr: Uint8Array;
}

export interface CommandExecOptions {
  readonly timeoutMs?: number;
  readonly signal?: AbortSignal;
  readonly stdin?: Uint8Array | string;
  readonly maxOutputBytes?: number;
}

export type CommandRunner = (argv: readonly string[], options?: CommandExecOptions) => Promise<CommandResult>;
export type WhichFn = (binary: string) => string | null;

const DEFAULT_MAX_OUTPUT_BYTES = 8 * 1024 * 1024;
const CONTAINER_NAME_PATTERN = /^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}$/;

function decodeText(bytes: Uint8Array): string {
  return new TextDecoder().decode(bytes);
}

function killProcess(proc: Bun.Subprocess): void {
  try {
    proc.kill();
  } catch {
    // The process may already have exited.
  }
  const hardKill = setTimeout(() => {
    try {
      proc.kill(9);
    } catch {
      // The process may already have exited.
    }
  }, 250);
  hardKill.unref?.();
}

async function readLimited(
  stream: ReadableStream<Uint8Array> | null | undefined,
  maxBytes: number,
  onExceed: () => void,
): Promise<Uint8Array> {
  if (stream === null || stream === undefined) return new Uint8Array(0);
  const reader = stream.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const next = await reader.read();
      if (next.done) break;
      const chunk = next.value;
      total += chunk.byteLength;
      if (total > maxBytes) {
        onExceed();
        try {
          await reader.cancel();
        } catch {
          // The stream is already being torn down.
        }
        throw new Error("Command output exceeded the size limit.");
      }
      chunks.push(chunk);
    }
  } finally {
    reader.releaseLock();
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return out;
}

/**
 * Runs a command directly from an argv array without a shell. Timeout and
 * abort signals terminate the child, and output is capped per stream.
 */
export const runCommand: CommandRunner = async (
  argv: readonly string[],
  options: CommandExecOptions = {},
): Promise<CommandResult> => {
  if (argv.length === 0) throw new Error("Command argv must not be empty.");
  const maxOutputBytes = options.maxOutputBytes ?? DEFAULT_MAX_OUTPUT_BYTES;
  const hasStdin = options.stdin !== undefined;
  if (hasStdin && options.signal?.aborted === true) throw new Error("Command aborted.");
  const proc = Bun.spawn([...argv], {
    stdin: hasStdin ? "pipe" : "ignore",
    stdout: "pipe",
    stderr: "pipe",
  });

  let timedOut = false;
  let aborted = false;
  let exceedFailure: Error | null = null;
  let timeoutTimer: ReturnType<typeof setTimeout> | undefined;

  const onAbort = (): void => {
    aborted = true;
    killProcess(proc);
  };

  if (options.signal !== undefined) {
    if (options.signal.aborted) onAbort();
    else options.signal.addEventListener("abort", onAbort, { once: true });
  }
  if (options.timeoutMs !== undefined && options.timeoutMs > 0) {
    timeoutTimer = setTimeout(() => {
      timedOut = true;
      killProcess(proc);
    }, options.timeoutMs);
    timeoutTimer.unref?.();
  }

  const onExceed = (): void => {
    exceedFailure = new Error("Command output exceeded the size limit.");
    killProcess(proc);
  };

  let writePromise: Promise<void> = Promise.resolve();
  const stdinSink = proc.stdin;
  if (hasStdin && stdinSink !== undefined && typeof stdinSink !== "number") {
    const input = options.stdin;
    writePromise = (async () => {
      try {
        if (typeof input === "string") stdinSink.write(input);
        else if (input !== undefined) stdinSink.write(input);
        await stdinSink.end();
      } catch {
        // The child may exit before accepting all input.
      }
    })();
  }

  try {
    const [stdout, stderr, exitCode] = await Promise.all([
      readLimited(proc.stdout as ReadableStream<Uint8Array>, maxOutputBytes, onExceed),
      readLimited(proc.stderr as ReadableStream<Uint8Array>, maxOutputBytes, onExceed),
      proc.exited,
    ]);
    await writePromise;
    if (exceedFailure !== null) throw exceedFailure;
    if (timedOut) throw new Error("Command timed out.");
    if (aborted) throw new Error("Command aborted.");
    return { exitCode, stdout, stderr };
  } finally {
    if (timeoutTimer !== undefined) clearTimeout(timeoutTimer);
    if (options.signal !== undefined) options.signal.removeEventListener("abort", onAbort);
  }
};

export function defaultSeccompProfilePath(): string {
  return resolve(import.meta.dir, "../../../sandbox/seccomp-chrome.json");
}

export interface DetectedRuntimeResult {
  readonly runtime: DetectedSandboxRuntime | null;
  readonly available: boolean;
  readonly reason: string | null;
}

const DEFAULT_WHICH: WhichFn = (binary) => Bun.which(binary);

export async function detectRuntime(
  configured: ConfiguredSandboxRuntime,
  deps: { readonly which?: WhichFn; readonly run?: CommandRunner } = {},
): Promise<DetectedRuntimeResult> {
  const which = deps.which ?? DEFAULT_WHICH;
  const run = deps.run ?? runCommand;
  const candidates: readonly DetectedSandboxRuntime[] =
    configured === "auto" ? ["docker", "podman"] : [configured];
  const reasons: string[] = [];
  for (const candidate of candidates) {
    let binary: string | null = null;
    try {
      binary = which(candidate);
    } catch {
      binary = null;
    }
    if (binary === null) {
      reasons.push(`${candidate} is not installed`);
      continue;
    }
    try {
      const result = await run([candidate, "info", "--format", "{{.ServerVersion}}"], {
        timeoutMs: 5000,
      });
      if (result.exitCode === 0) {
        return { runtime: candidate, available: true, reason: null };
      }
      reasons.push(`${candidate} is not reachable`);
    } catch {
      reasons.push(`${candidate} is not reachable`);
    }
  }
  return {
    runtime: null,
    available: false,
    reason: reasons.length === 0 ? "No container runtime is available." : `${reasons.join("; ")}.`,
  };
}

export interface ContainerRunOptions {
  readonly runtime: DetectedSandboxRuntime;
  readonly containerName: string;
  readonly image: string;
  readonly seccompProfilePath: string;
  readonly idleTimeoutSeconds: number;
  readonly displayWidth?: number;
  readonly displayHeight?: number;
  readonly loopbackPorts?: readonly { readonly hostPort: number; readonly containerPort: number }[];
}

function assertPort(port: number, label: string): void {
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new SandboxError("sandbox_start_failed", `${label} must be an integer from 1 to 65535.`);
  }
}

export function buildContainerRunArgs(options: ContainerRunOptions): string[] {
  if (!CONTAINER_NAME_PATTERN.test(options.containerName)) {
    throw new SandboxError("sandbox_start_failed", "The sandbox container name is invalid.");
  }
  const seccomp = options.seccompProfilePath;
  if (
    seccomp.length === 0 ||
    seccomp.includes("\0") ||
    seccomp.includes("\n") ||
    seccomp.includes("\r")
  ) {
    throw new SandboxError("sandbox_start_failed", "The sandbox seccomp profile path is invalid.");
  }
  if (options.image.trim().length === 0) {
    throw new SandboxError("sandbox_start_failed", "The sandbox image name is invalid.");
  }
  const args: string[] = [
    options.runtime,
    "run",
    "--detach",
    "--rm",
    "--init",
    "--name",
    options.containerName,
    "--user",
    "10001:10001",
    "--read-only",
    "--cap-drop=ALL",
    "--security-opt=no-new-privileges:true",
    "--security-opt",
    `seccomp=${seccomp}`,
    "--tmpfs",
    "/tmp:rw,noexec,nosuid,nodev,size=512m,mode=1777",
    "--tmpfs",
    "/dev/shm:rw,noexec,nosuid,nodev,size=1g,mode=1777",
    "--tmpfs",
    "/home/taps:rw,noexec,nosuid,nodev,size=256m,uid=10001,gid=10001,mode=0700",
    "--memory=2g",
    "--cpus=2",
    "--pids-limit=512",
  ];
  for (const mapping of options.loopbackPorts ?? []) {
    assertPort(mapping.hostPort, "Loopback host port");
    assertPort(mapping.containerPort, "Loopback container port");
    args.push("-p", `127.0.0.1:${mapping.hostPort}:${mapping.containerPort}`);
  }
  args.push(
    "-e",
    `TAPS_IDLE_TIMEOUT_SECONDS=${options.idleTimeoutSeconds}`,
    "-e",
    `TAPS_DISPLAY_WIDTH=${options.displayWidth ?? 1280}`,
    "-e",
    `TAPS_DISPLAY_HEIGHT=${options.displayHeight ?? 800}`,
    "-e",
    "TAPS_ENABLE_VNC=1",
    "-e",
    "TAPS_EGRESS_PROXY_ENABLED=1",
    "-e",
    "TAPS_START_URL=about:blank",
    options.image,
  );
  return args;
}

export interface SandboxRuntimeAdapterOptions {
  readonly run?: CommandRunner;
  readonly which?: WhichFn;
}

export interface ExecInContainerOptions extends CommandExecOptions {
  readonly env?: Readonly<Record<string, string>>;
}

export class SandboxRuntimeAdapter {
  private readonly run: CommandRunner;
  private readonly which: WhichFn;

  constructor(options: SandboxRuntimeAdapterOptions = {}) {
    this.run = options.run ?? runCommand;
    this.which = options.which ?? DEFAULT_WHICH;
  }

  detect(configured: ConfiguredSandboxRuntime): Promise<DetectedRuntimeResult> {
    return detectRuntime(configured, { which: this.which, run: this.run });
  }

  async startContainer(options: ContainerRunOptions): Promise<string> {
    let isFile = false;
    try {
      isFile = existsSync(options.seccompProfilePath) && statSync(options.seccompProfilePath).isFile();
    } catch {
      isFile = false;
    }
    if (!isFile) {
      throw new SandboxError("seccomp_profile_missing", "The sandbox seccomp profile is missing.");
    }
    const args = buildContainerRunArgs(options);
    let result: CommandResult;
    try {
      result = await this.run(args, { timeoutMs: 60_000 });
    } catch {
      throw new SandboxError("sandbox_start_failed", "The sandbox container failed to start.");
    }
    if (result.exitCode !== 0) {
      throw new SandboxError("sandbox_start_failed", "The sandbox container failed to start.");
    }
    return decodeText(result.stdout).trim();
  }

  async isContainerRunning(runtime: DetectedSandboxRuntime, containerName: string): Promise<boolean> {
    if (!CONTAINER_NAME_PATTERN.test(containerName)) return false;
    try {
      const result = await this.run([runtime, "inspect", "--format", "{{.State.Running}}", containerName], {
        timeoutMs: 5000,
      });
      return result.exitCode === 0 && decodeText(result.stdout).trim() === "true";
    } catch {
      return false;
    }
  }

  execInContainer(
    runtime: DetectedSandboxRuntime,
    containerName: string,
    argv: readonly string[],
    options: ExecInContainerOptions = {},
  ): Promise<CommandResult> {
    const args: string[] = [runtime, "exec"];
    if (options.stdin !== undefined) args.push("-i");
    for (const [key, value] of Object.entries(options.env ?? {})) {
      if (key.length === 0 || key.includes("\0") || key.includes("=") || value.includes("\0")) {
        throw new SandboxError("sandbox_request_failed", "Invalid sandbox exec environment.");
      }
      args.push("-e", `${key}=${value}`);
    }
    args.push(containerName, ...argv);
    return this.run(args, {
      ...(options.timeoutMs === undefined ? {} : { timeoutMs: options.timeoutMs }),
      ...(options.signal === undefined ? {} : { signal: options.signal }),
      ...(options.stdin === undefined ? {} : { stdin: options.stdin }),
      ...(options.maxOutputBytes === undefined ? {} : { maxOutputBytes: options.maxOutputBytes }),
    });
  }

  async stopContainer(runtime: DetectedSandboxRuntime, containerName: string): Promise<void> {
    if (!CONTAINER_NAME_PATTERN.test(containerName)) return;
    try {
      await this.run([runtime, "stop", "--time", "5", containerName], { timeoutMs: 15_000 });
    } catch {
      // Best-effort cleanup.
    }
  }

  async removeContainer(runtime: DetectedSandboxRuntime, containerName: string): Promise<void> {
    if (!CONTAINER_NAME_PATTERN.test(containerName)) return;
    try {
      await this.run([runtime, "rm", "-f", containerName], { timeoutMs: 10_000 });
    } catch {
      // Best-effort cleanup.
    }
  }
}

export const DEFAULT_SANDBOX_CONTAINER_NAME = "taps-sandbox";
