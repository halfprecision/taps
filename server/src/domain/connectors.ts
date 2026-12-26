import { checkBaseUrl } from "../config/providers.ts";
import { isRecord } from "./blocks.ts";

export type ConnectorTransport = "streamable-http" | "stdio";

interface ConnectorBase {
  readonly id: string;
  readonly name: string;
  readonly enabled: boolean;
}

export interface HttpConnector extends ConnectorBase {
  readonly transport: "streamable-http";
  readonly url: string;
  readonly headers: Readonly<Record<string, string>>;
}

export interface StdioConnector extends ConnectorBase {
  readonly transport: "stdio";
  readonly command: string;
  readonly args: readonly string[];
  readonly env: Readonly<Record<string, string>>;
  readonly passEnv?: readonly string[];
}

export type Connector = HttpConnector | StdioConnector;

export const MAX_CONNECTORS = 32;
export const MAX_HEADERS = 32;
export const MAX_ENV = 32;
export const MAX_ARGS = 64;
export const MAX_HEADER_VALUE_LENGTH = 4000;
export const MAX_ENV_VALUE_LENGTH = 4000;
export const MAX_ARG_LENGTH = 4000;
export const MAX_URL_LENGTH = 2000;
export const MAX_COMMAND_LENGTH = 500;
export const MAX_NAME_LENGTH = 100;
export const MAX_ENV_NAME_LENGTH = 100;
export const MAX_HEADER_NAME_LENGTH = 100;

const CONNECTOR_ID_PATTERN = /^[a-z0-9]+(?:[-_][a-z0-9]+)*$/;
const HEADER_NAME_PATTERN = /^[A-Za-z0-9!#$%&'*+.^_`|~-]{1,100}$/;
const HEADER_VALUE_PATTERN = /^[\x20-\x7e]+$/;
const ENV_NAME_PATTERN = /^[A-Za-z_][A-Za-z0-9_]*$/;

const REFUSED_HEADERS: ReadonlySet<string> = new Set([
  "host",
  "content-length",
  "content-type",
  "accept",
  "connection",
  "keep-alive",
  "transfer-encoding",
  "te",
  "trailer",
  "upgrade",
  "expect",
  "proxy-connection",
  "mcp-session-id",
  "mcp-protocol-version",
  "last-event-id",
]);

/** Checks a connector id and returns a reason without the value, or null when valid. */
export function checkConnectorId(value: unknown): string | null {
  if (typeof value !== "string") return "must be a string.";
  if (value.length < 1 || value.length > 24) return "must be 1 to 24 characters.";
  if (!CONNECTOR_ID_PATTERN.test(value)) {
    return "must contain lowercase letters and digits, with single - or _ between parts.";
  }
  return null;
}

/** Checks a connector URL and returns a reason without the value, or null when valid. */
export function checkConnectorUrl(value: unknown): string | null {
  if (typeof value !== "string") return "must be a string.";
  if (value.length < 1 || value.length > MAX_URL_LENGTH) return `must be 1 to ${MAX_URL_LENGTH} characters.`;
  return checkBaseUrl(value);
}

export function checkHeaderName(value: unknown): string | null {
  if (typeof value !== "string") return "must be a string.";
  if (!HEADER_NAME_PATTERN.test(value)) {
    return `must be a valid header name of 1 to ${MAX_HEADER_NAME_LENGTH} token characters.`;
  }
  if (REFUSED_HEADERS.has(value.toLowerCase())) {
    return "must not name a header that the connector sets itself.";
  }
  return null;
}

export function checkHeaderValue(value: unknown): string | null {
  if (typeof value !== "string") return "must be a string.";
  const trimmed = value.trim();
  if (trimmed.length < 1 || trimmed.length > MAX_HEADER_VALUE_LENGTH) {
    return `must be 1 to ${MAX_HEADER_VALUE_LENGTH} characters after trimming.`;
  }
  if (!HEADER_VALUE_PATTERN.test(trimmed)) return "must contain only printable ASCII characters.";
  return null;
}

export function checkHeaders(value: unknown): string | null {
  if (!isRecord(value)) return "must be an object of header values.";
  const entries = Object.entries(value);
  if (entries.length > MAX_HEADERS) return `must have at most ${MAX_HEADERS} entries.`;
  const seen = new Set<string>();
  for (const [name, headerValue] of entries) {
    const nameProblem = checkHeaderName(name);
    if (nameProblem !== null) return nameProblem;
    const lower = name.toLowerCase();
    if (seen.has(lower)) return "must not contain duplicate header names.";
    seen.add(lower);
    const valueProblem = checkHeaderValue(headerValue);
    if (valueProblem !== null) return valueProblem;
  }
  return null;
}

export function checkEnvName(value: unknown): string | null {
  if (typeof value !== "string") return "must be a string.";
  if (value.length < 1 || value.length > MAX_ENV_NAME_LENGTH || !ENV_NAME_PATTERN.test(value)) {
    return `must be a valid environment variable name of 1 to ${MAX_ENV_NAME_LENGTH} characters.`;
  }
  return null;
}

export function checkEnvValue(value: unknown): string | null {
  if (typeof value !== "string") return "must be a string.";
  if (value.length > MAX_ENV_VALUE_LENGTH) return `must be at most ${MAX_ENV_VALUE_LENGTH} characters.`;
  if (value.includes("\0")) return "must not contain a NUL character.";
  return null;
}

export function checkEnv(value: unknown): string | null {
  if (!isRecord(value)) return "must be an object of environment values.";
  const entries = Object.entries(value);
  if (entries.length > MAX_ENV) return `must have at most ${MAX_ENV} entries.`;
  for (const [name, envValue] of entries) {
    const nameProblem = checkEnvName(name);
    if (nameProblem !== null) return nameProblem;
    const valueProblem = checkEnvValue(envValue);
    if (valueProblem !== null) return valueProblem;
  }
  return null;
}

/** Same command rule as command-line providers: a bare name or an absolute path. */
export function checkCommand(value: unknown): string | null {
  if (typeof value !== "string") return "must be a string.";
  if (value.length < 1 || value.length > MAX_COMMAND_LENGTH) {
    return `must be 1 to ${MAX_COMMAND_LENGTH} characters.`;
  }
  const command = value.trim();
  const valid =
    command.length > 0 &&
    !command.includes("\0") &&
    !command.includes("\n") &&
    !command.includes("\r") &&
    (command.startsWith("/")
      ? command.length > 1
      : !command.includes("/") && !/\s/.test(command) && command !== "." && command !== "..");
  if (!valid) return "must be a bare command name or an absolute path.";
  return null;
}

export function checkArgs(value: unknown): string | null {
  if (!Array.isArray(value)) return "must be an array of strings.";
  if (value.length > MAX_ARGS) return `must have at most ${MAX_ARGS} entries.`;
  for (const arg of value) {
    if (typeof arg !== "string") return "must contain only strings.";
    if (arg.length > MAX_ARG_LENGTH) return `must contain strings of at most ${MAX_ARG_LENGTH} characters.`;
    if (arg.includes("\0")) return "must not contain a NUL character.";
  }
  return null;
}

/** Builds a plain string map without ever assigning through a key setter. */
export function stringMapFromEntries(entries: readonly (readonly [string, string])[]): Readonly<Record<string, string>> {
  return Object.fromEntries(entries);
}
