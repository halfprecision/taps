export type LogLevel = "debug" | "info" | "warn" | "error";

export interface Config {
  readonly host: string;
  readonly port: number;
  readonly databasePath: string;
  readonly logLevel: LogLevel;
}

export class ConfigError extends Error {
  override readonly name = "ConfigError";
}

const LOG_LEVELS: readonly LogLevel[] = ["debug", "info", "warn", "error"];

export const DEFAULT_CONFIG: Config = {
  host: "127.0.0.1",
  port: 8787,
  databasePath: "./data/taps.sqlite",
  logLevel: "info",
};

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

function readText(raw: string | undefined, fallback: string, name: string): string {
  if (raw === undefined) return fallback;
  const value = raw.trim();
  if (value === "") throw new ConfigError(`${name} must not be empty`);
  return value;
}

/** Builds the server config from environment variables, applying defaults for anything unset. */
export function loadConfig(env: Env = process.env): Config {
  return {
    host: readText(env["TAPS_HOST"], DEFAULT_CONFIG.host, "TAPS_HOST"),
    port: readPort(env["TAPS_PORT"]),
    databasePath: readText(env["TAPS_DB_PATH"], DEFAULT_CONFIG.databasePath, "TAPS_DB_PATH"),
    logLevel: readLogLevel(env["TAPS_LOG_LEVEL"]),
  };
}
