import { DEFAULT_COMMANDS, DEFAULT_NAMES } from "../config/providers.ts";
import { isRecord } from "../domain/blocks.ts";
import type { ManagedProviderKind } from "../store/providers.ts";
import { claudeAdapter } from "./cli/claude.ts";
import { codexAdapter } from "./cli/codex.ts";
import type { CliAdapter } from "./cli/driver.ts";
import { buildChildEnv, createScratch, findCommand, startCommand, type CommandResultKind } from "./cli/process.ts";
import { vibeAdapter } from "./cli/vibe.ts";
import { fetchModels, type ModelList, type ProviderModel } from "./models.ts";

export type DetectedState = "ready" | "unverified" | "needs_step" | "not_allowed";
export type DetectedReason = "signed_out" | "command_missing" | "no_models" | "cli_disabled";

export interface DetectedProvider {
  readonly id: string;
  readonly kind: ManagedProviderKind;
  readonly preset: string | null;
  readonly name: string;
  readonly baseUrl: string | null;
  readonly state: DetectedState;
  readonly reason: DetectedReason | null;
  readonly message: string | null;
  readonly models: readonly ProviderModel[];
  readonly suggestedModel: string | null;
}

export interface ProviderDetectorOptions {
  readonly allowCli: boolean;
  readonly readonly: boolean;
  readonly ollamaBaseUrl?: string | undefined;
  readonly commandTimeoutMs?: number | undefined;
}

export type CliKind = Exclude<ManagedProviderKind, "chat-completions" | "openai-responses">;

const DEFAULT_OLLAMA_BASE_URL = "http://127.0.0.1:11434/v1";
const DEFAULT_COMMAND_TIMEOUT_MS = 5000;
const OLLAMA_TIMEOUT_MS = 1000;
const CACHE_MS = 15_000;
const CLI_DISABLED_MESSAGE = "Command-line providers are turned off on this server.";
const SIGNED_OUT_MESSAGE = "Not signed in on the server.";
const VIBE_MISSING_MESSAGE = "Only the editor version is installed. The vibe command is missing on the server.";
const OLLAMA_NO_MODELS_MESSAGE = "Ollama has no models yet.";

const CLAUDE_MODELS: readonly ProviderModel[] = [
  { id: "sonnet", name: "Claude Sonnet" },
  { id: "opus", name: "Claude Opus" },
  { id: "haiku", name: "Claude Haiku" },
];

interface ProgramOutput {
  readonly kind: CommandResultKind;
  readonly exitCode: number | null;
  readonly text: string;
  readonly stdoutLimitExceeded: boolean;
}

function adapterFor(kind: CliKind): CliAdapter {
  if (kind === "claude-cli") return claudeAdapter;
  if (kind === "codex-cli") return codexAdapter;
  return vibeAdapter;
}

function findProgram(command: string): string | null {
  return findCommand(command, process.env["PATH"] ?? "");
}

async function runProgram(
  kind: CliKind,
  file: string,
  args: readonly string[],
  timeoutMs: number,
  signal?: AbortSignal,
): Promise<ProgramOutput> {
  const scratch = createScratch();
  const lines: string[] = [];
  const commandSignal = signal ?? new AbortController().signal;
  const handle = startCommand({
    file,
    args,
    cwd: scratch.workDir,
    env: buildChildEnv(adapterFor(kind), [], process.env),
    stdinText: "",
    timeoutMs,
    signal: commandSignal,
    scratch,
    onLine: (line) => {
      lines.push(line);
    },
  });
  const result = await handle.result;
  await handle.done;
  if (signal?.aborted) throw signal.reason;
  return {
    kind: result.kind,
    exitCode: result.exitCode,
    text: lines.join("\n"),
    stdoutLimitExceeded: result.stdoutLimitExceeded,
  };
}

function cliBase(kind: CliKind): DetectedProvider {
  return {
    id: kind,
    kind,
    preset: null,
    name: DEFAULT_NAMES[kind],
    baseUrl: null,
    state: "unverified",
    reason: null,
    message: null,
    models: [],
    suggestedModel: null,
  };
}

function notAllowed(kind: CliKind): DetectedProvider {
  return {
    ...cliBase(kind),
    state: "not_allowed",
    reason: "cli_disabled",
    message: CLI_DISABLED_MESSAGE,
  };
}

function needsStep(
  kind: CliKind,
  reason: DetectedReason,
  message: string,
  models: readonly ProviderModel[] = [],
  suggestedModel: string | null = null,
): DetectedProvider {
  return {
    ...cliBase(kind),
    state: "needs_step",
    reason,
    message,
    models,
    suggestedModel,
  };
}

function ready(kind: CliKind, models: readonly ProviderModel[], suggestedModel: string | null): DetectedProvider {
  return {
    ...cliBase(kind),
    state: "ready",
    models,
    suggestedModel,
  };
}

function parseJsonObjectText(text: string): Record<string, unknown> | null {
  if (text.trim() === "") return null;
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    return null;
  }
  return isRecord(parsed) ? parsed : null;
}

export class ProviderDetector {
  private readonly allowCli: boolean;
  private readonly readonlyMode: boolean;
  private readonly ollamaBaseUrl: string;
  private readonly commandTimeoutMs: number;
  private cached: { readonly value: readonly DetectedProvider[]; readonly expiresAt: number } | null = null;
  private running: Promise<readonly DetectedProvider[]> | null = null;

  constructor(options: ProviderDetectorOptions) {
    this.allowCli = options.allowCli;
    this.readonlyMode = options.readonly;
    this.ollamaBaseUrl = options.ollamaBaseUrl ?? DEFAULT_OLLAMA_BASE_URL;
    this.commandTimeoutMs = options.commandTimeoutMs ?? DEFAULT_COMMAND_TIMEOUT_MS;
  }

  async detect(): Promise<readonly DetectedProvider[]> {
    if (this.readonlyMode) return [];
    if (this.cached !== null && Date.now() < this.cached.expiresAt) return this.cached.value;
    if (this.running !== null) return this.running;
    let run: Promise<readonly DetectedProvider[]>;
    run = this.runDetection()
      .then((value) => {
        this.cached = { value, expiresAt: Date.now() + CACHE_MS };
        return value;
      })
      .finally(() => {
        if (this.running === run) this.running = null;
      });
    this.running = run;
    return run;
  }

  inspectCli(kind: CliKind, signal?: AbortSignal): Promise<DetectedProvider | null> {
    if (this.readonlyMode) return Promise.resolve(null);
    if (signal?.aborted) return Promise.reject(signal.reason);
    if (kind === "claude-cli") return this.inspectClaude(signal);
    if (kind === "codex-cli") return this.inspectCodex(signal);
    return Promise.resolve(this.inspectVibe());
  }

  private async runDetection(): Promise<readonly DetectedProvider[]> {
    const [claude, codex, vibe, ollamaEntry] = await Promise.all([
      this.safeCli("claude-cli"),
      this.safeCli("codex-cli"),
      this.safeCli("vibe-cli"),
      this.inspectOllama(),
    ]);
    const out: DetectedProvider[] = [];
    if (claude !== null) out.push(claude);
    if (codex !== null) out.push(codex);
    if (vibe !== null) out.push(vibe);
    if (ollamaEntry !== null) out.push(ollamaEntry);
    return out;
  }

  private async safeCli(kind: CliKind): Promise<DetectedProvider | null> {
    try {
      return await this.inspectCli(kind);
    } catch {
      return null;
    }
  }

  private async inspectClaude(signal?: AbortSignal): Promise<DetectedProvider | null> {
    const file = findProgram(DEFAULT_COMMANDS["claude-cli"]);
    if (file === null) return null;
    if (!this.allowCli) return notAllowed("claude-cli");
    const output = await runProgram("claude-cli", file, ["auth", "status"], this.commandTimeoutMs, signal);
    const claudeUnverified: DetectedProvider = {
      ...cliBase("claude-cli"),
      models: CLAUDE_MODELS,
      suggestedModel: "sonnet",
    };
    if (output.kind !== "exited" || output.stdoutLimitExceeded) return claudeUnverified;
    const parsed = parseJsonObjectText(output.text);
    if (parsed === null) return claudeUnverified;
    if (parsed["loggedIn"] === true) return ready("claude-cli", CLAUDE_MODELS, "sonnet");
    if (parsed["loggedIn"] === false) {
      return needsStep("claude-cli", "signed_out", SIGNED_OUT_MESSAGE, CLAUDE_MODELS, "sonnet");
    }
    return claudeUnverified;
  }

  private async inspectCodex(signal?: AbortSignal): Promise<DetectedProvider | null> {
    const file = findProgram(DEFAULT_COMMANDS["codex-cli"]);
    if (file === null) return null;
    if (!this.allowCli) return notAllowed("codex-cli");
    const login = await runProgram("codex-cli", file, ["login", "status"], this.commandTimeoutMs, signal);
    if (login.kind !== "exited") return cliBase("codex-cli");
    if (login.exitCode !== 0) {
      if (login.exitCode === null) return cliBase("codex-cli");
      return needsStep("codex-cli", "signed_out", SIGNED_OUT_MESSAGE);
    }
    const models = await this.codexModels(file, signal);
    return ready("codex-cli", models, models[0]?.id ?? null);
  }

  private async codexModels(file: string, signal?: AbortSignal): Promise<readonly ProviderModel[]> {
    const output = await runProgram("codex-cli", file, ["debug", "models"], this.commandTimeoutMs, signal);
    if (output.kind !== "exited" || output.exitCode !== 0 || output.stdoutLimitExceeded) return [];
    const parsed = parseJsonObjectText(output.text);
    if (parsed === null) return [];
    const rawModels = parsed["models"];
    if (!Array.isArray(rawModels)) return [];
    const models: ProviderModel[] = [];
    for (const raw of rawModels) {
      if (!isRecord(raw)) continue;
      if (raw["visibility"] !== "list") continue;
      const slug = raw["slug"];
      if (typeof slug !== "string" || slug === "") continue;
      const displayName = raw["display_name"];
      models.push({ id: slug, name: typeof displayName === "string" ? displayName : slug });
    }
    return models;
  }

  private inspectVibe(): DetectedProvider | null {
    const vibeFound = findProgram(DEFAULT_COMMANDS["vibe-cli"]) !== null;
    const acpFound = findProgram("vibe-acp") !== null;
    if (!vibeFound && !acpFound) return null;
    if (!this.allowCli) return notAllowed("vibe-cli");
    if (vibeFound) return cliBase("vibe-cli");
    return needsStep("vibe-cli", "command_missing", VIBE_MISSING_MESSAGE);
  }

  private async inspectOllama(): Promise<DetectedProvider | null> {
    const controller = new AbortController();
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      const timeout = new Promise<never>((_, reject) => {
        timer = setTimeout(() => {
          controller.abort();
          reject(new Error("timeout"));
        }, OLLAMA_TIMEOUT_MS);
      });
      let list: ModelList;
      try {
        list = await Promise.race([
          fetchModels({ baseUrl: this.ollamaBaseUrl, preset: "ollama" }, controller.signal),
          timeout,
        ]);
      } catch {
        return null;
      }
      const base: Omit<DetectedProvider, "state" | "reason" | "message"> = {
        id: "ollama",
        kind: "chat-completions",
        preset: "ollama",
        name: "Ollama",
        baseUrl: this.ollamaBaseUrl,
        models: list.models,
        suggestedModel: list.suggestedModel,
      };
      if (list.models.length === 0) {
        return {
          ...base,
          state: "needs_step",
          reason: "no_models",
          message: OLLAMA_NO_MODELS_MESSAGE,
        };
      }
      return { ...base, state: "ready", reason: null, message: null };
    } finally {
      if (timer !== undefined) clearTimeout(timer);
      controller.abort();
    }
  }
}
