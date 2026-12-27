import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import type { Connector } from "../domain/connectors.ts";
import { parseConnectorsConfig } from "./connectors.ts";
import { checkBaseUrl, ConfigError, parseProvidersConfig, type ProviderConfig, type ReadProvidersFile } from "./providers.ts";
import {
  DEFAULT_SANDBOX_CONFIG,
  readSandboxConfig,
  type ConfiguredSandboxRuntime,
  type SandboxConfig,
} from "./sandbox.ts";
import {
  DEFAULT_WEB_CONFIG,
  readWebConfig,
  type ConfiguredWebSearchProvider,
  type PublicWebConfig,
  type WebConfig,
  type WebSearchProviderName,
} from "./web.ts";

export { ConfigError } from "./providers.ts";
export type { ProviderConfig } from "./providers.ts";
export type { Connector } from "../domain/connectors.ts";
export type { ConfiguredWebSearchProvider, PublicWebConfig, WebConfig, WebSearchProviderName };
export type { ConfiguredSandboxRuntime, SandboxConfig };
export { DEFAULT_SANDBOX_CONFIG, readSandboxConfig };

export type LogLevel = "debug" | "info" | "warn" | "error";

export interface ChatApiConfig {
  readonly baseUrl: string;
  readonly apiKey?: string;
}

export interface Config {
  readonly host: string;
  readonly port: number;
  readonly databasePath: string;
  readonly logLevel: LogLevel;
  readonly taskConcurrency?: number;
  readonly chatApi?: ChatApiConfig;
  readonly providers?: readonly ProviderConfig[];
  readonly dataDir?: string;
  readonly maxAttachmentBytes?: number;
  readonly adminToken?: string;
  readonly configReadonly?: true;
  readonly allowCliProviders?: true;
  readonly connectors?: readonly Connector[];
  readonly allowStdioMcp?: true;
  readonly mcpCallTimeoutSeconds?: number;
  readonly web?: WebConfig;
  readonly sandbox?: SandboxConfig;
}

const LOG_LEVELS: readonly LogLevel[] = ["debug", "info", "warn", "error"];

export const DEFAULT_CONFIG: Config = {
  host: "127.0.0.1",
  port: 8787,
  databasePath: "./data/taps.sqlite",
  logLevel: "info",
  web: DEFAULT_WEB_CONFIG,
  sandbox: DEFAULT_SANDBOX_CONFIG,
};

export const DEFAULT_MAX_ATTACHMENT_BYTES = 20 * 1024 * 1024;
const MAX_ATTACHMENT_BYTES_LIMIT = 100 * 1024 * 1024;

/** The directory where attachment files are stored, next to the database unless TAPS_DATA_DIR is set. */
export function attachmentsDirectory(config: Config): string {
  const base =
    config.dataDir !== undefined
      ? config.dataDir
      : config.databasePath === ":memory:"
        ? "./data"
        : dirname(config.databasePath);
  return resolve(base, "attachments");
}

export function maxAttachmentBytes(config: Config): number {
  return config.maxAttachmentBytes ?? DEFAULT_MAX_ATTACHMENT_BYTES;
}

type Env = Readonly<Record<string, string | undefined>>;

function readPort(raw: string | undefined): number {
  if (raw === undefined || raw === "") return DEFAULT_CONFIG.port;
  if (!/^\d+$/.test(raw)) {
    throw new ConfigError(`TAPS_PORT must be a whole number, got "${raw}"`);
  }
  const port = Number(raw);
  if (port < 1 || port > 65535) {
    throw new ConfigError(`TAPS_PORT must be between 1 and 65535, got ${port}`);
  }
  return port;
}

function readLogLevel(raw: string | undefined): LogLevel {
  if (raw === undefined || raw === "") return DEFAULT_CONFIG.logLevel;
  const level = LOG_LEVELS.find((candidate) => candidate === raw);
  if (level === undefined) {
    throw new ConfigError(`TAPS_LOG_LEVEL must be one of ${LOG_LEVELS.join(", ")}, got "${raw}"`);
  }
  return level;
}

function readTaskConcurrency(raw: string | undefined): number | undefined {
  if (raw === undefined || raw.trim() === "") return undefined;
  const value = raw.trim();
  if (!/^\d+$/.test(value)) {
    throw new ConfigError(`TAPS_TASK_CONCURRENCY must be a whole number from 2 to 4, got "${raw}"`);
  }
  const concurrency = Number(value);
  if (concurrency < 2 || concurrency > 4) {
    throw new ConfigError(`TAPS_TASK_CONCURRENCY must be between 2 and 4, got ${concurrency}`);
  }
  return concurrency;
}

function readText(raw: string | undefined, fallback: string, name: string): string {
  if (raw === undefined) return fallback;
  const value = raw.trim();
  if (value === "") throw new ConfigError(`${name} must not be empty`);
  return value;
}

function readOptionalDataDir(raw: string | undefined): string | undefined {
  const value = (raw ?? "").trim();
  return value === "" ? undefined : value;
}

function readMaxAttachmentBytes(raw: string | undefined): number | undefined {
  const value = (raw ?? "").trim();
  if (value === "") return undefined;
  if (!/^\d+$/.test(value)) {
    throw new ConfigError(`TAPS_MAX_ATTACHMENT_BYTES must be a whole number, got "${value}"`);
  }
  const limit = Number(value);
  if (limit < 1 || limit > MAX_ATTACHMENT_BYTES_LIMIT) {
    throw new ConfigError(`TAPS_MAX_ATTACHMENT_BYTES must be between 1 and ${MAX_ATTACHMENT_BYTES_LIMIT}, got ${limit}`);
  }
  return limit;
}

/**
 * Reads the optional chat-completions provider settings. Error messages never
 * echo the URL or the key. Empty strings count as unset.
 */
function readChatApi(env: Env): ChatApiConfig | undefined {
  const baseUrl = (env["TAPS_CHAT_API_URL"] ?? "").trim();
  const apiKey = (env["TAPS_CHAT_API_KEY"] ?? "").trim();
  if (baseUrl === "" && apiKey === "") return undefined;
  if (baseUrl === "") {
    throw new ConfigError("TAPS_CHAT_API_KEY requires TAPS_CHAT_API_URL to be set.");
  }
  const problem = checkBaseUrl(baseUrl);
  if (problem !== null) throw new ConfigError(`TAPS_CHAT_API_URL ${problem}`);
  return apiKey === "" ? { baseUrl } : { baseUrl, apiKey };
}

function readMcpCallTimeoutSeconds(raw: string | undefined): number | undefined {
  if (raw === undefined || raw.trim() === "") return undefined;
  const value = raw.trim();
  if (!/^\d+$/.test(value)) {
    throw new ConfigError(`TAPS_MCP_CALL_TIMEOUT_SECONDS must be a whole number from 1 to 600, got "${raw}"`);
  }
  const seconds = Number(value);
  if (seconds < 1 || seconds > 600) {
    throw new ConfigError(`TAPS_MCP_CALL_TIMEOUT_SECONDS must be between 1 and 600, got ${seconds}`);
  }
  return seconds;
}

function readAdminToken(env: Env): string | undefined {
  const token = (env["TAPS_ADMIN_TOKEN"] ?? "").trim();
  if (token === "") return undefined;
  if (!/^[\x21-\x7e]+$/.test(token)) {
    throw new ConfigError("TAPS_ADMIN_TOKEN must contain only visible ASCII characters.");
  }
  return token;
}

function readFlag(env: Env, name: string): true | undefined {
  const raw = env[name];
  if (raw === undefined) return undefined;
  const value = raw.trim().toLowerCase();
  if (value === "" || value === "0" || value === "false") return undefined;
  if (value === "1" || value === "true") return true;
  throw new ConfigError(`${name} must be 1 or 0.`);
}

/** Builds the server config from environment variables, applying defaults for anything unset. */
export function loadConfig(
  env: Env = process.env,
  readFile: ReadProvidersFile = (path) => readFileSync(path, "utf8"),
): Config {
  const base = {
    host: readText(env["TAPS_HOST"], DEFAULT_CONFIG.host, "TAPS_HOST"),
    port: readPort(env["TAPS_PORT"]),
    databasePath: readText(env["TAPS_DB_PATH"], DEFAULT_CONFIG.databasePath, "TAPS_DB_PATH"),
    logLevel: readLogLevel(env["TAPS_LOG_LEVEL"]),
  };
  const taskConcurrency = readTaskConcurrency(env["TAPS_TASK_CONCURRENCY"]);
  const chatApi = readChatApi(env);
  const providersPath = (env["TAPS_PROVIDERS_FILE"] ?? "").trim();
  const providers =
    providersPath === ""
      ? undefined
      : parseProvidersConfig(providersPath, env, readFile, (env["TAPS_CHAT_API_URL"] ?? "").trim() !== "");
  const connectorsPath = (env["TAPS_MCP_CONNECTORS_FILE"] ?? "").trim();
  const connectors =
    connectorsPath === "" ? undefined : parseConnectorsConfig(connectorsPath, env, readFile);
  const dataDir = readOptionalDataDir(env["TAPS_DATA_DIR"]);
  const maxAttachmentBytes = readMaxAttachmentBytes(env["TAPS_MAX_ATTACHMENT_BYTES"]);
  const adminToken = readAdminToken(env);
  const configReadonly = readFlag(env, "TAPS_CONFIG_READONLY");
  const allowCliProviders = readFlag(env, "TAPS_ALLOW_CLI_PROVIDERS");
  const allowStdioMcp = readFlag(env, "TAPS_ALLOW_STDIO_MCP");
  const mcpCallTimeoutSeconds = readMcpCallTimeoutSeconds(env["TAPS_MCP_CALL_TIMEOUT_SECONDS"]);
  const web = readWebConfig(env);
  const sandbox = readSandboxConfig(env);
  return {
    ...base,
    web,
    sandbox,
    ...(taskConcurrency === undefined ? {} : { taskConcurrency }),
    ...(chatApi === undefined ? {} : { chatApi }),
    ...(providers === undefined ? {} : { providers }),
    ...(connectors === undefined ? {} : { connectors }),
    ...(dataDir === undefined ? {} : { dataDir }),
    ...(maxAttachmentBytes === undefined ? {} : { maxAttachmentBytes }),
    ...(adminToken === undefined ? {} : { adminToken }),
    ...(configReadonly === undefined ? {} : { configReadonly }),
    ...(allowCliProviders === undefined ? {} : { allowCliProviders }),
    ...(allowStdioMcp === undefined ? {} : { allowStdioMcp }),
    ...(mcpCallTimeoutSeconds === undefined ? {} : { mcpCallTimeoutSeconds }),
  };
}
