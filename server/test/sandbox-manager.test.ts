import { describe, expect, test } from "bun:test";
import { DEFAULT_SANDBOX_CONFIG, type SandboxConfig } from "../src/config/sandbox.ts";
import { SandboxManager } from "../src/sandbox/manager.ts";
import type {
  CommandResult,
  DetectedRuntimeResult,
  ExecInContainerOptions,
  SandboxRuntimeAdapter,
} from "../src/sandbox/runtime.ts";
import { SandboxError } from "../src/sandbox/types.ts";

function encode(text: string): Uint8Array {
  return new TextEncoder().encode(text);
}

function ok(stdout = ""): CommandResult {
  return { exitCode: 0, stdout: encode(stdout), stderr: new Uint8Array(0) };
}

function failed(stdout = "", exitCode = 7): CommandResult {
  return { exitCode, stdout: encode(stdout), stderr: encode("failed") };
}

function healthJson(remainingSeconds: number, uptimeMs: number): string {
  return JSON.stringify({
    ok: true,
    uptimeMs,
    watchdog: {
      state: "running",
      idleTimeoutSeconds: 300,
      lastActivityAt: null,
      activityCount: 0,
      lastActivitySource: null,
      idleForSeconds: 0,
      remainingSeconds,
    },
  });
}

class FakeRuntime {
  available = true;
  reason: string | null = "docker is not installed";
  running = false;
  failStart = false;
  seccompMissing = false;
  failHealth = false;
  healthRemaining = 123;
  uptimeMs = 456;
  detectCalls = 0;
  startCalls = 0;
  isRunningCalls = 0;
  healthCalls = 0;
  activityCalls = 0;
  stopCalls = 0;
  removeCalls = 0;
  startOptions: unknown[] = [];

  detect(): Promise<DetectedRuntimeResult> {
    this.detectCalls += 1;
    if (!this.available) {
      return Promise.resolve({ runtime: null, available: false, reason: this.reason });
    }
    return Promise.resolve({ runtime: "docker", available: true, reason: null });
  }

  startContainer(options: unknown): Promise<string> {
    this.startCalls += 1;
    this.startOptions.push(options);
    if (this.seccompMissing) {
      return Promise.reject(new SandboxError("seccomp_profile_missing", "The sandbox seccomp profile is missing."));
    }
    if (this.failStart) {
      return Promise.reject(new SandboxError("sandbox_start_failed", "The sandbox container failed to start."));
    }
    this.running = true;
    return Promise.resolve("container-id");
  }

  isContainerRunning(): Promise<boolean> {
    this.isRunningCalls += 1;
    return Promise.resolve(this.running);
  }

  execInContainer(
    _runtime: string,
    _containerName: string,
    argv: readonly string[],
    _options?: ExecInContainerOptions,
  ): Promise<CommandResult> {
    const last = argv.at(-1) ?? "";
    if (argv[0] === "curl" && last.endsWith("/health")) {
      this.healthCalls += 1;
      if (this.failHealth) return Promise.resolve(failed());
      return Promise.resolve(ok(healthJson(this.healthRemaining, this.uptimeMs)));
    }
    if (argv[0] === "curl" && last.endsWith("/activity")) {
      this.activityCalls += 1;
      return Promise.resolve(ok(JSON.stringify({ ok: true })));
    }
    if (argv[0] === "curl" && last.endsWith("/shutdown")) {
      return Promise.resolve(ok(JSON.stringify({ ok: true, shuttingDown: true })));
    }
    return Promise.resolve(ok("{}"));
  }

  stopContainer(): Promise<void> {
    this.stopCalls += 1;
    this.running = false;
    return Promise.resolve();
  }

  removeContainer(): Promise<void> {
    this.removeCalls += 1;
    this.running = false;
    return Promise.resolve();
  }
}

function enabledConfig(overrides: Partial<SandboxConfig> = {}): SandboxConfig {
  return {
    ...DEFAULT_SANDBOX_CONFIG,
    enabled: true,
    ...overrides,
  };
}

function makeManager(
  fake: FakeRuntime,
  options: Partial<{ healthTimeoutMs: number; healthPollIntervalMs: number; config: SandboxConfig }> = {},
): SandboxManager {
  return new SandboxManager({
    config: options.config ?? enabledConfig(),
    runtime: fake as unknown as SandboxRuntimeAdapter,
    healthTimeoutMs: options.healthTimeoutMs ?? 1000,
    healthPollIntervalMs: options.healthPollIntervalMs ?? 5,
  });
}

describe("SandboxManager lifecycle", () => {
  test("disabled manager reports disabled and refuses to run", async () => {
    const fake = new FakeRuntime();
    const manager = new SandboxManager({
      config: { ...DEFAULT_SANDBOX_CONFIG },
      runtime: fake as unknown as SandboxRuntimeAdapter,
    });
    const status = await manager.status();
    expect(status).toMatchObject({
      enabled: false,
      runtime: null,
      available: false,
      state: "disabled",
      idleRemainingSeconds: null,
      uptimeMs: null,
      activeTakeoverCount: 0,
      takeoverActive: false,
      error: null,
    });
    await expect(manager.ensureRunning()).rejects.toMatchObject({ code: "sandbox_disabled" });
    expect(fake.detectCalls).toBe(0);
    expect(fake.startCalls).toBe(0);
    await manager.shutdown();
    expect((await manager.status()).state).toBe("disabled");
  });

  test("unavailable runtime never starts a container", async () => {
    const fake = new FakeRuntime();
    fake.available = false;
    const manager = makeManager(fake);
    const status = await manager.status();
    expect(status.runtime).toBeNull();
    expect(status.available).toBe(false);
    expect(status.state).toBe("unavailable");
    expect(status.error).toContain("docker");
    expect(fake.startCalls).toBe(0);
    await expect(manager.ensureRunning()).rejects.toMatchObject({ code: "sandbox_unavailable" });
    expect(fake.startCalls).toBe(0);
    await manager.shutdown();
  });

  test("lazy start, concurrent coalescing and cleanup commands", async () => {
    const fake = new FakeRuntime();
    const manager = makeManager(fake);
    const before = await manager.status();
    expect(before.state).toBe("stopped");
    expect(before.runtime).toBe("docker");
    expect(before.available).toBe(true);
    expect(fake.startCalls).toBe(0);
    expect(fake.healthCalls).toBe(0);

    const [clientA, clientB, clientC] = await Promise.all([
      manager.ensureRunning(),
      manager.ensureRunning(),
      manager.ensureRunning(),
    ]);
    expect(clientA).toBe(clientB);
    expect(clientB).toBe(clientC);
    expect(fake.startCalls).toBe(1);
    expect(fake.healthCalls).toBeGreaterThanOrEqual(1);
    const running = await manager.status();
    expect(running).toMatchObject({
      state: "running",
      runtime: "docker",
      available: true,
      idleRemainingSeconds: 123,
      uptimeMs: 456,
      error: null,
    });
    await manager.shutdown();
    expect(fake.stopCalls).toBeGreaterThanOrEqual(1);
    expect(fake.removeCalls).toBeGreaterThanOrEqual(1);
    expect((await manager.status()).state).toBe("stopped");
  });

  test("status polling neither starts the container nor records activity", async () => {
    const fake = new FakeRuntime();
    const manager = makeManager(fake);
    const client = await manager.ensureRunning();
    expect(client).toBeDefined();
    const healthBefore = fake.healthCalls;
    const activitiesBefore = fake.activityCalls;
    const startsBefore = fake.startCalls;
    fake.healthRemaining = 77;
    const statusA = await manager.status();
    const statusB = await manager.status();
    expect(statusA.idleRemainingSeconds).toBe(77);
    expect(statusB.idleRemainingSeconds).toBe(77);
    expect(fake.healthCalls).toBeGreaterThan(healthBefore);
    expect(fake.activityCalls).toBe(activitiesBefore);
    expect(fake.startCalls).toBe(startsBefore);
    await manager.shutdown();
  });

  test("failed start leaves an error state and a later start recovers", async () => {
    const fake = new FakeRuntime();
    fake.failStart = true;
    const manager = makeManager(fake);
    await expect(manager.ensureRunning()).rejects.toMatchObject({ code: "sandbox_start_failed" });
    expect(fake.startCalls).toBe(1);
    expect(fake.stopCalls).toBeGreaterThanOrEqual(1);
    expect(fake.removeCalls).toBeGreaterThanOrEqual(1);
    const failedStatus = await manager.status();
    expect(failedStatus.state).toBe("error");
    expect(failedStatus.error).not.toBeNull();

    fake.failStart = false;
    await manager.ensureRunning();
    expect(fake.startCalls).toBe(2);
    const recovered = await manager.status();
    expect(recovered.state).toBe("running");
    expect(recovered.error).toBeNull();
    await manager.shutdown();
  });

  test("health timeout fails start cleanly and missing seccomp stays fail-closed", async () => {
    const fake = new FakeRuntime();
    fake.failHealth = true;
    const manager = makeManager(fake, { healthTimeoutMs: 40, healthPollIntervalMs: 5 });
    await expect(manager.ensureRunning()).rejects.toMatchObject({ code: "sandbox_start_failed" });
    expect(fake.removeCalls).toBeGreaterThanOrEqual(1);
    await manager.shutdown();

    const seccompFake = new FakeRuntime();
    seccompFake.seccompMissing = true;
    const seccompManager = makeManager(seccompFake);
    await expect(seccompManager.ensureRunning()).rejects.toMatchObject({
      code: "seccomp_profile_missing",
    });
    expect(seccompFake.startCalls).toBe(1);
    expect(seccompFake.removeCalls).toBeGreaterThanOrEqual(1);
    expect((await seccompManager.status()).state).toBe("error");
    await seccompManager.shutdown();
  });

  test("idle self-shutdown transitions to stopped and restarts on next demand", async () => {
    const fake = new FakeRuntime();
    const manager = makeManager(fake);
    await manager.ensureRunning();
    expect(fake.startCalls).toBe(1);

    fake.running = false;
    const stopped = await manager.status();
    expect(stopped.state).toBe("stopped");
    expect(stopped.idleRemainingSeconds).toBeNull();
    expect(stopped.uptimeMs).toBeNull();
    expect(fake.startCalls).toBe(1);
    expect(fake.removeCalls).toBeGreaterThanOrEqual(1);

    await manager.ensureRunning();
    expect(fake.startCalls).toBe(2);
    expect((await manager.status()).state).toBe("running");

    fake.running = false;
    expect((await manager.status()).state).toBe("stopped");
    await manager.ensureRunning();
    expect(fake.startCalls).toBe(3);
    await manager.shutdown();
  });

  test("external controller URL is verified without starting a container", async () => {
    let healthCalls = 0;
    let shutdownCalls = 0;
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      fetch(request) {
        const path = new URL(request.url).pathname;
        if (path === "/health") {
          healthCalls += 1;
          return Response.json({
            ok: true,
            uptimeMs: 55,
            watchdog: {
              state: "running",
              idleTimeoutSeconds: 300,
              lastActivityAt: null,
              activityCount: 0,
              lastActivitySource: null,
              idleForSeconds: 0,
              remainingSeconds: 250,
            },
          });
        }
        if (path === "/shutdown") {
          shutdownCalls += 1;
          return Response.json({ ok: true, shuttingDown: true }, { status: 202 });
        }
        return new Response("not found", { status: 404 });
      },
    });
    const fake = new FakeRuntime();
    try {
      const manager = new SandboxManager({
        config: enabledConfig({ controllerUrl: `http://127.0.0.1:${server.port}` }),
        runtime: fake as unknown as SandboxRuntimeAdapter,
      });
      const client = await manager.ensureRunning();
      expect(client).toBeDefined();
      const status = await manager.status();
      expect(status).toMatchObject({
        state: "running",
        runtime: null,
        available: true,
        idleRemainingSeconds: 250,
        uptimeMs: 55,
      });
      expect(fake.detectCalls).toBe(0);
      expect(fake.startCalls).toBe(0);
      expect(healthCalls).toBeGreaterThanOrEqual(2);
      await manager.shutdown();
      expect(shutdownCalls).toBe(1);
    } finally {
      await server.stop(true);
    }
  });

  test("shutdown revokes takeovers and stops cleanly", async () => {
    const fake = new FakeRuntime();
    const manager = makeManager(fake);
    await manager.ensureRunning();
    const takeover = await manager.createTakeover({ ttlSeconds: 60 });
    expect(takeover.id.startsWith("tko_")).toBe(true);
    expect((await manager.status()).activeTakeoverCount).toBe(1);
    expect((await manager.status()).takeoverActive).toBe(true);
    await manager.shutdown();
    const after = await manager.status();
    expect(after.activeTakeoverCount).toBe(0);
    expect(after.takeoverActive).toBe(false);
    expect(after.state).toBe("stopped");
    await manager.shutdown();
  });
});
