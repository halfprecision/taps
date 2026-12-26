import { describe, expect, test } from "bun:test";
import { ConfigError, DEFAULT_CONFIG, loadConfig } from "../src/config/config.ts";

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
