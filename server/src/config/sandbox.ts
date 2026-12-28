import { ConfigError } from "./providers.ts";

export type ConfiguredSandboxRuntime = "auto" | "docker" | "podman";
export type DetectedSandboxRuntime = "docker" | "podman";

export interface SandboxConfig {
  readonly enabled: boolean;
  readonly runtime: ConfiguredSandboxRuntime;
  readonly image: string;
  readonly idleTimeoutSeconds: number;
  readonly controllerPort?: number;
  readonly controllerUrl?: string;
  readonly seccompProfilePath?: string;
  readonly takeoverTtlSeconds: number;
}

export const DEFAULT_SANDBOX_IMAGE = "taps-sandbox:latest";
export const DEFAULT_SANDBOX_IDLE_TIMEOUT_SECONDS = 300;
export const MIN_SANDBOX_IDLE_TIMEOUT_SECONDS = 10;
export const MAX_SANDBOX_IDLE_TIMEOUT_SECONDS = 86400;
export const DEFAULT_SANDBOX_TAKEOVER_TTL_SECONDS = 300;
export const MIN_SANDBOX_TAKEOVER_TTL_SECONDS = 30;
export const MAX_SANDBOX_TAKEOVER_TTL_SECONDS = 3600;

export const DEFAULT_SANDBOX_CONFIG: SandboxConfig = {
  enabled: false,
  runtime: "auto",
  image: DEFAULT_SANDBOX_IMAGE,
  idleTimeoutSeconds: DEFAULT_SANDBOX_IDLE_TIMEOUT_SECONDS,
  takeoverTtlSeconds: DEFAULT_SANDBOX_TAKEOVER_TTL_SECONDS,
};

type Env = Readonly<Record<string, string | undefined>>;

const CONFIGURED_RUNTIMES: readonly ConfiguredSandboxRuntime[] = ["auto", "docker", "podman"];

function readEnabled(raw: string | undefined): boolean {
  if (raw === undefined) return false;
  const value = raw.trim().toLowerCase();
  if (value === "" || value === "0" || value === "false") return false;
  if (value === "1" || value === "true") return true;
  throw new ConfigError("TAPS_SANDBOX_ENABLED must be 1 or 0.");
}

function readRuntime(raw: string | undefined): ConfiguredSandboxRuntime {
  const value = (raw ?? "").trim().toLowerCase();
  if (value === "") return "auto";
  const match = CONFIGURED_RUNTIMES.find((candidate) => candidate === value);
  if (match === undefined) {
    throw new ConfigError("TAPS_SANDBOX_RUNTIME must be one of auto, docker or podman.");
  }
  return match;
}

function readImage(raw: string | undefined): string {
  if (raw === undefined) return DEFAULT_SANDBOX_IMAGE;
  const value = raw.trim();
  if (value === "") throw new ConfigError("TAPS_SANDBOX_IMAGE must not be empty.");
  if (value.length > 256) throw new ConfigError("TAPS_SANDBOX_IMAGE must be at most 256 characters.");
  for (let index = 0; index < value.length; index += 1) {
    const code = value.charCodeAt(index);
    if (code <= 0x20 || code === 0x7f || (code >= 0x80 && code <= 0x9f)) {
      throw new ConfigError("TAPS_SANDBOX_IMAGE must not contain whitespace or control characters.");
    }
  }
  return value;
}

function readWholeNumberInRange(
  raw: string | undefined,
  name: string,
  fallback: number,
  min: number,
  max: number,
): number {
  if (raw === undefined || raw.trim() === "") return fallback;
  const value = raw.trim();
  if (!/^\d+$/.test(value)) {
    throw new ConfigError(`${name} must be a whole number from ${min} to ${max}.`);
  }
  const parsed = Number(value);
  if (!Number.isSafeInteger(parsed) || parsed < min || parsed > max) {
    throw new ConfigError(`${name} must be between ${min} and ${max}, got ${parsed}.`);
  }
  return parsed;
}

function readControllerPort(raw: string | undefined): number | undefined {
  if (raw === undefined || raw.trim() === "") return undefined;
  const value = raw.trim();
  if (!/^\d+$/.test(value)) {
    throw new ConfigError("TAPS_SANDBOX_CONTROLLER_PORT must be a whole number from 1 to 65535.");
  }
  const port = Number(value);
  if (!Number.isSafeInteger(port) || port < 1 || port > 65535) {
    throw new ConfigError(`TAPS_SANDBOX_CONTROLLER_PORT must be between 1 and 65535, got ${port}.`);
  }
  return port;
}

function readControllerUrl(raw: string | undefined): string | undefined {
  if (raw === undefined || raw.trim() === "") return undefined;
  const value = raw.trim();
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw new ConfigError("TAPS_SANDBOX_CONTROLLER_URL must be a valid loopback http URL.");
  }
  if (url.protocol !== "http:") {
    throw new ConfigError("TAPS_SANDBOX_CONTROLLER_URL must use http.");
  }
  if (url.hostname !== "127.0.0.1" && url.hostname !== "[::1]" && url.hostname !== "::1") {
    throw new ConfigError("TAPS_SANDBOX_CONTROLLER_URL must point to 127.0.0.1 or [::1].");
  }
  if (url.username !== "" || url.password !== "") {
    throw new ConfigError("TAPS_SANDBOX_CONTROLLER_URL must not include user info.");
  }
  if (url.search !== "" || url.hash !== "") {
    throw new ConfigError("TAPS_SANDBOX_CONTROLLER_URL must not include a query or fragment.");
  }
  return value.replace(/\/+$/, "");
}

function readSeccompProfilePath(raw: string | undefined): string | undefined {
  const value = (raw ?? "").trim();
  return value === "" ? undefined : value;
}

/** Reads sandbox settings. Error messages never echo paths, URLs or tokens. */
export function readSandboxConfig(env: Env): SandboxConfig {
  const enabled = readEnabled(env["TAPS_SANDBOX_ENABLED"]);
  const runtime = readRuntime(env["TAPS_SANDBOX_RUNTIME"]);
  const image = readImage(env["TAPS_SANDBOX_IMAGE"]);
  const idleTimeoutSeconds = readWholeNumberInRange(
    env["TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS"],
    "TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS",
    DEFAULT_SANDBOX_IDLE_TIMEOUT_SECONDS,
    MIN_SANDBOX_IDLE_TIMEOUT_SECONDS,
    MAX_SANDBOX_IDLE_TIMEOUT_SECONDS,
  );
  const controllerPort = readControllerPort(env["TAPS_SANDBOX_CONTROLLER_PORT"]);
  const controllerUrl = readControllerUrl(env["TAPS_SANDBOX_CONTROLLER_URL"]);
  const seccompProfilePath = readSeccompProfilePath(env["TAPS_SANDBOX_SECCOMP_PROFILE"]);
  const takeoverTtlSeconds = readWholeNumberInRange(
    env["TAPS_SANDBOX_TAKEOVER_TTL_SECONDS"],
    "TAPS_SANDBOX_TAKEOVER_TTL_SECONDS",
    DEFAULT_SANDBOX_TAKEOVER_TTL_SECONDS,
    MIN_SANDBOX_TAKEOVER_TTL_SECONDS,
    MAX_SANDBOX_TAKEOVER_TTL_SECONDS,
  );
  return {
    enabled,
    runtime,
    image,
    idleTimeoutSeconds,
    takeoverTtlSeconds,
    ...(controllerPort === undefined ? {} : { controllerPort }),
    ...(controllerUrl === undefined ? {} : { controllerUrl }),
    ...(seccompProfilePath === undefined ? {} : { seccompProfilePath }),
  };
}
