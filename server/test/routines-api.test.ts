import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createApp, type App } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Routine, RoutineRun } from "../src/domain/routines.ts";
import type { Task, TaskListItem } from "../src/domain/tasks.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertRoutine } from "../src/store/routines.ts";
import { claimNextQueuedTask, completeTask, insertTask } from "../src/store/tasks.ts";
import { MockDriver, textThenFinish } from "./support/mock-driver.ts";

interface ApiHarness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly botId: string;
  readonly otherBotId: string;
}

const running: ApiHarness[] = [];

function harness(): ApiHarness {
  const db = openDatabase(":memory:");
  const app = createApp({
    db,
    providers: new ProviderRegistry([new MockDriver([{ events: textThenFinish("done") }])]),
    taskConcurrency: 0,
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const bot = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
  const other = insertBot(db, { name: "B", instructions: "", provider: "mock", model: "m" });
  const h: ApiHarness = {
    db,
    app,
    server,
    base: `http://127.0.0.1:${server.port}`,
    botId: bot.id,
    otherBotId: other.id,
  };
  running.push(h);
  return h;
}

afterEach(async () => {
  while (running.length > 0) {
    const h = running.pop();
    if (h === undefined) break;
    await h.app.shutdown().catch(() => {});
    await h.server.stop(true);
    h.db.close();
  }
});

async function jsonReq(
  base: string,
  method: string,
  path: string,
  body?: unknown,
): Promise<{ readonly status: number; readonly json: Record<string, unknown>; readonly response: Response }> {
  const response = await fetch(`${base}${path}`, {
    method,
    headers: body === undefined ? {} : { "Content-Type": "application/json" },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  const text = await response.text();
  let json: Record<string, unknown> = {};
  try {
    json = JSON.parse(text) as Record<string, unknown>;
  } catch {
    json = {};
  }
  return { status: response.status, json, response };
}

function routineBody(botId: string, overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    botId,
    title: "Morning check",
    prompt: "Check the news.",
    schedule: { type: "interval", everyMinutes: 60 },
    timeZone: "UTC",
    ...overrides,
  };
}

class SseReader {
  private readonly reader: ReadableStreamDefaultReader<Uint8Array>;
  private readonly decoder = new TextDecoder();
  private buffer = "";

  constructor(response: Response) {
    if (response.body === null) throw new Error("expected a response body");
    this.reader = response.body.getReader() as ReadableStreamDefaultReader<Uint8Array>;
  }

  async nextEvent(): Promise<{ readonly id: string; readonly event: string; readonly data: Record<string, unknown> }> {
    while (true) {
      const index = this.buffer.indexOf("\n\n");
      if (index >= 0) {
        const raw = this.buffer.slice(0, index);
        this.buffer = this.buffer.slice(index + 2);
        if (raw.startsWith(":")) continue;
        let id = "";
        let event = "";
        let data = "";
        for (const line of raw.split("\n")) {
          if (line.startsWith("id: ")) id = line.slice(4);
          else if (line.startsWith("event: ")) event = line.slice(7);
          else if (line.startsWith("data: ")) data = line.slice(6);
        }
        if (event !== "") return { id, event, data: JSON.parse(data) as Record<string, unknown> };
        continue;
      }
      const chunk = await this.reader.read();
      if (chunk.done) throw new Error("stream ended");
      this.buffer += this.decoder.decode(chunk.value, { stream: true });
    }
  }

  async expectEnded(): Promise<void> {
    try {
      await this.nextEvent();
      throw new Error("expected stream to end");
    } catch (error) {
      if (error instanceof Error && error.message === "stream ended") return;
      throw error;
    }
  }

  async cancel(): Promise<void> {
    await this.reader.cancel().catch(() => {});
  }
}

describe("routines HTTP API", () => {
  test("creates, lists and gets routines and validates input", async () => {
    const h = harness();
    const created = await jsonReq(h.base, "POST", "/v1/routines", routineBody(h.botId, { title: "  Morning  ", prompt: "  Check  " }));
    expect(created.status).toBe(201);
    const routine = created.json["routine"] as Routine;
    expect(routine).toMatchObject({
      botId: h.botId,
      title: "Morning",
      prompt: "Check",
      schedule: { type: "interval", everyMinutes: 60 },
      timeZone: "UTC",
      enabled: true,
      lastRun: null,
    });
    expect(routine.nextRunAt).not.toBeNull();
    expect(Date.parse(routine.nextRunAt ?? "")).toBeGreaterThan(Date.now() + 55 * 60_000);
    expect(Object.keys(routine).sort()).toEqual([
      "botId",
      "createdAt",
      "enabled",
      "id",
      "lastRun",
      "nextRunAt",
      "prompt",
      "schedule",
      "timeZone",
      "title",
      "updatedAt",
    ]);

    const cron = await jsonReq(
      h.base,
      "POST",
      "/v1/routines",
      routineBody(h.botId, {
        title: "Cron",
        schedule: { type: "cron", expression: "  0   9  *  *  * " },
        timeZone: "Europe/Oslo",
      }),
    );
    expect(cron.status).toBe(201);
    expect((cron.json["routine"] as Routine).schedule).toEqual({ type: "cron", expression: "0 9 * * *" });

    const disabled = await jsonReq(h.base, "POST", "/v1/routines", routineBody(h.botId, { enabled: false }));
    expect(disabled.status).toBe(201);
    expect(disabled.json["routine"]).toMatchObject({ enabled: false, nextRunAt: null });

    const fetched = await jsonReq(h.base, "GET", `/v1/routines/${routine.id}`);
    expect(fetched.status).toBe(200);
    expect(fetched.json["routine"]).toEqual(routine);
    expect((await jsonReq(h.base, "GET", "/v1/routines/missing")).status).toBe(404);

    const listed = await jsonReq(h.base, "GET", `/v1/routines?botId=${h.botId}`);
    expect(listed.status).toBe(200);
    expect((listed.json["routines"] as Routine[]).map((item) => item.id)).toEqual(
      expect.arrayContaining([routine.id, (cron.json["routine"] as Routine).id, (disabled.json["routine"] as Routine).id]),
    );
    const limited = await jsonReq(h.base, "GET", `/v1/routines?botId=${h.botId}&limit=1`);
    expect((limited.json["routines"] as Routine[]).length).toBe(1);
    expect((await jsonReq(h.base, "GET", `/v1/routines?botId=${h.otherBotId}`)).json["routines"]).toEqual([]);
    expect((await jsonReq(h.base, "GET", "/v1/routines?limit=0")).status).toBe(400);
    expect((await jsonReq(h.base, "GET", "/v1/routines?limit=201")).status).toBe(400);

    const invalidBodies: readonly unknown[] = [
      routineBody(h.botId, { extra: true }),
      routineBody(h.botId, { title: "   " }),
      routineBody(h.botId, { title: "x".repeat(201) }),
      routineBody(h.botId, { prompt: "   " }),
      routineBody(h.botId, { schedule: { type: "interval", everyMinutes: 14 } }),
      routineBody(h.botId, { schedule: { type: "interval", everyMinutes: 15, extra: 1 } }),
      routineBody(h.botId, { schedule: { type: "cron", expression: "0,50 * * * *" } }),
      routineBody(h.botId, { schedule: { type: "cron", expression: "0 0 31 2 *" } }),
      routineBody(h.botId, { schedule: { type: "cron", expression: "0 9 * *" } }),
      routineBody(h.botId, { timeZone: "Not/AZone" }),
      routineBody(h.botId, { timeZone: "+01:00" }),
      routineBody(h.botId, { enabled: "yes" }),
    ];
    for (const body of invalidBodies) {
      const result = await jsonReq(h.base, "POST", "/v1/routines", body);
      expect(result.status, JSON.stringify(body)).toBe(400);
      expect(result.json["error"]).toBe("invalid_request");
    }
    const busy = await jsonReq(
      h.base,
      "POST",
      "/v1/routines",
      routineBody(h.botId, { schedule: { type: "cron", expression: "0,50 * * * *" } }),
    );
    expect(busy.json["message"]).toBe("Schedule cannot run more often than every 15 minutes.");
    expect((await jsonReq(h.base, "POST", "/v1/routines", routineBody("missing-bot"))).status).toBe(404);
    expect((await jsonReq(h.base, "POST", "/v1/routines", routineBody(h.botId, { botId: 5 }))).status).toBe(400);
  });

  test("returns exact Allow headers on wrong methods and 404 for unknown subpaths", async () => {
    const h = harness();
    const created = await jsonReq(h.base, "POST", "/v1/routines", routineBody(h.botId));
    const routine = created.json["routine"] as Routine;

    const cases: readonly { readonly method: string; readonly path: string; readonly allow: string }[] = [
      { method: "PUT", path: "/v1/routines", allow: "GET, POST" },
      { method: "POST", path: `/v1/routines/${routine.id}`, allow: "GET, PATCH, DELETE" },
      { method: "GET", path: `/v1/routines/${routine.id}/run`, allow: "POST" },
      { method: "POST", path: `/v1/routines/${routine.id}/runs`, allow: "GET" },
      { method: "DELETE", path: `/v1/routines/${routine.id}/run`, allow: "POST" },
      { method: "DELETE", path: `/v1/routines/${routine.id}/runs`, allow: "GET" },
    ];
    for (const item of cases) {
      const result = await jsonReq(h.base, item.method, item.path);
      expect(result.status, `${item.method} ${item.path}`).toBe(405);
      expect(result.json["error"]).toBe("method_not_allowed");
      expect(result.response.headers.get("allow"), `${item.method} ${item.path}`).toBe(item.allow);
    }
    expect((await jsonReq(h.base, "GET", `/v1/routines/${routine.id}/unknown`)).status).toBe(404);
  });

  test("rejects creating more than 100 routines for one bot", async () => {
    const h = harness();
    for (let index = 0; index < 100; index += 1) {
      insertRoutine(h.db, {
        botId: h.otherBotId,
        title: `Routine ${index}`,
        prompt: "Prompt",
        schedule: { type: "interval", everyMinutes: 15 },
        timeZone: "UTC",
        enabled: false,
        nextRunAt: null,
      });
    }
    const rejected = await jsonReq(h.base, "POST", "/v1/routines", routineBody(h.otherBotId));
    expect(rejected.status).toBe(409);
    expect(rejected.json["error"]).toBe("too_many_routines");
    expect((await jsonReq(h.base, "POST", "/v1/routines", routineBody(h.botId))).status).toBe(201);
  });

  test("pauses, resumes and edits routines recomputing nextRunAt only when needed", async () => {
    const h = harness();
    const created = await jsonReq(
      h.base,
      "POST",
      "/v1/routines",
      routineBody(h.botId, {
        schedule: { type: "cron", expression: "0 9 * * *" },
        timeZone: "UTC",
      }),
    );
    const original = created.json["routine"] as Routine;

    const renamed = await jsonReq(h.base, "PATCH", `/v1/routines/${original.id}`, { title: "Renamed" });
    expect(renamed.status).toBe(200);
    expect((renamed.json["routine"] as Routine).title).toBe("Renamed");
    expect((renamed.json["routine"] as Routine).nextRunAt).toBe(original.nextRunAt);
    const prompted = await jsonReq(h.base, "PATCH", `/v1/routines/${original.id}`, { prompt: "New prompt" });
    expect((prompted.json["routine"] as Routine).nextRunAt).toBe(original.nextRunAt);
    const sameEnabled = await jsonReq(h.base, "PATCH", `/v1/routines/${original.id}`, { enabled: true });
    expect((sameEnabled.json["routine"] as Routine).nextRunAt).toBe(original.nextRunAt);

    const moved = await jsonReq(h.base, "PATCH", `/v1/routines/${original.id}`, { timeZone: "America/New_York" });
    expect(moved.status).toBe(200);
    expect((moved.json["routine"] as Routine).timeZone).toBe("America/New_York");
    expect((moved.json["routine"] as Routine).nextRunAt).not.toBe(original.nextRunAt);

    const rescheduled = await jsonReq(h.base, "PATCH", `/v1/routines/${original.id}`, {
      schedule: { type: "cron", expression: "30 10 * * *" },
    });
    expect(rescheduled.status).toBe(200);
    expect((rescheduled.json["routine"] as Routine).schedule).toEqual({ type: "cron", expression: "30 10 * * *" });
    expect((rescheduled.json["routine"] as Routine).nextRunAt).not.toBe(
      (moved.json["routine"] as Routine).nextRunAt,
    );

    const paused = await jsonReq(h.base, "PATCH", `/v1/routines/${original.id}`, { enabled: false });
    expect(paused.status).toBe(200);
    expect((paused.json["routine"] as Routine).enabled).toBe(false);
    expect((paused.json["routine"] as Routine).nextRunAt).toBeNull();

    const interval = await jsonReq(
      h.base,
      "POST",
      "/v1/routines",
      routineBody(h.botId, { schedule: { type: "interval", everyMinutes: 15 } }),
    );
    const intervalRoutine = interval.json["routine"] as Routine;
    const disabledInterval = await jsonReq(h.base, "PATCH", `/v1/routines/${intervalRoutine.id}`, { enabled: false });
    expect((disabledInterval.json["routine"] as Routine).nextRunAt).toBeNull();
    await Bun.sleep(5);
    const resumed = await jsonReq(h.base, "PATCH", `/v1/routines/${intervalRoutine.id}`, { enabled: true });
    expect(resumed.status).toBe(200);
    const resumedRoutine = resumed.json["routine"] as Routine;
    expect(resumedRoutine.enabled).toBe(true);
    expect(resumedRoutine.nextRunAt).not.toBeNull();
    expect(Date.parse(resumedRoutine.nextRunAt ?? "")).toBeGreaterThan(Date.parse(intervalRoutine.nextRunAt ?? ""));

    expect((await jsonReq(h.base, "PATCH", `/v1/routines/${original.id}`, {})).status).toBe(400);
    expect((await jsonReq(h.base, "PATCH", `/v1/routines/${original.id}`, { botId: h.botId })).status).toBe(400);
    expect((await jsonReq(h.base, "PATCH", `/v1/routines/${original.id}`, { enabled: 1 })).status).toBe(400);
    expect((await jsonReq(h.base, "PATCH", `/v1/routines/${original.id}`, { schedule: { type: "interval", everyMinutes: 5 } })).status).toBe(400);
    expect((await jsonReq(h.base, "PATCH", "/v1/routines/missing", { title: "Nope" })).status).toBe(404);
  });

  test("runs now, lists runs newest first and preserves history across task and routine deletion", async () => {
    const h = harness();
    const created = await jsonReq(h.base, "POST", "/v1/routines", routineBody(h.botId));
    const routine = created.json["routine"] as Routine;

    const runNow = await jsonReq(h.base, "POST", `/v1/routines/${routine.id}/run`);
    expect(runNow.status).toBe(201);
    const task = runNow.json["task"] as Task;
    expect(task).toMatchObject({
      botId: h.botId,
      chatId: null,
      routineId: routine.id,
      title: routine.title,
      prompt: routine.prompt,
      status: "queued",
    });
    const unchanged = await jsonReq(h.base, "GET", `/v1/routines/${routine.id}`);
    expect((unchanged.json["routine"] as Routine).nextRunAt).toBe(routine.nextRunAt);
    expect((unchanged.json["routine"] as Routine).enabled).toBe(true);

    const taskDetail = await jsonReq(h.base, "GET", `/v1/tasks/${task.id}`);
    expect((taskDetail.json["task"] as Task).routineId).toBe(routine.id);
    const filtered = await jsonReq(h.base, "GET", `/v1/tasks?routineId=${routine.id}`);
    expect((filtered.json["tasks"] as TaskListItem[]).map((item) => item.id)).toEqual([task.id]);
    expect((await jsonReq(h.base, "GET", `/v1/tasks?routineId=missing`)).json["tasks"]).toEqual([]);

    const runsResponse = await jsonReq(h.base, "GET", `/v1/routines/${routine.id}/runs`);
    expect(runsResponse.status).toBe(200);
    const runs = runsResponse.json["runs"] as RoutineRun[];
    expect(runs).toHaveLength(1);
    expect(runs[0]).toMatchObject({
      routineId: routine.id,
      taskId: task.id,
      trigger: "manual",
      status: "queued",
      scheduledFor: null,
      skipReason: null,
      summary: null,
      errorMessage: null,
      completedAt: null,
    });
    expect(runs[0]?.startedAt).toEqual(expect.any(String));

    claimNextQueuedTask(h.db);
    expect((await jsonReq(h.base, "GET", `/v1/routines/${routine.id}/runs`)).json["runs"]).toMatchObject([
      { status: "running" },
    ]);
    completeTask(h.db, task.id, { summary: "Done", result: "Full result" });
    const completedRuns = (await jsonReq(h.base, "GET", `/v1/routines/${routine.id}/runs`)).json["runs"] as RoutineRun[];
    expect(completedRuns[0]).toMatchObject({
      status: "completed",
      summary: "Done",
      errorMessage: null,
      taskId: task.id,
    });
    expect(completedRuns[0]?.completedAt).toEqual(expect.any(String));

    const deletedTask = await jsonReq(h.base, "DELETE", `/v1/tasks/${task.id}`);
    expect(deletedTask.status).toBe(204);
    expect(await deletedTask.response.text()).toBe("");
    expect((await jsonReq(h.base, "GET", `/v1/tasks/${task.id}`)).status).toBe(404);
    const afterDelete = (await jsonReq(h.base, "GET", `/v1/routines/${routine.id}/runs`)).json["runs"] as RoutineRun[];
    expect(afterDelete).toHaveLength(1);
    expect(afterDelete[0]).toMatchObject({ taskId: null, status: "completed", summary: "Done" });

    const created2 = await jsonReq(h.base, "POST", "/v1/routines", routineBody(h.botId));
    const routine2 = created2.json["routine"] as Routine;
    const run2 = await jsonReq(h.base, "POST", `/v1/routines/${routine2.id}/run`);
    const task2 = run2.json["task"] as Task;
    expect(run2.status).toBe(201);
    const deletedRoutine = await jsonReq(h.base, "DELETE", `/v1/routines/${routine2.id}`);
    expect(deletedRoutine.status).toBe(204);
    expect(await deletedRoutine.response.text()).toBe("");
    const keptTask = await jsonReq(h.base, "GET", `/v1/tasks/${task2.id}`);
    expect((keptTask.json["task"] as Task).routineId).toBeNull();
    expect((await jsonReq(h.base, "GET", `/v1/routines/${routine2.id}`)).status).toBe(404);
    expect((await jsonReq(h.base, "GET", `/v1/routines/${routine2.id}/runs`)).status).toBe(404);
    expect((await jsonReq(h.base, "DELETE", `/v1/routines/${routine2.id}`)).status).toBe(404);
    expect((await jsonReq(h.base, "POST", "/v1/routines/missing/run")).status).toBe(404);
    expect((await jsonReq(h.base, "GET", `/v1/routines/${routine.id}/runs?limit=0`)).status).toBe(400);

    expect((await jsonReq(h.base, "POST", "/v1/tasks", { botId: h.botId, title: "Plain", prompt: "P" })).status).toBe(201);
    const plainTasks = (await jsonReq(h.base, "GET", `/v1/tasks?botId=${h.botId}`)).json["tasks"] as TaskListItem[];
    expect(plainTasks.some((item) => item.title === "Plain" && item.routineId === null)).toBe(true);
  });

  test("emits task.deleted on all-task and per-task streams", async () => {
    const h = harness();
    const allResponse = await fetch(`${h.base}/v1/tasks/events?botId=${h.botId}`);
    const allReader = new SseReader(allResponse);
    try {
      const created = await jsonReq(h.base, "POST", "/v1/tasks", {
        botId: h.botId,
        title: "Delete me",
        prompt: "P",
      });
      const task = created.json["task"] as Task;
      const createdEvent = await allReader.nextEvent();
      expect(createdEvent.event).toBe("task.created");
      expect(createdEvent.data).toMatchObject({ type: "task.created", task: { id: task.id, routineId: null } });

      h.db.run("UPDATE tasks SET status = 'completed', completed_at = ?, updated_at = ? WHERE id = ?", [
        new Date().toISOString(),
        new Date().toISOString(),
        task.id,
      ]);
      const deleted = await jsonReq(h.base, "DELETE", `/v1/tasks/${task.id}`);
      expect(deleted.status).toBe(204);
      const deletedEvent = await allReader.nextEvent();
      expect(deletedEvent.event).toBe("task.deleted");
      expect(deletedEvent.data).toEqual({
        type: "task.deleted",
        taskId: task.id,
        botId: h.botId,
        chatId: null,
      });
    } finally {
      await allReader.cancel();
    }

    const bot = insertBot(h.db, { name: "C", instructions: "", provider: "mock", model: "m" });
    const direct = insertTask(h.db, { botId: bot.id, chatId: null, title: "Direct", prompt: "P" });
    const taskResponse = await fetch(`${h.base}/v1/tasks/${direct.id}/events`);
    const taskReader = new SseReader(taskResponse);
    try {
      const initial = await taskReader.nextEvent();
      expect(initial.event).toBe("task.updated");
      expect(initial.data).toMatchObject({ type: "task.updated", task: { id: direct.id, status: "queued" } });
      h.db.run("UPDATE tasks SET status = 'completed', completed_at = ?, updated_at = ? WHERE id = ?", [
        new Date().toISOString(),
        new Date().toISOString(),
        direct.id,
      ]);
      const deleted = await jsonReq(h.base, "DELETE", `/v1/tasks/${direct.id}`);
      expect(deleted.status).toBe(204);
      const finalEvent = await taskReader.nextEvent();
      expect(finalEvent.event).toBe("task.deleted");
      expect(finalEvent.data).toMatchObject({
        type: "task.deleted",
        taskId: direct.id,
        botId: bot.id,
        chatId: null,
      });
      await taskReader.expectEnded();
    } finally {
      await taskReader.cancel();
    }
  });
});
