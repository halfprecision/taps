import { describe, expect, test } from "bun:test";
import { ConfigError, DEFAULT_CONFIG, loadConfig } from "../src/config/config.ts";
import {
  DEFAULT_SANDBOX_CONFIG,
  DEFAULT_SANDBOX_IDLE_TIMEOUT_SECONDS,
  DEFAULT_SANDBOX_IMAGE,
  DEFAULT_SANDBOX_TAKEOVER_TTL_SECONDS,
  readSandboxConfig,
} from "../src/config/sandbox.ts";

describe("sandbox config", () => {
  test("defaults are disabled with safe defaults", () => {
    expect(readSandboxConfig({})).toEqual({
      enabled: false,
      runtime: "auto",
      image: DEFAULT_SANDBOX_IMAGE,
      idleTimeoutSeconds: DEFAULT_SANDBOX_IDLE_TIMEOUT_SECONDS,
      takeoverTtlSeconds: DEFAULT_SANDBOX_TAKEOVER_TTL_SECONDS,
    });
    expect(DEFAULT_SANDBOX_CONFIG).toEqual({
      enabled: false,
      runtime: "auto",
      image: "taps-sandbox:latest",
      idleTimeoutSeconds: 300,
      takeoverTtlSeconds: 300,
    });
    expect(DEFAULT_CONFIG.sandbox).toEqual(DEFAULT_SANDBOX_CONFIG);
  });

  test("reads all environment variables", () => {
    const config = readSandboxConfig({
      TAPS_SANDBOX_ENABLED: "true",
      TAPS_SANDBOX_RUNTIME: "PODMAN",
      TAPS_SANDBOX_IMAGE: " registry.example/taps-sandbox:1.2 ",
      TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS: "600",
      TAPS_SANDBOX_CONTROLLER_PORT: "12345",
      TAPS_SANDBOX_CONTROLLER_URL: "http://127.0.0.1:8910///",
      TAPS_SANDBOX_SECCOMP_PROFILE: " /tmp/seccomp.json ",
      TAPS_SANDBOX_TAKEOVER_TTL_SECONDS: "120",
    });
    expect(config).toEqual({
      enabled: true,
      runtime: "podman",
      image: "registry.example/taps-sandbox:1.2",
      idleTimeoutSeconds: 600,
      takeoverTtlSeconds: 120,
      controllerPort: 12345,
      controllerUrl: "http://127.0.0.1:8910",
      seccompProfilePath: "/tmp/seccomp.json",
    });
  });

  test("accepts boolean spellings and loopback IPv6 controller URL", () => {
    expect(readSandboxConfig({ TAPS_SANDBOX_ENABLED: "1" }).enabled).toBe(true);
    for (const value of ["", "0", "false", " FALSE "]) {
      expect(readSandboxConfig({ TAPS_SANDBOX_ENABLED: value }).enabled).toBe(false);
    }
    expect(readSandboxConfig({ TAPS_SANDBOX_RUNTIME: "Docker" }).runtime).toBe("docker");
    expect(readSandboxConfig({ TAPS_SANDBOX_RUNTIME: "" }).runtime).toBe("auto");
    expect(
      readSandboxConfig({ TAPS_SANDBOX_CONTROLLER_URL: "http://[::1]:8910/" }).controllerUrl,
    ).toBe("http://[::1]:8910");
    expect(readSandboxConfig({ TAPS_SANDBOX_CONTROLLER_PORT: "1" }).controllerPort).toBe(1);
    expect(readSandboxConfig({ TAPS_SANDBOX_CONTROLLER_PORT: "65535" }).controllerPort).toBe(65535);
    expect(readSandboxConfig({ TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS: "10" }).idleTimeoutSeconds).toBe(10);
    expect(readSandboxConfig({ TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS: "86400" }).idleTimeoutSeconds).toBe(86400);
    expect(readSandboxConfig({ TAPS_SANDBOX_TAKEOVER_TTL_SECONDS: "30" }).takeoverTtlSeconds).toBe(30);
    expect(readSandboxConfig({ TAPS_SANDBOX_TAKEOVER_TTL_SECONDS: "3600" }).takeoverTtlSeconds).toBe(3600);
  });

  test("rejects invalid values with ConfigError", () => {
    const invalid: ReadonlyArray<Record<string, string>> = [
      { TAPS_SANDBOX_ENABLED: "yes" },
      { TAPS_SANDBOX_ENABLED: "2" },
      { TAPS_SANDBOX_RUNTIME: "lxc" },
      { TAPS_SANDBOX_IMAGE: "" },
      { TAPS_SANDBOX_IMAGE: "   " },
      { TAPS_SANDBOX_IMAGE: "has space" },
      { TAPS_SANDBOX_IMAGE: "bad\nname" },
      { TAPS_SANDBOX_IMAGE: "a".repeat(257) },
      { TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS: "9" },
      { TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS: "86401" },
      { TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS: "1.5" },
      { TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS: "abc" },
      { TAPS_SANDBOX_CONTROLLER_PORT: "0" },
      { TAPS_SANDBOX_CONTROLLER_PORT: "65536" },
      { TAPS_SANDBOX_CONTROLLER_PORT: "1.5" },
      { TAPS_SANDBOX_CONTROLLER_PORT: "abc" },
      { TAPS_SANDBOX_CONTROLLER_URL: "not a url" },
      { TAPS_SANDBOX_CONTROLLER_URL: "https://127.0.0.1:8910" },
      { TAPS_SANDBOX_CONTROLLER_URL: "http://example.com:8910" },
      { TAPS_SANDBOX_CONTROLLER_URL: "http://10.0.0.2:8910" },
      { TAPS_SANDBOX_CONTROLLER_URL: "http://user:pass@127.0.0.1:8910" },
      { TAPS_SANDBOX_CONTROLLER_URL: "http://127.0.0.1:8910/?x=1" },
      { TAPS_SANDBOX_CONTROLLER_URL: "http://127.0.0.1:8910/#frag" },
      { TAPS_SANDBOX_TAKEOVER_TTL_SECONDS: "29" },
      { TAPS_SANDBOX_TAKEOVER_TTL_SECONDS: "3601" },
      { TAPS_SANDBOX_TAKEOVER_TTL_SECONDS: "abc" },
    ];
    for (const env of invalid) {
      expect(() => readSandboxConfig(env), JSON.stringify(env)).toThrow(ConfigError);
    }
  });

  test("loadConfig wires sandbox settings", () => {
    expect(loadConfig({}).sandbox).toEqual(DEFAULT_SANDBOX_CONFIG);
    const config = loadConfig({
      TAPS_SANDBOX_ENABLED: "1",
      TAPS_SANDBOX_RUNTIME: "docker",
      TAPS_SANDBOX_IMAGE: "custom:test",
      TAPS_SANDBOX_IDLE_TIMEOUT_SECONDS: "42",
      TAPS_SANDBOX_TAKEOVER_TTL_SECONDS: "99",
    });
    expect(config.sandbox).toEqual({
      enabled: true,
      runtime: "docker",
      image: "custom:test",
      idleTimeoutSeconds: 42,
      takeoverTtlSeconds: 99,
    });
  });
});
