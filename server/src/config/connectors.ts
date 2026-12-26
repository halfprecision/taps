import { isRecord } from "../domain/blocks.ts";
import {
  checkArgs,
  checkCommand,
  checkConnectorId,
  checkConnectorUrl,
  checkEnvName,
  checkHeaderName,
  checkHeaderValue,
  checkHeaders,
  MAX_CONNECTORS,
  MAX_NAME_LENGTH,
  type Connector,
  type HttpConnector,
  type StdioConnector,
} from "../domain/connectors.ts";
import { ConfigError, type ReadProvidersFile } from "./providers.ts";

type Env = Readonly<Record<string, string | undefined>>;

const MAX_PASS_ENV = 32;
const HTTP_FIELDS = ["id", "name", "transport", "url", "bearerTokenEnv", "headersEnv", "enabled"] as const;
const STDIO_FIELDS = ["id", "name", "transport", "command", "args", "passEnv", "enabled"] as const;

function fieldError(index: number, field: string, message: string): ConfigError {
  return new ConfigError(`connectors[${index}].${field} ${message}`);
}

function checkObjectFields(
  value: Record<string, unknown>,
  allowed: readonly string[],
  index: number,
): void {
  if (Object.prototype.hasOwnProperty.call(value, "headers")) {
    throw fieldError(index, "headers", "is not allowed; secrets do not belong in the file, use headersEnv.");
  }
  if (Object.prototype.hasOwnProperty.call(value, "env")) {
    throw fieldError(index, "env", "is not allowed; secrets do not belong in the file, use passEnv.");
  }
  if (Object.prototype.hasOwnProperty.call(value, "apiKey")) {
    throw fieldError(index, "apiKey", "is not allowed; secrets do not belong in the file, use bearerTokenEnv.");
  }
  for (const key of Object.keys(value)) {
    if (!allowed.includes(key)) {
      throw new ConfigError(`connectors[${index}] has an unknown field.`);
    }
  }
}

function readId(value: Record<string, unknown>, index: number, seen: ReadonlySet<string>): string {
  const raw = value["id"];
  if (raw === undefined) throw fieldError(index, "id", "is required.");
  const problem = checkConnectorId(raw);
  if (problem !== null) throw fieldError(index, "id", problem);
  const id = raw as string;
  if (seen.has(id)) throw fieldError(index, "id", "must be unique.");
  return id;
}

function readName(value: Record<string, unknown>, index: number, fallback: string): string {
  const raw = value["name"];
  if (raw === undefined) return fallback;
  if (typeof raw !== "string") throw fieldError(index, "name", "must be a string.");
  const trimmed = raw.trim();
  if (trimmed.length < 1 || trimmed.length > MAX_NAME_LENGTH) {
    throw fieldError(index, "name", `must be 1 to ${MAX_NAME_LENGTH} characters.`);
  }
  return trimmed;
}

function readEnabled(value: Record<string, unknown>, index: number): boolean {
  const raw = value["enabled"];
  if (raw === undefined) return true;
  if (typeof raw !== "boolean") throw fieldError(index, "enabled", "must be a boolean.");
  return raw;
}

function readEnvValue(
  env: Env,
  index: number,
  field: string,
  variable: unknown,
): string {
  if (typeof variable !== "string") throw fieldError(index, field, "must be a string.");
  const problem = checkEnvName(variable);
  if (problem !== null) throw fieldError(index, field, problem);
  const value = (env[variable] ?? "").trim();
  if (value === "") throw fieldError(index, field, "refers to a variable that is not set.");
  return value;
}

function parseHttp(value: Record<string, unknown>, index: number, env: Env, id: string, name: string): HttpConnector {
  checkObjectFields(value, HTTP_FIELDS, index);
  const rawUrl = value["url"];
  if (rawUrl === undefined) throw fieldError(index, "url", "is required.");
  if (typeof rawUrl !== "string") throw fieldError(index, "url", "must be a string.");
  const url = rawUrl.trim();
  if (url === "") throw fieldError(index, "url", "is required.");
  const urlProblem = checkConnectorUrl(url);
  if (urlProblem !== null) throw fieldError(index, "url", urlProblem);

  const entries: Array<readonly [string, string]> = [];
  let hasBearer = false;
  const rawBearer = value["bearerTokenEnv"];
  if (rawBearer !== undefined) {
    hasBearer = true;
    const token = readEnvValue(env, index, "bearerTokenEnv", rawBearer);
    const problem = checkHeaderValue(`Bearer ${token}`);
    if (problem !== null) throw fieldError(index, "bearerTokenEnv", problem);
    entries.push(["Authorization", `Bearer ${token}`]);
  }

  const rawHeadersEnv = value["headersEnv"];
  if (rawHeadersEnv !== undefined) {
    if (!isRecord(rawHeadersEnv)) throw fieldError(index, "headersEnv", "must be an object.");
    for (const [headerName, variable] of Object.entries(rawHeadersEnv)) {
      const nameProblem = checkHeaderName(headerName);
      if (nameProblem !== null) throw fieldError(index, "headersEnv", nameProblem);
      if (hasBearer && headerName.toLowerCase() === "authorization") {
        throw fieldError(index, "headersEnv", "must not set Authorization when bearerTokenEnv is used.");
      }
      const headerValue = readEnvValue(env, index, "headersEnv", variable);
      const valueProblem = checkHeaderValue(headerValue);
      if (valueProblem !== null) throw fieldError(index, "headersEnv", valueProblem);
      entries.push([headerName, headerValue.trim()]);
    }
  }
  const headers = Object.fromEntries(entries);
  const headersProblem = checkHeaders(headers);
  if (headersProblem !== null) throw fieldError(index, "headersEnv", headersProblem);

  const enabled = readEnabled(value, index);
  return {
    id,
    name,
    enabled,
    transport: "streamable-http",
    url,
    headers,
  };
}

function readPassEnv(value: Record<string, unknown>, index: number): string[] {
  const raw = value["passEnv"];
  if (raw === undefined) return [];
  if (!Array.isArray(raw)) throw fieldError(index, "passEnv", "must be an array of strings.");
  if (raw.length > MAX_PASS_ENV) throw fieldError(index, "passEnv", `must have at most ${MAX_PASS_ENV} entries.`);
  const out: string[] = [];
  for (let i = 0; i < raw.length; i += 1) {
    const name: unknown = raw[i];
    const where = `connectors[${index}].passEnv[${i}]`;
    if (typeof name !== "string") throw new ConfigError(`${where} must be a string.`);
    const problem = checkEnvName(name);
    if (problem !== null) throw new ConfigError(`${where} ${problem}`);
    if (name.startsWith("TAPS_")) throw new ConfigError(`${where} must not name a TAPS_ variable.`);
    out.push(name);
  }
  return out;
}

function parseStdio(value: Record<string, unknown>, index: number, id: string, name: string): StdioConnector {
  checkObjectFields(value, STDIO_FIELDS, index);
  const rawCommand = value["command"];
  if (rawCommand === undefined) throw fieldError(index, "command", "is required.");
  if (typeof rawCommand !== "string") throw fieldError(index, "command", "must be a string.");
  const command = rawCommand.trim();
  if (command === "") throw fieldError(index, "command", "is required.");
  const commandProblem = checkCommand(command);
  if (commandProblem !== null) throw fieldError(index, "command", commandProblem);

  let args: string[] = [];
  if (value["args"] !== undefined) {
    const rawArgs = value["args"];
    const argsProblem = checkArgs(rawArgs);
    if (argsProblem !== null) throw fieldError(index, "args", argsProblem);
    args = [...(rawArgs as string[])];
  }
  const passEnv = readPassEnv(value, index);
  const enabled = readEnabled(value, index);
  return {
    id,
    name,
    enabled,
    transport: "stdio",
    command,
    args,
    env: {},
    passEnv,
  };
}

/**
 * Reads the connectors JSON file. Error messages only name positions and
 * fields; they never include values, the file path or parser text.
 */
export function parseConnectorsConfig(path: string, env: Env, readFile: ReadProvidersFile): Connector[] {
  let text: string;
  try {
    text = readFile(path);
  } catch {
    throw new ConfigError("TAPS_MCP_CONNECTORS_FILE could not be read.");
  }
  let root: unknown;
  try {
    root = JSON.parse(text);
  } catch {
    throw new ConfigError("TAPS_MCP_CONNECTORS_FILE is not valid JSON.");
  }
  if (!isRecord(root)) {
    throw new ConfigError("TAPS_MCP_CONNECTORS_FILE must contain a JSON object.");
  }
  const rootKeys = Object.keys(root);
  if (rootKeys.length !== 1 || rootKeys[0] !== "connectors") {
    throw new ConfigError("TAPS_MCP_CONNECTORS_FILE must contain only a connectors field.");
  }
  const rawConnectors = root["connectors"];
  if (!Array.isArray(rawConnectors)) {
    throw new ConfigError("TAPS_MCP_CONNECTORS_FILE: connectors must be an array.");
  }
  if (rawConnectors.length > MAX_CONNECTORS) {
    throw new ConfigError(`TAPS_MCP_CONNECTORS_FILE: connectors must have at most ${MAX_CONNECTORS} entries.`);
  }

  const out: Connector[] = [];
  const seen = new Set<string>();
  for (let i = 0; i < rawConnectors.length; i += 1) {
    const raw: unknown = rawConnectors[i];
    if (!isRecord(raw)) throw new ConfigError(`connectors[${i}] must be an object.`);
    const transportRaw = raw["transport"];
    if (transportRaw !== "streamable-http" && transportRaw !== "stdio") {
      throw fieldError(i, "transport", "must be streamable-http or stdio.");
    }
    const id = readId(raw, i, seen);
    const name = readName(raw, i, id);
    const connector =
      transportRaw === "streamable-http" ? parseHttp(raw, i, env, id, name) : parseStdio(raw, i, id, name);
    seen.add(id);
    out.push(connector);
  }
  return out;
}
