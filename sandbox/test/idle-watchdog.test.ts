import { describe, expect, test } from "bun:test";
import { IdleWatchdog, type ShutdownReason } from "../controller/idle-watchdog.ts";
import { parseSandboxConfig } from "../controller/sandbox-config.ts";

describe("IdleWatchdog", () => {
  test("triggers idle timeout exactly at the threshold and only once", async () => {
    let now = 1_000;
    const reasons: ShutdownReason[] = [];
    const watchdog = new IdleWatchdog({
      now: () => now,
      timeoutMs: 5_000,
      onShutdown: (reason) => {
        reasons.push(reason);
      },
    });

    now = 5_999;
    expect(await watchdog.tick()).toBe(false);
    expect(reasons).toEqual([]);
    expect(watchdog.status().state).toBe("running");

    now = 6_000;
    expect(await watchdog.tick()).toBe(true);
    expect(reasons).toEqual(["idle_timeout"]);
    expect(watchdog.status().state).toBe("stopped");
    expect(watchdog.status().shutdownReason).toBe("idle_timeout");

    expect(await watchdog.tick()).toBe(false);
    expect(reasons).toEqual(["idle_timeout"]);
  });

  test("recordActivity resets the idle timer and tracks count and source", async () => {
    let now = 0;
    const reasons: ShutdownReason[] = [];
    const watchdog = new IdleWatchdog({
      now: () => now,
      timeoutMs: 10_000,
      onShutdown: (reason) => {
        reasons.push(reason);
      },
    });

    now = 4_000;
    watchdog.recordActivity("click");
    expect(watchdog.status().activityCount).toBe(1);
    expect(watchdog.status().lastActivitySource).toBe("click");
    expect(watchdog.status().lastActivityMs).toBe(4_000);

    now = 9_999;
    expect(await watchdog.tick()).toBe(false);
    now = 14_000;
    expect(await watchdog.tick()).toBe(true);
    expect(reasons).toEqual(["idle_timeout"]);
  });

  test("supports manual and signal shutdowns", async () => {
    const manualReasons: ShutdownReason[] = [];
    const manual = new IdleWatchdog({
      now: () => 0,
      timeoutMs: 100,
      onShutdown: (reason) => {
        manualReasons.push(reason);
      },
    });
    await manual.shutdown("manual");
    expect(manualReasons).toEqual(["manual"]);
    expect(manual.status().shutdownReason).toBe("manual");
    expect(manual.status().state).toBe("stopped");

    const signalReasons: ShutdownReason[] = [];
    const signal = new IdleWatchdog({
      now: () => 0,
      timeoutMs: 100,
      onShutdown: (reason) => {
        signalReasons.push(reason);
      },
    });
    await signal.shutdown("signal");
    expect(signalReasons).toEqual(["signal"]);
    expect(signal.status().shutdownReason).toBe("signal");
    expect(signal.status().state).toBe("stopped");
  });

  test("concurrent shutdown calls share one promise and run onShutdown once", async () => {
    let release!: () => void;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    let calls = 0;
    const seenReasons: ShutdownReason[] = [];
    const watchdog = new IdleWatchdog({
      now: () => 0,
      timeoutMs: 100,
      onShutdown: async (reason) => {
        calls += 1;
        seenReasons.push(reason);
        await gate;
      },
    });

    const first = watchdog.shutdown("manual");
    const second = watchdog.shutdown("signal");
    expect(first).toBe(second);
    expect(calls).toBe(1);
    expect(seenReasons).toEqual(["manual"]);
    expect(watchdog.status().state).toBe("shutting_down");

    watchdog.recordActivity("late-activity");
    expect(watchdog.status().activityCount).toBe(0);
    expect(watchdog.status().lastActivitySource).toBeNull();

    release();
    await first;
    expect(await second).toBeUndefined();
    expect(watchdog.status().state).toBe("stopped");

    const third = watchdog.shutdown("manual");
    await third;
    expect(calls).toBe(1);
  });

  test("transitions to stopped even when onShutdown throws and stays idempotent", async () => {
    let calls = 0;
    const watchdog = new IdleWatchdog({
      now: () => 0,
      timeoutMs: 100,
      onShutdown: async () => {
        calls += 1;
        throw new Error("shutdown boom");
      },
    });

    const first = watchdog.shutdown("manual");
    await expect(first).rejects.toThrow("shutdown boom");
    expect(watchdog.status().state).toBe("stopped");
    expect(calls).toBe(1);

    const second = watchdog.shutdown("signal");
    expect(second).toBe(first);
    await expect(second).rejects.toThrow("shutdown boom");
    expect(calls).toBe(1);
  });

  test("stop() prevents timer-driven shutdown", async () => {
    let now = 0;
    let calls = 0;
    const watchdog = new IdleWatchdog({
      now: () => now,
      timeoutMs: 100,
      checkIntervalMs: 1_000,
      onShutdown: () => {
        calls += 1;
      },
    });

    watchdog.start();
    now = 1_000;
    watchdog.stop();
    expect(await watchdog.tick()).toBe(false);
    expect(calls).toBe(0);
    expect(watchdog.status().state).toBe("stopped");
  });

  test("start() runs interval ticks and triggers idle shutdown", async () => {
    let calls = 0;
    const watchdog = new IdleWatchdog({
      timeoutMs: 5,
      checkIntervalMs: 5,
      onShutdown: () => {
        calls += 1;
      },
    });
    watchdog.start();
    await Bun.sleep(40);
    expect(calls).toBe(1);
    expect(watchdog.status().state).toBe("stopped");
  });

  test("status reports idle and remaining time", () => {
    let now = 100;
    const watchdog = new IdleWatchdog({
      now: () => now,
      timeoutMs: 1_000,
      onShutdown: () => undefined,
    });
    expect(watchdog.status().idleMs).toBe(0);
    expect(watchdog.status().remainingMs).toBe(1_000);
    now = 650;
    const status = watchdog.status();
    expect(status.idleMs).toBe(550);
    expect(status.remainingMs).toBe(450);
    expect(status.timeoutMs).toBe(1_000);
  });

  test("rejects invalid constructor options", () => {
    expect(
      () => new IdleWatchdog({ timeoutMs: 0, onShutdown: () => undefined }),
    ).toThrow();
    expect(
      () =>
        new IdleWatchdog({
          timeoutMs: 100,
          checkIntervalMs: 0,
          onShutdown: () => undefined,
        }),
    ).toThrow();
  });
});

describe("parseSandboxConfig", () => {
  test("returns documented defaults", () => {
    const config = parseSandboxConfig({});
    expect(config).toEqual({
      idleTimeoutSeconds: 300,
      idleCheckIntervalMs: 1_000,
      controlHost: "127.0.0.1",
      controlPort: 8910,
      egressProxyEnabled: true,
      egressProxyPort: 8911,
      egressAllowLocalFixtures: false,
      egressExtraBlockedCidrs: [],
      displayWidth: 1_280,
      displayHeight: 800,
      supervisorPid: null,
    });
  });

  test("applies environment overrides", () => {
    const config = parseSandboxConfig({
      TAPS_IDLE_TIMEOUT_SECONDS: "60",
      TAPS_IDLE_CHECK_INTERVAL_MS: "250",
      TAPS_CONTROL_HOST: "::1",
      TAPS_CONTROL_PORT: "0",
      TAPS_EGRESS_PROXY_ENABLED: "0",
      TAPS_EGRESS_PROXY_PORT: "9000",
      TAPS_EGRESS_ALLOW_LOCAL_FIXTURES: "true",
      TAPS_EGRESS_EXTRA_BLOCKED_CIDRS: " 93.184.216.0/24 , , 2001:db8:1::/48 ",
      TAPS_DISPLAY_WIDTH: "1920",
      TAPS_DISPLAY_HEIGHT: "1080",
      TAPS_SUPERVISOR_PID: "4242",
    });
    expect(config).toEqual({
      idleTimeoutSeconds: 60,
      idleCheckIntervalMs: 250,
      controlHost: "::1",
      controlPort: 0,
      egressProxyEnabled: false,
      egressProxyPort: 9000,
      egressAllowLocalFixtures: true,
      egressExtraBlockedCidrs: ["93.184.216.0/24", "2001:db8:1::/48"],
      displayWidth: 1_920,
      displayHeight: 1_080,
      supervisorPid: 4_242,
    });
  });

  test("accepts false spellings and rejects malformed booleans", () => {
    expect(parseSandboxConfig({ TAPS_EGRESS_PROXY_ENABLED: "false" }).egressProxyEnabled).toBe(false);
    expect(parseSandboxConfig({ TAPS_EGRESS_ALLOW_LOCAL_FIXTURES: "1" }).egressAllowLocalFixtures).toBe(true);
    expect(() => parseSandboxConfig({ TAPS_EGRESS_PROXY_ENABLED: "maybe" })).toThrow();
  });

  test("rejects non-loopback control hosts", () => {
    for (const host of ["0.0.0.0", "::", "192.168.1.20", "10.0.0.2", "example.com", "localhost"]) {
      expect(() => parseSandboxConfig({ TAPS_CONTROL_HOST: host })).toThrow(/loopback/);
    }
  });

  test("rejects out-of-range and malformed numbers", () => {
    expect(() => parseSandboxConfig({ TAPS_IDLE_TIMEOUT_SECONDS: "9" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_IDLE_TIMEOUT_SECONDS: "86401" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_IDLE_TIMEOUT_SECONDS: "abc" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_IDLE_TIMEOUT_SECONDS: "1.5" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_CONTROL_PORT: "-1" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_CONTROL_PORT: "65536" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_IDLE_CHECK_INTERVAL_MS: "49" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_IDLE_CHECK_INTERVAL_MS: "60001" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_DISPLAY_WIDTH: "319" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_DISPLAY_WIDTH: "3841" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_DISPLAY_HEIGHT: "239" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_DISPLAY_HEIGHT: "2161" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_SUPERVISOR_PID: "0" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_SUPERVISOR_PID: "-5" })).toThrow();
    expect(() => parseSandboxConfig({ TAPS_SUPERVISOR_PID: "pid" })).toThrow();
  });
});
