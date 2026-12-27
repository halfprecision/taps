import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createApp, type App } from "../src/app.ts";
import { ApiError } from "../src/api/errors.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type { ApprovalView } from "../src/domain/approvals.ts";
import type { Routine } from "../src/domain/routines.ts";
import type { Task } from "../src/domain/tasks.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { RoutineScheduler } from "../src/routines/scheduler.ts";
import { startServer } from "../src/server.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertConnector } from "../src/store/connectors.ts";
import {
  getRoutine,
  insertRoutine,
  insertRoutineRun,
  listDueRoutines,
  listRoutineRuns,
  updateRoutine,
} from "../src/store/routines.ts";
import { getTask, listTasks } from "../src/store/tasks.ts";
import { MockDriver, textThenFinish, toolCall, type MockCall } from "./support/mock-driver.ts";
import { startMockMcp, type MockMcp } from "./support/mock-mcp.ts";

const DELETE_FILE = {
  name: "delete_file",
  description: "Delete a file.",
  inputSchema: {
    type: "object",
    properties: { path: { type: "string" } },
    required: ["path"],
  },
};
const READ_FILE = {
  name: "read_file",
  description: "Read a file.",
  annotations: { readOnlyHint: true },
  inputSchema: { type: "object", properties: { path: { type: "string" } } },
};

function setupScheduler(options: { graceMs?: number } = {}) {
  const db = openDatabase(":memory:");
  const bot = insertBot(db, { name: "Bot", instructions: "Be brief.", provider: "mock", model: "m" });
  const created: Task[] = [];
  let now = "2026-01-01T00:00:00.000Z";
  const scheduler = new RoutineScheduler({
    db,
    tasks: {
      notifyCreated(task: Task): void {
        created.push(task);
      },
    },
    now: () => now,
    tickMs: 60_000,
    ...(options.graceMs === undefined ? {} : { graceMs: options.graceMs }),
  });
  return {
    db,
    bot,
    created,
    scheduler,
    setNow(value: string): void {
      now = value;
    },
  };
}

function addRoutine(
  db: Database,
  botId: string,
  input: {
    readonly title?: string;
    readonly everyMinutes?: number;
    readonly enabled?: boolean;
    readonly nextRunAt?: string | null;
  } = {},
): Routine {
  return insertRoutine(db, {
    botId,
    title: input.title ?? "Check",
    prompt: "Do it.",
    schedule: { type: "interval", everyMinutes: input.everyMinutes ?? 15 },
    timeZone: "UTC",
    enabled: input.enabled ?? true,
    nextRunAt: input.nextRunAt === undefined ? null : input.nextRunAt,
  });
}

describe("routine scheduler", () => {
  test("a due routine creates one task and run, advances nextRunAt and never duplicates a slot", () => {
    const h = setupScheduler();
    try {
      const routine = addRoutine(h.db, h.bot.id, { nextRunAt: "2026-01-01T00:00:00.000Z" });
      h.scheduler.tick();
      expect(h.created).toHaveLength(1);
      const task = h.created[0];
      if (task === undefined) throw new Error("missing task");
      expect(task).toMatchObject({
        botId: h.bot.id,
        chatId: null,
        routineId: routine.id,
        title: "Check",
        prompt: "Do it.",
        status: "queued",
      });
      expect(getRoutine(h.db, routine.id)?.nextRunAt).toBe("2026-01-01T00:15:00.000Z");
      const runs = listRoutineRuns(h.db, routine.id, 10);
      expect(runs).toHaveLength(1);
      expect(runs[0]).toMatchObject({
        routineId: routine.id,
        taskId: task.id,
        trigger: "scheduled",
        status: "queued",
        scheduledFor: "2026-01-01T00:00:00.000Z",
        skipReason: null,
        startedAt: "2026-01-01T00:00:00.000Z",
        completedAt: null,
      });
      expect(getRoutine(h.db, routine.id)?.lastRun).toEqual(runs[0]);

      h.scheduler.tick();
      expect(h.created).toHaveLength(1);
      expect(listRoutineRuns(h.db, routine.id, 10)).toHaveLength(1);
      expect(getRoutine(h.db, routine.id)?.nextRunAt).toBe("2026-01-01T00:15:00.000Z");

      updateRoutine(h.db, routine.id, { nextRunAt: "2026-01-01T00:00:00.000Z" });
      expect(listDueRoutines(h.db, "2026-01-01T00:00:00.000Z")).toHaveLength(1);
      h.scheduler.tick();
      expect(h.created).toHaveLength(1);
      expect(listRoutineRuns(h.db, routine.id, 10)).toHaveLength(1);
      expect(getRoutine(h.db, routine.id)?.nextRunAt).toBe("2026-01-01T00:15:00.000Z");
      expect(insertRoutineRun(h.db, {
        routineId: routine.id,
        trigger: "scheduled",
        status: "skipped",
        scheduledFor: "2026-01-01T00:00:00.000Z",
        skipReason: "still_running",
        startedAt: "2026-01-01T00:00:00.000Z",
        completedAt: "2026-01-01T00:00:00.000Z",
      })).toBeNull();
    } finally {
      h.db.close();
    }
  });

  test("skips a slot with still_running while a previous task is active", () => {
    const h = setupScheduler();
    try {
      const routine = addRoutine(h.db, h.bot.id, { nextRunAt: "2026-01-01T00:00:00.000Z" });
      h.scheduler.tick();
      expect(h.created).toHaveLength(1);
      h.setNow("2026-01-01T00:15:00.000Z");
      h.scheduler.tick();
      expect(h.created).toHaveLength(1);
      expect(getRoutine(h.db, routine.id)?.nextRunAt).toBe("2026-01-01T00:30:00.000Z");
      const runs = listRoutineRuns(h.db, routine.id, 10);
      expect(runs).toHaveLength(2);
      expect(runs[0]).toMatchObject({
        trigger: "scheduled",
        status: "skipped",
        scheduledFor: "2026-01-01T00:15:00.000Z",
        skipReason: "still_running",
        taskId: null,
        startedAt: "2026-01-01T00:15:00.000Z",
        completedAt: "2026-01-01T00:15:00.000Z",
      });
      expect(runs[1]?.status).toBe("queued");
    } finally {
      h.db.close();
    }
  });

  test("records one server_offline skip on startup and past the grace window without catch-up", () => {
    const startup = setupScheduler();
    try {
      startup.setNow("2026-01-01T12:00:00.000Z");
      const routine = addRoutine(startup.db, startup.bot.id, { nextRunAt: "2026-01-01T10:00:00.000Z" });
      startup.scheduler.start();
      expect(startup.created).toEqual([]);
      const runs = listRoutineRuns(startup.db, routine.id, 10);
      expect(runs).toHaveLength(1);
      expect(runs[0]).toMatchObject({
        trigger: "scheduled",
        status: "skipped",
        scheduledFor: "2026-01-01T10:00:00.000Z",
        skipReason: "server_offline",
        taskId: null,
        startedAt: "2026-01-01T10:00:00.000Z",
        completedAt: "2026-01-01T12:00:00.000Z",
      });
      expect(getRoutine(startup.db, routine.id)?.nextRunAt).toBe("2026-01-01T12:15:00.000Z");
      startup.scheduler.stop();
    } finally {
      startup.db.close();
    }

    const late = setupScheduler();
    try {
      late.setNow("2026-01-01T12:00:00.000Z");
      const routine = addRoutine(late.db, late.bot.id, { nextRunAt: "2026-01-01T11:50:00.000Z" });
      late.scheduler.tick();
      expect(late.created).toEqual([]);
      const runs = listRoutineRuns(late.db, routine.id, 10);
      expect(runs).toHaveLength(1);
      expect(runs[0]).toMatchObject({
        status: "skipped",
        skipReason: "server_offline",
        scheduledFor: "2026-01-01T11:50:00.000Z",
        startedAt: "2026-01-01T11:50:00.000Z",
        completedAt: "2026-01-01T12:00:00.000Z",
      });
      expect(getRoutine(late.db, routine.id)?.nextRunAt).toBe("2026-01-01T12:05:00.000Z");
    } finally {
      late.db.close();
    }

    const edge = setupScheduler();
    try {
      edge.setNow("2026-01-01T12:00:00.000Z");
      const routine = addRoutine(edge.db, edge.bot.id, { nextRunAt: "2026-01-01T11:55:00.000Z" });
      edge.scheduler.tick();
      expect(edge.created).toHaveLength(1);
      expect(listRoutineRuns(edge.db, routine.id, 10)[0]).toMatchObject({
        status: "queued",
        scheduledFor: "2026-01-01T11:55:00.000Z",
      });
    } finally {
      edge.db.close();
    }
  });

  test("runNow starts a manual run without changing the schedule and refuses after stop", () => {
    const h = setupScheduler();
    try {
      const routine = addRoutine(h.db, h.bot.id, { enabled: false, nextRunAt: null });
      const first = h.scheduler.runNow(routine.id);
      expect(first).toMatchObject({ routineId: routine.id, status: "queued", chatId: null });
      expect(h.created).toHaveLength(1);
      const second = h.scheduler.runNow(routine.id);
      expect(second).not.toBeNull();
      expect(h.created).toHaveLength(2);
      const runs = listRoutineRuns(h.db, routine.id, 10);
      expect(runs).toHaveLength(2);
      expect(runs[0]).toMatchObject({ trigger: "manual", status: "queued", scheduledFor: null });
      expect(runs[1]).toMatchObject({ trigger: "manual", status: "queued", scheduledFor: null });
      const after = getRoutine(h.db, routine.id);
      expect(after?.enabled).toBe(false);
      expect(after?.nextRunAt).toBeNull();
      expect(h.scheduler.runNow("missing")).toBeNull();

      h.scheduler.stop();
      let error: unknown;
      try {
        h.scheduler.runNow(routine.id);
      } catch (caught) {
        error = caught;
      }
      expect(error).toBeInstanceOf(ApiError);
      if (error instanceof ApiError) {
        expect(error.status).toBe(503);
        expect(error.code).toBe("shutting_down");
        expect(error.message).toBe("The server is shutting down.");
      }
    } finally {
      h.db.close();
    }
  });
});

interface ApprovalHarness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly botId: string;
  readonly now: string;
  readonly mock: MockMcp;
  readonly driver: MockDriver;
}

const cleanup: Array<() => Promise<void>> = [];

afterEach(async () => {
  while (cleanup.length > 0) {
    const run = cleanup.pop();
    if (run !== undefined) await run().catch(() => {});
  }
});

async function waitFor(predicate: () => boolean, timeoutMs = 4000, label = "condition"): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await Bun.sleep(10);
  }
  throw new Error(`timed out waiting for ${label}`);
}

async function jsonReq(
  base: string,
  method: string,
  path: string,
  body?: unknown,
): Promise<{ readonly status: number; readonly json: Record<string, unknown> }> {
  const response = await fetch(`${base}${path}`, {
    method,
    headers: body === undefined ? {} : { "Content-Type": "application/json" },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  let json: Record<string, unknown> = {};
  try {
    json = (await response.json()) as Record<string, unknown>;
  } catch {
    json = {};
  }
  return { status: response.status, json };
}

function connectorCalls(mock: MockMcp): Array<{ name?: string; arguments?: Record<string, unknown> }> {
  return mock.requests
    .filter((request) => request.rpcMethod === "tools/call")
    .map((request) => {
      const body = request.body as { params?: { name?: string; arguments?: Record<string, unknown> } };
      return body.params ?? {};
    });
}

function startApprovalHarness(calls: readonly MockCall[]): ApprovalHarness {
  const mock = startMockMcp({ tools: [DELETE_FILE, READ_FILE] });
  const db = openDatabase(":memory:");
  const bot = insertBot(db, { name: "Bot", instructions: "Be brief.", provider: "mock", model: "m" });
  insertConnector(db, {
    id: "mock",
    name: "Mock",
    transport: "streamable-http",
    url: mock.url,
    headers: {},
  });
  const driver = new MockDriver(calls);
  const now = "2026-01-01T00:00:00.000Z";
  const app = createApp({
    db,
    providers: new ProviderRegistry([driver]),
    routines: { now: () => now, tickMs: 10 },
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  cleanup.push(async () => {
    await app.shutdown().catch(() => {});
    await server.stop(true);
    try {
      db.close();
    } catch {
      // Already closed.
    }
    await mock.stop();
  });
  return { db, app, server, base: `http://127.0.0.1:${server.port}`, botId: bot.id, now, mock, driver };
}

describe("routine approvals integration", () => {
  test("a read-only tool runs directly on a scheduled run", async () => {
    const h = startApprovalHarness([
      { events: toolCall("mcp__mock__read_file", { path: "/notes" }) },
      { events: textThenFinish("Read done.") },
    ]);
    h.app.recoverTasks();
    const routine = addRoutine(h.db, h.botId, { title: "Read routine", nextRunAt: h.now });

    await waitFor(() => {
      const runs = listRoutineRuns(h.db, routine.id, 10);
      return runs[0]?.status === "completed";
    }, 4000, "read-only routine completion");
    const tasks = listTasks(h.db, { routineId: routine.id, limit: 10 });
    expect(tasks).toHaveLength(1);
    expect(tasks[0]).toMatchObject({
      routineId: routine.id,
      status: "completed",
      summary: "Read done.",
    });
    const runs = listRoutineRuns(h.db, routine.id, 10);
    expect(runs).toHaveLength(1);
    expect(runs[0]).toMatchObject({
      trigger: "scheduled",
      status: "completed",
      summary: "Read done.",
      errorMessage: null,
      taskId: tasks[0]?.id,
    });
    expect(runs[0]?.completedAt).toEqual(expect.any(String));
    expect(connectorCalls(h.mock)).toEqual([{ name: "read_file", arguments: { path: "/notes" } }]);
    const pending = await jsonReq(h.base, "GET", `/v1/approvals?status=pending&botId=${h.botId}`);
    expect(pending.json["approvals"]).toEqual([]);
    expect(getRoutine(h.db, routine.id)?.nextRunAt).toBe("2026-01-01T00:15:00.000Z");
  });

  test("a mutating tool pauses scheduled and run-now runs in waiting_approval until approved", async () => {
    const h = startApprovalHarness([
      { events: toolCall("mcp__mock__delete_file", { path: "/scheduled" }) },
      { events: textThenFinish("Scheduled done.") },
      { events: toolCall("mcp__mock__delete_file", { path: "/manual" }) },
      { events: textThenFinish("Manual done.") },
    ]);
    h.app.recoverTasks();
    const routine = addRoutine(h.db, h.botId, { title: "Delete routine", nextRunAt: h.now });

    await waitFor(
      () => listTasks(h.db, { routineId: routine.id, limit: 10 })[0]?.status === "waiting_approval",
      4000,
      "scheduled task waiting",
    );
    const scheduledTask = listTasks(h.db, { routineId: routine.id, limit: 10 })[0];
    if (scheduledTask === undefined) throw new Error("missing scheduled task");
    expect(listRoutineRuns(h.db, routine.id, 10)[0]).toMatchObject({
      trigger: "scheduled",
      status: "waiting_approval",
      taskId: scheduledTask.id,
    });
    expect(connectorCalls(h.mock)).toEqual([]);
    const pendingScheduled = await jsonReq(h.base, "GET", `/v1/approvals?status=pending&taskId=${scheduledTask.id}`);
    expect(pendingScheduled.status).toBe(200);
    const scheduledApprovals = pendingScheduled.json["approvals"] as ApprovalView[];
    expect(scheduledApprovals).toHaveLength(1);
    const scheduledApproval = scheduledApprovals[0];
    if (scheduledApproval === undefined) throw new Error("missing scheduled approval");
    expect(scheduledApproval).toMatchObject({
      taskId: scheduledTask.id,
      status: "pending",
      toolName: "delete_file",
    });
    const answeredScheduled = await jsonReq(h.base, "POST", `/v1/approvals/${scheduledApproval.id}/answer`, {
      decision: "approve",
    });
    expect(answeredScheduled.status).toBe(200);
    await waitFor(() => getTask(h.db, scheduledTask.id)?.status === "completed", 4000, "scheduled completion");
    expect(getTask(h.db, scheduledTask.id)?.result).toBe("Scheduled done.");
    expect(listRoutineRuns(h.db, routine.id, 10)[0]).toMatchObject({
      trigger: "scheduled",
      status: "completed",
      summary: "Scheduled done.",
      errorMessage: null,
      taskId: scheduledTask.id,
    });
    expect(connectorCalls(h.mock)).toEqual([{ name: "delete_file", arguments: { path: "/scheduled" } }]);

    const runNow = await jsonReq(h.base, "POST", `/v1/routines/${routine.id}/run`);
    expect(runNow.status).toBe(201);
    const manualTask = runNow.json["task"] as Task;
    expect(manualTask.routineId).toBe(routine.id);
    await waitFor(() => getTask(h.db, manualTask.id)?.status === "waiting_approval", 4000, "manual task waiting");
    const runsWhileWaiting = listRoutineRuns(h.db, routine.id, 10);
    expect(runsWhileWaiting[0]).toMatchObject({
      trigger: "manual",
      status: "waiting_approval",
      scheduledFor: null,
      taskId: manualTask.id,
    });
    const pendingManual = await jsonReq(h.base, "GET", `/v1/approvals?status=pending&taskId=${manualTask.id}`);
    const manualApprovals = pendingManual.json["approvals"] as ApprovalView[];
    expect(manualApprovals).toHaveLength(1);
    const manualApproval = manualApprovals[0];
    if (manualApproval === undefined) throw new Error("missing manual approval");
    expect(manualApproval).toMatchObject({
      taskId: manualTask.id,
      status: "pending",
      toolName: "delete_file",
    });
    expect((await jsonReq(h.base, "POST", `/v1/approvals/${manualApproval.id}/answer`, { decision: "approve" })).status).toBe(200);
    await waitFor(() => getTask(h.db, manualTask.id)?.status === "completed", 4000, "manual completion");
    expect(getTask(h.db, manualTask.id)?.result).toBe("Manual done.");
    expect(listRoutineRuns(h.db, routine.id, 10)[0]).toMatchObject({
      trigger: "manual",
      status: "completed",
      summary: "Manual done.",
      errorMessage: null,
      taskId: manualTask.id,
    });
    expect(connectorCalls(h.mock)).toEqual([
      { name: "delete_file", arguments: { path: "/scheduled" } },
      { name: "delete_file", arguments: { path: "/manual" } },
    ]);
    const after = getRoutine(h.db, routine.id);
    expect(after?.enabled).toBe(true);
    expect(after?.nextRunAt).toBe("2026-01-01T00:15:00.000Z");
  });
});
