import { describe, expect, test } from "bun:test";
import { resolve } from "node:path";
import {
  attachmentsDirectory,
  ConfigError,
  DEFAULT_CONFIG,
  DEFAULT_MAX_ATTACHMENT_BYTES,
  DEFAULT_SANDBOX_CONFIG,
  loadConfig,
  maxAttachmentBytes,
} from "../src/config/config.ts";

describe("loadConfig", () => {
  test("uses defaults when nothing is set", () => {
    expect(loadConfig({})).toEqual(DEFAULT_CONFIG);
  });

  test("reads values from the environment", () => {
    const config = loadConfig({
      TAPS_HOST: "0.0.0.0",
      TAPS_PORT: "9000",
      TAPS_DB_PATH: "/tmp/taps-test.sqlite",
      TAPS_LOG_LEVEL: "debug",
    });
    expect(config).toEqual({
      host: "0.0.0.0",
      port: 9000,
      databasePath: "/tmp/taps-test.sqlite",
      logLevel: "debug",
      web: { searchProvider: "auto", timeoutSeconds: 15 },
      sandbox: DEFAULT_SANDBOX_CONFIG,
    });
  });

  test("rejects a port that is not a number", () => {
    expect(() => loadConfig({ TAPS_PORT: "eighty" })).toThrow(ConfigError);
  });

  test("rejects a port outside the valid range", () => {
    expect(() => loadConfig({ TAPS_PORT: "70000" })).toThrow(ConfigError);
    expect(() => loadConfig({ TAPS_PORT: "0" })).toThrow(ConfigError);
  });

  test("rejects an unknown log level", () => {
    expect(() => loadConfig({ TAPS_LOG_LEVEL: "loud" })).toThrow(ConfigError);
  });

  test("rejects an empty database path", () => {
    expect(() => loadConfig({ TAPS_DB_PATH: "   " })).toThrow(ConfigError);
  });

  test("reads the admin token, trimming it and treating blank as unset", () => {
    const token = "taps-" + "admin-".repeat(3) + "7c1";
    expect(loadConfig({ TAPS_ADMIN_TOKEN: `  ${token}  ` }).adminToken).toBe(token);
    expect("adminToken" in loadConfig({})).toBe(false);
    expect("adminToken" in loadConfig({ TAPS_ADMIN_TOKEN: "   " })).toBe(false);
  });

  test("rejects an admin token with characters outside visible ASCII without echoing it", () => {
    const bad = "bad-token-with-space " + "secret";
    for (const value of [bad, "tab\tvalue", "line\nvalue", "unicode-é"]) {
      try {
        loadConfig({ TAPS_ADMIN_TOKEN: value });
        throw new Error("expected ConfigError");
      } catch (error) {
        expect(error).toBeInstanceOf(ConfigError);
        expect((error as ConfigError).message).toBe("TAPS_ADMIN_TOKEN must contain only visible ASCII characters.");
        expect((error as ConfigError).message).not.toContain(value);
      }
    }
  });

  test("reads the two boolean flags strictly", () => {
    for (const name of ["TAPS_CONFIG_READONLY", "TAPS_ALLOW_CLI_PROVIDERS"] as const) {
      const field = name === "TAPS_CONFIG_READONLY" ? "configReadonly" : "allowCliProviders";
      for (const value of ["1", "true", " TRUE "]) {
        const config = loadConfig({ [name]: value });
        expect(config[field], `${name}=${value}`).toBe(true);
      }
      for (const value of [undefined, "", "   ", "0", "false", " False "]) {
        const env = value === undefined ? {} : { [name]: value };
        const config = loadConfig(env);
        expect(field in config, `${name}=${String(value)}`).toBe(false);
      }
      for (const value of ["yes", "2", "on", "1 0"]) {
        try {
          loadConfig({ [name]: value });
          throw new Error("expected ConfigError");
        } catch (error) {
          expect(error).toBeInstanceOf(ConfigError);
          expect((error as ConfigError).message).toBe(`${name} must be 1 or 0.`);
        }
      }
    }
  });

  test("reads task concurrency and leaves it out when blank or unset", () => {
    expect(loadConfig({ TAPS_TASK_CONCURRENCY: "3" }).taskConcurrency).toBe(3);
    expect("taskConcurrency" in loadConfig({})).toBe(false);
    expect("taskConcurrency" in loadConfig({ TAPS_TASK_CONCURRENCY: "" })).toBe(false);
    expect("taskConcurrency" in loadConfig({ TAPS_TASK_CONCURRENCY: "   " })).toBe(false);
    expect(loadConfig({ TAPS_TASK_CONCURRENCY: "" })).toEqual(DEFAULT_CONFIG);
  });

  test("rejects a task concurrency outside 2 to 4 or not a whole number", () => {
    for (const value of ["1", "5", "0", "-2", "2.5", "two", "3x"]) {
      expect(() => loadConfig({ TAPS_TASK_CONCURRENCY: value })).toThrow(ConfigError);
    }
  });
});

describe("attachment config", () => {
  test("TAPS_DATA_DIR is trimmed and blank counts as unset", () => {
    expect(loadConfig({ TAPS_DATA_DIR: "  /srv/taps  " }).dataDir).toBe("/srv/taps");
    expect("dataDir" in loadConfig({ TAPS_DATA_DIR: "   " })).toBe(false);
    expect(loadConfig({ TAPS_DATA_DIR: "   " })).toEqual(DEFAULT_CONFIG);
  });

  test("TAPS_MAX_ATTACHMENT_BYTES accepts whole numbers in range and defaults when unset", () => {
    expect(DEFAULT_MAX_ATTACHMENT_BYTES).toBe(20 * 1024 * 1024);
    expect(maxAttachmentBytes(DEFAULT_CONFIG)).toBe(DEFAULT_MAX_ATTACHMENT_BYTES);
    expect(loadConfig({ TAPS_MAX_ATTACHMENT_BYTES: "1" }).maxAttachmentBytes).toBe(1);
    expect(loadConfig({ TAPS_MAX_ATTACHMENT_BYTES: "104857600" }).maxAttachmentBytes).toBe(104857600);
    expect(loadConfig({ TAPS_MAX_ATTACHMENT_BYTES: " 1234 " }).maxAttachmentBytes).toBe(1234);
    expect("maxAttachmentBytes" in loadConfig({ TAPS_MAX_ATTACHMENT_BYTES: "  " })).toBe(false);
    expect(maxAttachmentBytes({ ...DEFAULT_CONFIG, maxAttachmentBytes: 777 })).toBe(777);
  });

  test("TAPS_MAX_ATTACHMENT_BYTES rejects bad values", () => {
    for (const raw of ["0", "-1", "1.5", "abc", "104857601"]) {
      expect(() => loadConfig({ TAPS_MAX_ATTACHMENT_BYTES: raw })).toThrow(ConfigError);
    }
  });

  test("attachmentsDirectory is absolute and follows dataDir or the database directory", () => {
    expect(attachmentsDirectory(DEFAULT_CONFIG)).toBe(resolve("data", "attachments"));
    expect(attachmentsDirectory({ ...DEFAULT_CONFIG, databasePath: "/srv/taps.sqlite" })).toBe(
      resolve("/srv", "attachments"),
    );
    expect(
      attachmentsDirectory({
        ...DEFAULT_CONFIG,
        databasePath: "/srv/taps.sqlite",
        dataDir: "/mnt/taps-data",
      }),
    ).toBe(resolve("/mnt/taps-data", "attachments"));
    expect(attachmentsDirectory({ ...DEFAULT_CONFIG, databasePath: ":memory:" })).toBe(
      resolve("data", "attachments"),
    );
  });
});
