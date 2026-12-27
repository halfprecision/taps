import { isRecord } from "../domain/blocks.ts";
import { DEFAULT_OPENAI_BASE_URL, type ReasoningEffort } from "../providers/responses.ts";

export class ConfigError extends Error {
  override readonly name = "ConfigError";
}

export interface ChatCompletionsProviderConfig {
  readonly kind: "chat-completions";
  readonly id: string;
  readonly name: string;
  readonly baseUrl: string;
  readonly apiKey?: string;
}

export interface OpenAIResponsesProviderConfig {
  readonly kind: "openai-responses";
  readonly id: string;
  readonly name: string;
  readonly baseUrl: string;
  readonly apiKey?: string;
  readonly reasoningEffort?: ReasoningEffort;
}

interface CommandProviderConfigBase {
  readonly id: string;
  readonly name: string;
  readonly command: string;
  readonly extraArgs: readonly string[];
  readonly passEnv: readonly string[];
  readonly timeoutSeconds: number;
}

export interface CodexProviderConfig extends CommandProviderConfigBase {
  readonly kind: "codex-cli";
}

export interface ClaudeProviderConfig extends CommandProviderConfigBase {
  readonly kind: "claude-cli";
}

export interface VibeProviderConfig extends CommandProviderConfigBase {
  readonly kind: "vibe-cli";
}

export type ProviderConfig =
  | ChatCompletionsProviderConfig
  | OpenAIResponsesProviderConfig
  | CodexProviderConfig
  | ClaudeProviderConfig
  | VibeProviderConfig;

export type ProviderKind = ProviderConfig["kind"];
type CommandProviderKind = "codex-cli" | "claude-cli" | "vibe-cli";
type Env = Readonly<Record<string, string | undefined>>;
export type ReadProvidersFile = (path: string) => string;

const ID_PATTERN = /^[a-z0-9][a-z0-9_-]{0,63}$/;
const ENV_NAME_PATTERN = /^[A-Za-z_][A-Za-z0-9_]*$/;
const MAX_PROVIDERS = 32;
const MAX_ARGS = 32;
const MAX_PASS_ENV = 32;
const DEFAULT_TIMEOUT_SECONDS = 300;

export const DEFAULT_NAMES: Readonly<Record<ProviderKind, string>> = {
  "chat-completions": "",
  "openai-responses": "OpenAI",
  "codex-cli": "Codex",
  "claude-cli": "Claude",
  "vibe-cli": "Mistral Vibe",
};

export const DEFAULT_COMMANDS: Readonly<Record<CommandProviderKind, string>> = {
  "codex-cli": "codex",
  "claude-cli": "claude",
  "vibe-cli": "vibe",
};

interface ForbiddenFlags {
  readonly exact: readonly string[];
  readonly prefixes: readonly string[];
}

const FORBIDDEN_FLAGS: Readonly<Record<CommandProviderKind, ForbiddenFlags>> = {
  "codex-cli": {
    exact: [
      "--dangerously-bypass-approvals-and-sandbox",
      "--dangerously-bypass-hook-trust",
      "--yolo",
      "--approve-for-me",
      "--sandbox",
      "--add-dir",
      "--enable",
      "--cd",
      "--trust",
      "--worktree",
    ],
    prefixes: ["-s", "-C"],
  },
  "claude-cli": {
    exact: [
      "--dangerously-skip-permissions",
      "--allow-dangerously-skip-permissions",
      "--permission-mode",
      "--tools",
      "--allowedTools",
      "--allowed-tools",
      "--mcp-config",
      "--add-dir",
      "--plugin-dir",
      "--plugin-url",
      "--settings",
      "--chrome",
      "--worktree",
    ],
    prefixes: ["-w"],
  },
  "vibe-cli": {
    exact: [
      "--auto-approve",
      "--yolo",
      "--smart-approve",
      "--approval-policy",
      "--agent",
      "--enabled-tools",
      "--add-dir",
      "--trust",
      "--worktree",
      "--workdir",
    ],
    prefixes: [],
  },
};

function isForbiddenArg(kind: CommandProviderKind, arg: string): boolean {
  const flags = FORBIDDEN_FLAGS[kind];
  for (const prefix of flags.prefixes) {
    if (arg.startsWith(prefix)) return true;
  }
  for (const flag of flags.exact) {
    if (arg === flag || arg.startsWith(`${flag}=`)) return true;
  }
  return false;
}

/** Checks an http(s) base URL and returns a reason without the value, or null when valid. */
export function checkBaseUrl(value: string): string | null {
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return "must be a valid http or https URL.";
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") {
    return "must be an http or https URL.";
  }
  if (url.username !== "" || url.password !== "") {
    return "must not contain user info.";
  }
  if (url.search !== "" || url.hash !== "") {
    return "must not contain a query or fragment.";
  }
  return null;
}

function fieldError(index: number, field: string, message: string): ConfigError {
  return new ConfigError(`providers[${index}].${field} ${message}`);
}

function checkObjectFields(value: Record<string, unknown>, allowed: readonly string[], index: number): void {
  if (Object.prototype.hasOwnProperty.call(value, "apiKey")) {
    throw fieldError(index, "apiKey", "is not allowed; keys do not belong in the file, use apiKeyEnv.");
  }
  for (const key of Object.keys(value)) {
    if (!allowed.includes(key)) {
      throw new ConfigError(`providers[${index}] has an unknown field.`);
    }
  }
}

function readId(value: Record<string, unknown>, index: number, seen: ReadonlySet<string>, chatUrlSet: boolean): string {
  const raw = value["id"];
  if (raw === undefined) throw fieldError(index, "id", "is required.");
  if (typeof raw !== "string") throw fieldError(index, "id", "must be a string.");
  if (!ID_PATTERN.test(raw)) throw fieldError(index, "id", "has an invalid format.");
  if (seen.has(raw)) throw fieldError(index, "id", "must be unique.");
  if (chatUrlSet && raw === "chat-completions") {
    throw fieldError(index, "id", "is reserved while TAPS_CHAT_API_URL is set.");
  }
  return raw;
}

function readName(value: Record<string, unknown>, index: number, fallback: string): string {
  const raw = value["name"];
  if (raw === undefined) return fallback;
  if (typeof raw !== "string") throw fieldError(index, "name", "must be a string.");
  const trimmed = raw.trim();
  if (trimmed.length < 1 || trimmed.length > 100) {
    throw fieldError(index, "name", "must be 1 to 100 characters.");
  }
  return trimmed;
}

function readCommand(value: Record<string, unknown>, index: number, kind: CommandProviderKind): string {
  const raw = value["command"];
  if (raw === undefined) return DEFAULT_COMMANDS[kind];
  if (typeof raw !== "string") throw fieldError(index, "command", "must be a string.");
  const command = raw.trim();
  const valid =
    command.length > 0 &&
    !command.includes("\0") &&
    !command.includes("\n") &&
    !command.includes("\r") &&
    (command.startsWith("/")
      ? command.length > 1
      : !command.includes("/") && !/\s/.test(command) && command !== "." && command !== "..");
  if (!valid) throw fieldError(index, "command", "must be a bare command name or an absolute path.");
  return command;
}

function readExtraArgs(
  value: Record<string, unknown>,
  index: number,
  kind: CommandProviderKind,
): string[] {
  const raw = value["extraArgs"];
  if (raw === undefined) return [];
  if (!Array.isArray(raw)) throw fieldError(index, "extraArgs", "must be an array of strings.");
  if (raw.length > MAX_ARGS) throw fieldError(index, "extraArgs", `must have at most ${MAX_ARGS} entries.`);
  const out: string[] = [];
  for (let i = 0; i < raw.length; i += 1) {
    const arg: unknown = raw[i];
    const where = `providers[${index}].extraArgs[${i}]`;
    if (typeof arg !== "string") throw new ConfigError(`${where} must be a string.`);
    if (arg.length === 0) throw new ConfigError(`${where} must not be empty.`);
    if (arg.includes("\0")) throw new ConfigError(`${where} must not contain a NUL character.`);
    if (isForbiddenArg(kind, arg)) throw new ConfigError(`${where} contains a flag that is not allowed.`);
    out.push(arg);
  }
  return out;
}

function readPassEnv(value: Record<string, unknown>, index: number): string[] {
  const raw = value["passEnv"];
  if (raw === undefined) return [];
  if (!Array.isArray(raw)) throw fieldError(index, "passEnv", "must be an array of strings.");
  if (raw.length > MAX_PASS_ENV) throw fieldError(index, "passEnv", `must have at most ${MAX_PASS_ENV} entries.`);
  const out: string[] = [];
  for (let i = 0; i < raw.length; i += 1) {
    const name: unknown = raw[i];
    const where = `providers[${index}].passEnv[${i}]`;
    if (typeof name !== "string" || !ENV_NAME_PATTERN.test(name)) {
      throw new ConfigError(`${where} must be a valid environment variable name.`);
    }
    if (name.startsWith("TAPS_")) throw new ConfigError(`${where} must not name a TAPS_ variable.`);
    out.push(name);
  }
  return out;
}

function readTimeout(value: Record<string, unknown>, index: number): number {
  const raw = value["timeoutSeconds"];
  if (raw === undefined) return DEFAULT_TIMEOUT_SECONDS;
  if (typeof raw !== "number" || !Number.isInteger(raw) || raw < 1 || raw > 3600) {
    throw fieldError(index, "timeoutSeconds", "must be an integer from 1 to 3600.");
  }
  return raw;
}

function parseChatCompletions(
  value: Record<string, unknown>,
  index: number,
  env: Env,
  id: string,
): ChatCompletionsProviderConfig {
  checkObjectFields(value, ["kind", "id", "name", "baseUrl", "apiKeyEnv"], index);
  const rawBaseUrl = value["baseUrl"];
  if (rawBaseUrl === undefined) throw fieldError(index, "baseUrl", "is required.");
  if (typeof rawBaseUrl !== "string") throw fieldError(index, "baseUrl", "must be a string.");
  const baseUrl = rawBaseUrl.trim();
  if (baseUrl === "") throw fieldError(index, "baseUrl", "is required.");
  const problem = checkBaseUrl(baseUrl);
  if (problem !== null) throw fieldError(index, "baseUrl", problem);
  const name = readName(value, index, id);

  const rawKeyEnv = value["apiKeyEnv"];
  if (rawKeyEnv === undefined) {
    return { kind: "chat-completions", id, name, baseUrl };
  }
  if (typeof rawKeyEnv !== "string" || !ENV_NAME_PATTERN.test(rawKeyEnv)) {
    throw fieldError(index, "apiKeyEnv", "must be a valid environment variable name.");
  }
  const key = (env[rawKeyEnv] ?? "").trim();
  if (key === "") {
    throw fieldError(index, "apiKeyEnv", "refers to a variable that is not set.");
  }
  return { kind: "chat-completions", id, name, baseUrl, apiKey: key };
}

function parseOpenAIResponses(
  value: Record<string, unknown>,
  index: number,
  env: Env,
  id: string,
): OpenAIResponsesProviderConfig {
  checkObjectFields(value, ["kind", "id", "name", "baseUrl", "apiKeyEnv", "reasoningEffort"], index);
  let baseUrl = DEFAULT_OPENAI_BASE_URL;
  const rawBaseUrl = value["baseUrl"];
  if (rawBaseUrl !== undefined) {
    if (typeof rawBaseUrl !== "string") throw fieldError(index, "baseUrl", "must be a string.");
    baseUrl = rawBaseUrl.trim();
    if (baseUrl === "") throw fieldError(index, "baseUrl", "is required.");
    const problem = checkBaseUrl(baseUrl);
    if (problem !== null) throw fieldError(index, "baseUrl", problem);
  }
  const name = readName(value, index, id);

  let apiKey: string | undefined;
  const rawKeyEnv = value["apiKeyEnv"];
  if (rawKeyEnv !== undefined) {
    if (typeof rawKeyEnv !== "string" || !ENV_NAME_PATTERN.test(rawKeyEnv)) {
      throw fieldError(index, "apiKeyEnv", "must be a valid environment variable name.");
    }
    const key = (env[rawKeyEnv] ?? "").trim();
    if (key === "") {
      throw fieldError(index, "apiKeyEnv", "refers to a variable that is not set.");
    }
    apiKey = key;
  }

  let reasoningEffort: ReasoningEffort | undefined;
  const rawEffort = value["reasoningEffort"];
  if (rawEffort !== undefined) {
    if (rawEffort !== "minimal" && rawEffort !== "low" && rawEffort !== "medium" && rawEffort !== "high") {
      throw fieldError(index, "reasoningEffort", "must be minimal, low, medium or high.");
    }
    reasoningEffort = rawEffort;
  }

  return {
    kind: "openai-responses",
    id,
    name,
    baseUrl,
    ...(apiKey === undefined ? {} : { apiKey }),
    ...(reasoningEffort === undefined ? {} : { reasoningEffort }),
  };
}

function parseCommand(
  value: Record<string, unknown>,
  index: number,
  kind: CommandProviderKind,
  id: string,
): CodexProviderConfig | ClaudeProviderConfig | VibeProviderConfig {
  checkObjectFields(value, ["kind", "id", "name", "command", "extraArgs", "passEnv", "timeoutSeconds"], index);
  const name = readName(value, index, DEFAULT_NAMES[kind]);
  const command = readCommand(value, index, kind);
  const extraArgs = readExtraArgs(value, index, kind);
  const passEnv = readPassEnv(value, index);
  const timeoutSeconds = readTimeout(value, index);
  const base = { id, name, command, extraArgs, passEnv, timeoutSeconds };
  if (kind === "codex-cli") return { kind, ...base };
  if (kind === "claude-cli") return { kind, ...base };
  return { kind, ...base };
}

/**
 * Reads the providers JSON file. Error messages only name positions and fields;
 * they never include values, the file path or parser text.
 */
export function parseProvidersConfig(
  path: string,
  env: Env,
  readFile: ReadProvidersFile,
  chatUrlSet: boolean,
): ProviderConfig[] {
  let text: string;
  try {
    text = readFile(path);
  } catch {
    throw new ConfigError("TAPS_PROVIDERS_FILE could not be read.");
  }
  let root: unknown;
  try {
    root = JSON.parse(text);
  } catch {
    throw new ConfigError("TAPS_PROVIDERS_FILE is not valid JSON.");
  }
  if (!isRecord(root)) {
    throw new ConfigError("TAPS_PROVIDERS_FILE must contain a JSON object.");
  }
  const rootKeys = Object.keys(root);
  if (rootKeys.length !== 1 || rootKeys[0] !== "providers") {
    throw new ConfigError("TAPS_PROVIDERS_FILE must contain only a providers field.");
  }
  const rawProviders = root["providers"];
  if (!Array.isArray(rawProviders)) {
    throw new ConfigError("TAPS_PROVIDERS_FILE: providers must be an array.");
  }
  if (rawProviders.length > MAX_PROVIDERS) {
    throw new ConfigError(`TAPS_PROVIDERS_FILE: providers must have at most ${MAX_PROVIDERS} entries.`);
  }

  const out: ProviderConfig[] = [];
  const seen = new Set<string>();
  for (let i = 0; i < rawProviders.length; i += 1) {
    const raw: unknown = rawProviders[i];
    if (!isRecord(raw)) throw new ConfigError(`providers[${i}] must be an object.`);
    if (Object.prototype.hasOwnProperty.call(raw, "apiKey")) {
      throw fieldError(i, "apiKey", "is not allowed; keys do not belong in the file, use apiKeyEnv.");
    }
    const kindRaw = raw["kind"];
    if (
      kindRaw !== "chat-completions" &&
      kindRaw !== "openai-responses" &&
      kindRaw !== "codex-cli" &&
      kindRaw !== "claude-cli" &&
      kindRaw !== "vibe-cli"
    ) {
      throw fieldError(i, "kind", "must be chat-completions, openai-responses, codex-cli, claude-cli or vibe-cli.");
    }
    const kind: ProviderKind = kindRaw;
    const id = readId(raw, i, seen, chatUrlSet);
    let provider: ProviderConfig;
    if (kind === "chat-completions") {
      provider = parseChatCompletions(raw, i, env, id);
    } else if (kind === "openai-responses") {
      provider = parseOpenAIResponses(raw, i, env, id);
    } else {
      provider = parseCommand(raw, i, kind, id);
    }
    seen.add(id);
    out.push(provider);
  }
  return out;
}
