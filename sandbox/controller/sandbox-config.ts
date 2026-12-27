export interface SandboxConfig {
  readonly idleTimeoutSeconds: number;
  readonly idleCheckIntervalMs: number;
  readonly controlHost: string;
  readonly controlPort: number;
  readonly egressProxyEnabled: boolean;
  readonly egressProxyPort: number;
  readonly egressAllowLocalFixtures: boolean;
  readonly egressExtraBlockedCidrs: readonly string[];
  readonly displayWidth: number;
  readonly displayHeight: number;
  readonly supervisorPid: number | null;
}

const LOOPBACK_HOSTS = new Set(["127.0.0.1", "::1"]);

function readEnv(env: Record<string, string | undefined>, key: string): string | undefined {
  const value = env[key];
  if (value === undefined) return undefined;
  const trimmed = value.trim();
  return trimmed === "" ? undefined : trimmed;
}

function parseIntInRange(
  env: Record<string, string | undefined>,
  key: string,
  defaultValue: number,
  min: number,
  max: number,
): number {
  const raw = readEnv(env, key);
  if (raw === undefined) return defaultValue;
  if (!/^-?\d+$/.test(raw)) {
    throw new Error(`${key} must be an integer between ${min} and ${max}`);
  }
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < min || value > max) {
    throw new Error(`${key} must be an integer between ${min} and ${max}`);
  }
  return value;
}

function parseBoolean(
  env: Record<string, string | undefined>,
  key: string,
  defaultValue: boolean,
): boolean {
  const raw = readEnv(env, key);
  if (raw === undefined) return defaultValue;
  const normalized = raw.toLowerCase();
  if (normalized === "1" || normalized === "true") return true;
  if (normalized === "0" || normalized === "false") return false;
  throw new Error(`${key} must be one of 1, true, 0, or false`);
}

function parseLoopbackHost(env: Record<string, string | undefined>, key: string): string {
  const raw = readEnv(env, key);
  if (raw === undefined) return "127.0.0.1";
  if (!LOOPBACK_HOSTS.has(raw)) {
    throw new Error(`${key} must be a loopback address (127.0.0.1 or ::1), got ${JSON.stringify(raw)}`);
  }
  return raw;
}

function parseCidrList(env: Record<string, string | undefined>, key: string): string[] {
  const raw = readEnv(env, key);
  if (raw === undefined) return [];
  return raw
    .split(",")
    .map((entry) => entry.trim())
    .filter((entry) => entry !== "");
}

function parseSupervisorPid(env: Record<string, string | undefined>, key: string): number | null {
  const raw = readEnv(env, key);
  if (raw === undefined) return null;
  if (!/^\d+$/.test(raw)) {
    throw new Error(`${key} must be a positive integer`);
  }
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value <= 0) {
    throw new Error(`${key} must be a positive integer`);
  }
  return value;
}

export function parseSandboxConfig(env: Record<string, string | undefined>): SandboxConfig {
  return {
    idleTimeoutSeconds: parseIntInRange(env, "TAPS_IDLE_TIMEOUT_SECONDS", 300, 10, 86400),
    idleCheckIntervalMs: parseIntInRange(env, "TAPS_IDLE_CHECK_INTERVAL_MS", 1000, 50, 60000),
    controlHost: parseLoopbackHost(env, "TAPS_CONTROL_HOST"),
    controlPort: parseIntInRange(env, "TAPS_CONTROL_PORT", 8910, 0, 65535),
    egressProxyEnabled: parseBoolean(env, "TAPS_EGRESS_PROXY_ENABLED", true),
    egressProxyPort: parseIntInRange(env, "TAPS_EGRESS_PROXY_PORT", 8911, 0, 65535),
    egressAllowLocalFixtures: parseBoolean(env, "TAPS_EGRESS_ALLOW_LOCAL_FIXTURES", false),
    egressExtraBlockedCidrs: parseCidrList(env, "TAPS_EGRESS_EXTRA_BLOCKED_CIDRS"),
    displayWidth: parseIntInRange(env, "TAPS_DISPLAY_WIDTH", 1280, 320, 3840),
    displayHeight: parseIntInRange(env, "TAPS_DISPLAY_HEIGHT", 800, 240, 2160),
    supervisorPid: parseSupervisorPid(env, "TAPS_SUPERVISOR_PID"),
  };
}
