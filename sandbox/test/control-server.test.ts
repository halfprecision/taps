import { afterEach, describe, expect, test } from "bun:test";
import { ControlServer } from "../controller/control-server.ts";
import { createEgressPolicy } from "../controller/egress-policy.ts";
import { IdleWatchdog, type ShutdownReason } from "../controller/idle-watchdog.ts";

describe("ControlServer", () => {
  let server: ControlServer | null = null;

  afterEach(async () => {
    if (server !== null) {
      await server.stop();
      server = null;
    }
  });

  test("serves health, activity, egress checks, and manual shutdown on loopback", async () => {
    const policy = createEgressPolicy();
    const reasons: ShutdownReason[] = [];
    const watchdog = new IdleWatchdog({
      timeoutMs: 60_000,
      onShutdown: (reason) => {
        reasons.push(reason);
      },
    });
    server = new ControlServer({
      host: "127.0.0.1",
      port: 0,
      watchdog,
      egressPolicy: policy,
    });
    const info = server.start();
    expect(info.host).toBe("127.0.0.1");
    expect(info.port).toBeGreaterThan(0);
    expect(info.url).toBe(`http://127.0.0.1:${info.port}`);

    const healthResponse = await fetch(`${info.url}/health`);
    expect(healthResponse.status).toBe(200);
    const health = (await healthResponse.json()) as {
      ok: boolean;
      uptimeMs: number;
      watchdog: { state: string; timeoutMs: number };
    };
    expect(health.ok).toBe(true);
    expect(health.uptimeMs).toBeGreaterThanOrEqual(0);
    expect(health.watchdog.state).toBe("running");
    expect(health.watchdog.timeoutMs).toBe(60_000);

    const activityResponse = await fetch(`${info.url}/activity`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ source: "user_click" }),
    });
    expect(activityResponse.status).toBe(200);
    const activity = (await activityResponse.json()) as {
      ok: boolean;
      watchdog: { activityCount: number; lastActivitySource: string | null };
    };
    expect(activity.ok).toBe(true);
    expect(activity.watchdog.activityCount).toBe(1);
    expect(activity.watchdog.lastActivitySource).toBe("user_click");

    const defaultActivityResponse = await fetch(`${info.url}/activity`, {
      method: "POST",
    });
    expect(defaultActivityResponse.status).toBe(200);
    const defaultActivity = (await defaultActivityResponse.json()) as {
      watchdog: { activityCount: number; lastActivitySource: string | null };
    };
    expect(defaultActivity.watchdog.activityCount).toBe(2);
    expect(defaultActivity.watchdog.lastActivitySource).toBe("control_api");

    const allowedResponse = await fetch(`${info.url}/egress/check`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ url: "https://example.com/path" }),
    });
    expect(allowedResponse.status).toBe(200);
    const allowed = (await allowedResponse.json()) as {
      ok: boolean;
      decision: { allowed: boolean };
    };
    expect(allowed.ok).toBe(true);
    expect(allowed.decision.allowed).toBe(true);

    const blockedResponse = await fetch(`${info.url}/egress/check`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ url: "http://127.0.0.1/" }),
    });
    expect(blockedResponse.status).toBe(200);
    const blocked = (await blockedResponse.json()) as {
      ok: boolean;
      decision: { allowed: boolean; reason: string };
    };
    expect(blocked.ok).toBe(true);
    expect(blocked.decision.allowed).toBe(false);
    expect(blocked.decision.reason.length).toBeGreaterThan(0);

    const blockedHostResponse = await fetch(`${info.url}/egress/check`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ host: "metadata.google.internal" }),
    });
    const blockedHost = (await blockedHostResponse.json()) as {
      decision: { allowed: boolean };
    };
    expect(blockedHost.decision.allowed).toBe(false);

    const blockedIpResponse = await fetch(`${info.url}/egress/check`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ ip: "10.0.0.1" }),
    });
    const blockedIp = (await blockedIpResponse.json()) as {
      decision: { allowed: boolean };
    };
    expect(blockedIp.decision.allowed).toBe(false);

    const missingResponse = await fetch(`${info.url}/egress/check`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: "{}",
    });
    expect(missingResponse.status).toBe(400);

    const invalidJsonResponse = await fetch(`${info.url}/activity`, {
      method: "POST",
      body: "{not-json",
    });
    expect(invalidJsonResponse.status).toBe(400);

    const notFoundResponse = await fetch(`${info.url}/unknown`);
    expect(notFoundResponse.status).toBe(404);
    const notFound = (await notFoundResponse.json()) as { ok: boolean; error: string };
    expect(notFound).toEqual({ ok: false, error: "not_found" });

    const shutdownResponse = await fetch(`${info.url}/shutdown`, { method: "POST" });
    expect(shutdownResponse.status).toBe(202);
    const shutdownBody = (await shutdownResponse.json()) as {
      ok: boolean;
      shuttingDown: boolean;
    };
    expect(shutdownBody).toEqual({ ok: true, shuttingDown: true });

    for (let attempt = 0; attempt < 100 && watchdog.status().state !== "stopped"; attempt++) {
      await Bun.sleep(5);
    }
    expect(watchdog.status().state).toBe("stopped");
    expect(watchdog.status().shutdownReason).toBe("manual");
    expect(reasons).toEqual(["manual"]);
  });

  test("rejects non-loopback bind hosts", () => {
    const watchdog = new IdleWatchdog({ timeoutMs: 1_000, onShutdown: () => undefined });
    const policy = createEgressPolicy();
    expect(
      () =>
        new ControlServer({
          host: "0.0.0.0",
          port: 0,
          watchdog,
          egressPolicy: policy,
        }),
    ).toThrow(/loopback/);
  });
});
