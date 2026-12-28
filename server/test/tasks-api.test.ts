import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createApp, type App } from "../src/app.ts";
import { Router } from "../src/api/router.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { ProviderManager } from "../src/providers/manager.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import {
  claimNextQueuedTask,
  completeTask,
  failTask,
  insertTask,
} from "../src/store/tasks.ts";
import { TaskEvents, type TaskEventFilter, type TaskEventListener } from "../src/tasks/events.ts";
import { TaskRunner } from "../src/tasks/runner.ts";
import { TurnRunner } from "../src/turns/runner.ts";
import {
  MockDriver,
  sendMessageCallFragmented,
  toolCall,
  type MockCall,
} from "./support/mock-driver.ts";

interface ApiHarness {
  readonly db: Database;
  readonly driver: MockDriver;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly bot: Bot;
  readonly other: Bot;
  readonly chat: Chat;
  readonly otherChat: Chat;
}

const running: ApiHarness[] = [];

function harness(
  calls: readonly MockCall[] = [],
  options: { pingIntervalMs?: number; taskConcurrency?: number; maxTaskSteps?: number } = {},
): ApiHarness {
  const db = openDatabase(":memory:");
  const driver = new MockDriver(calls);
  const app = createApp({
    db,
    providers: new ProviderRegistry([driver]),
    pingIntervalMs: options.pingIntervalMs,
    taskConcurrency: options.taskConcurrency,
    maxTaskSteps: options.maxTaskSteps,
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const base = `http://127.0.0.1:${server.port}`;
  const bot = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
  const other = insertBot(db, { name: "B", instructions: "", provider: "mock", model: "m" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
  const otherChat = insertChat(db, { botId: other.id, title: "other chat" });
  const h: ApiHarness = { db, driver, app, server, base, bot, other, chat, otherChat };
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

function sendJson(base: string, method: string, path: string, body: unknown): Promise<Response> {
  return fetch(`${base}${path}`, {
    method,
    headers: { "Content-Type": "application/json" },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

interface SseEvent {
  readonly id: string;
  readonly event: string;
  readonly data: Record<string, unknown>;
}

function parseSse(text: string): SseEvent[] {
  const events: SseEvent[] = [];
  for (const block of text.split("\n\n")) {
    if (block === "" || block.startsWith(":")) continue;
    let id = "";
    let event = "";
    let data = "";
    for (const line of block.split("\n")) {
      if (line.startsWith("id: ")) id = line.slice(4);
      else if (line.startsWith("event: ")) event = line.slice(7);
      else if (line.startsWith("data: ")) data = line.slice(6);
    }
    if (event !== "") events.push({ id, event, data: JSON.parse(data) as Record<string, unknown> });
  }
  return events;
}

class StreamEnded extends Error {}

interface SseBlock {
  readonly comment?: string;
  readonly event?: SseEvent;
}

class SseReader {
  private readonly reader: ReadableStreamDefaultReader<Uint8Array>;
  private readonly decoder = new TextDecoder();
  private buffer = "";

  constructor(response: Response) {
    if (response.body === null) throw new Error("expected a response body");
    this.reader = response.body.getReader() as ReadableStreamDefaultReader<Uint8Array>;
  }

  async nextBlock(): Promise<SseBlock> {
    while (true) {
      const index = this.buffer.indexOf("\n\n");
      if (index >= 0) {
        const raw = this.buffer.slice(0, index);
        this.buffer = this.buffer.slice(index + 2);
        return this.parseBlock(raw);
      }
      const chunk = await this.reader.read();
      if (chunk.done) throw new StreamEnded("stream ended");
      this.buffer += this.decoder.decode(chunk.value, { stream: true });
    }
  }

  async nextEvent(): Promise<SseEvent> {
    while (true) {
      const block = await this.nextBlock();
      if (block.event !== undefined) return block.event;
    }
  }

  async expectEnded(): Promise<void> {
    try {
      const block = await this.nextBlock();
      throw new Error(`expected stream to end, got ${JSON.stringify(block)}`);
    } catch (error) {
      if (!(error instanceof StreamEnded)) throw error;
    }
  }

  async cancel(): Promise<void> {
    await this.reader.cancel();
  }

  private parseBlock(raw: string): SseBlock {
    if (raw.startsWith(":")) return { comment: raw.slice(1).trim() };
    let id = "";
    let event = "";
    let data = "";
    for (const line of raw.split("\n")) {
      if (line.startsWith("id: ")) id = line.slice(4);
      else if (line.startsWith("event: ")) event = line.slice(7);
      else if (line.startsWith("data: ")) data = line.slice(6);
    }
    if (event === "") return {};
    return { event: { id, event, data: JSON.parse(data) as Record<string, unknown> } };
  }
}

function makeGate(): { readonly promise: Promise<void>; readonly open: () => void } {
  let open: () => void = () => {};
  const promise = new Promise<void>((resolve) => {
    open = resolve;
  });
  return { promise, open };
}

describe("tasks HTTP API", () => {
  test("POST /v1/tasks creates a queued task and validates the body", async () => {
    const gate = makeGate();
    const h = harness([{ gate: gate.promise, events: toolCall("finish_task", { result: "done" }) }]);
    const created = await sendJson(h.base, "POST", "/v1/tasks", {
      botId: h.bot.id,
      chatId: h.chat.id,
      title: "  Title  ",
      prompt: "  Prompt  ",
    });
    expect(created.status).toBe(201);
    const task = ((await created.json()) as { task: Record<string, unknown> }).task;
    expect(Object.keys(task).sort()).toEqual([
      "botId",
      "chatId",
      "completedAt",
      "createdAt",
      "error",
      "id",
      "prompt",
      "result",
      "routineId",
      "startedAt",
      "status",
      "summary",
      "title",
      "updatedAt",
    ]);
    expect(task).toMatchObject({
      botId: h.bot.id,
      chatId: h.chat.id,
      title: "Title",
      prompt: "Prompt",
      status: "queued",
      summary: null,
      result: null,
      error: null,
      startedAt: null,
      completedAt: null,
    });

    const noChat = await sendJson(h.base, "POST", "/v1/tasks", {
      botId: h.bot.id,
      chatId: null,
      title: "No chat",
      prompt: "P",
    });
    expect(noChat.status).toBe(201);
    expect(((await noChat.json()) as { task: { chatId: unknown } }).task.chatId).toBeNull();

    const bad: [unknown, number, string, string?][] = [
      [{ title: "t", prompt: "p" }, 400, "invalid_request", "botId"],
      [{ botId: 5, title: "t", prompt: "p" }, 400, "invalid_request", "botId"],
      [{ botId: "missing", title: "t", prompt: "p" }, 404, "not_found"],
      [{ botId: h.bot.id, prompt: "p" }, 400, "invalid_request", "title"],
      [{ botId: h.bot.id, title: "   ", prompt: "p" }, 400, "invalid_request", "title"],
      [{ botId: h.bot.id, title: "t".repeat(201), prompt: "p" }, 400, "invalid_request", "title"],
      [{ botId: h.bot.id, title: "t" }, 400, "invalid_request", "prompt"],
      [{ botId: h.bot.id, title: "t", prompt: "p".repeat(32_001) }, 400, "invalid_request", "prompt"],
      [{ botId: h.bot.id, title: "t", prompt: "p", extra: 1 }, 400, "invalid_request", "extra"],
      [{ botId: h.bot.id, title: "t", prompt: "p", chatId: 5 }, 400, "invalid_request", "chatId"],
      [{ botId: h.bot.id, title: "t", prompt: "p", chatId: "" }, 400, "invalid_request", "chatId"],
      [{ botId: h.bot.id, title: "t", prompt: "p", chatId: "missing" }, 404, "not_found"],
      [{ botId: h.bot.id, title: "t", prompt: "p", chatId: h.otherChat.id }, 400, "invalid_request", "another bot"],
    ];
    for (const [body, status, code, fragment] of bad) {
      const response = await sendJson(h.base, "POST", "/v1/tasks", body);
      expect(response.status, JSON.stringify(body)).toBe(status);
      const error = (await response.json()) as { error: string; message: string };
      expect(error.error, JSON.stringify(body)).toBe(code);
      if (fragment !== undefined) expect(error.message, JSON.stringify(body)).toContain(fragment);
      if (fragment === "another bot") expect(error.message).toBe("The chat belongs to another bot.");
    }
  });

  test("GET /v1/tasks filters, orders newest first and rejects bad filters", async () => {
    const h = harness();
    const a1 = insertTask(h.db, { botId: h.bot.id, chatId: h.chat.id, title: "A1", prompt: "P1" });
    h.db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-01T00:00:00.000Z", a1.id]);
    claimNextQueuedTask(h.db);
    completeTask(h.db, a1.id, { summary: "S1", result: "R1" });
    const a2 = insertTask(h.db, { botId: h.bot.id, chatId: h.chat.id, title: "A2", prompt: "P2" });
    h.db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-02T00:00:00.000Z", a2.id]);
    claimNextQueuedTask(h.db);
    failTask(h.db, a2.id, "provider_timeout", "Timed out.");
    const a4 = insertTask(h.db, { botId: h.bot.id, chatId: h.otherChat.id, title: "A4", prompt: "P4" });
    h.db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-05T00:00:00.000Z", a4.id]);
    claimNextQueuedTask(h.db);
    completeTask(h.db, a4.id, { summary: "S4", result: "R4" });
    const a3 = insertTask(h.db, { botId: h.bot.id, chatId: h.chat.id, title: "A3", prompt: "P3" });
    h.db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-04T00:00:00.000Z", a3.id]);
    const b1 = insertTask(h.db, { botId: h.other.id, chatId: h.otherChat.id, title: "B1", prompt: "PB" });
    h.db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-03T00:00:00.000Z", b1.id]);

    const listIds = async (query: string): Promise<string[]> => {
      const response = await fetch(`${h.base}/v1/tasks${query}`);
      expect(response.status, query).toBe(200);
      const body = (await response.json()) as { tasks: Array<{ id: string; prompt?: unknown; result?: unknown }> };
      for (const item of body.tasks) {
        expect("prompt" in item).toBe(false);
        expect("result" in item).toBe(false);
      }
      return body.tasks.map((task) => task.id);
    };
    expect(await listIds("")).toEqual([a4.id, a3.id, b1.id, a2.id, a1.id]);
    expect(await listIds(`?botId=${h.bot.id}`)).toEqual([a4.id, a3.id, a2.id, a1.id]);
    expect(await listIds(`?chatId=${h.chat.id}`)).toEqual([a3.id, a2.id, a1.id]);
    expect(await listIds("?status=failed")).toEqual([a2.id]);
    expect(await listIds(`?status=completed&botId=${h.bot.id}`)).toEqual([a4.id, a1.id]);
    expect(await listIds("?limit=2")).toEqual([a4.id, a3.id]);
    expect(await listIds("?status=&botId=&chatId=&limit=")).toEqual([a4.id, a3.id, b1.id, a2.id, a1.id]);
    expect(await listIds("?botId=missing")).toEqual([]);
    expect(await listIds("?chatId=missing")).toEqual([]);

    const failed = (await (await fetch(`${h.base}/v1/tasks?status=failed`)).json()) as {
      tasks: Array<{ id: string; error: { code: string; message: string } | null; summary: string | null }>;
    };
    expect(failed.tasks[0]).toMatchObject({
      id: a2.id,
      error: { code: "provider_timeout", message: "Timed out." },
      summary: null,
    });
    const badStatus = await fetch(`${h.base}/v1/tasks?status=bogus`);
    expect(badStatus.status).toBe(400);
    const badStatusBody = (await badStatus.json()) as { error: string; message: string };
    expect(badStatusBody.error).toBe("invalid_request");
    for (const status of ["queued", "running", "waiting_approval", "completed", "failed", "canceled"]) {
      expect(badStatusBody.message).toContain(status);
    }
    for (const query of ["limit=0", "limit=abc", "limit=201"]) {
      const response = await fetch(`${h.base}/v1/tasks?${query}`);
      expect(response.status, query).toBe(400);
      expect(await response.json()).toMatchObject({ error: "invalid_request" });
    }
  });

  test("GET /v1/tasks/:id returns the task and the newest 200 events ascending", async () => {
    const h = harness();
    const task = insertTask(h.db, { botId: h.bot.id, chatId: h.chat.id, title: "Events", prompt: "P" });
    claimNextQueuedTask(h.db);
    for (let i = 1; i <= 205; i++) {
      h.db.run("INSERT INTO task_events (task_id, type, message, created_at) VALUES (?, 'progress', ?, ?)", [
        task.id,
        `step ${i}`,
        "2024-01-01T00:00:00.000Z",
      ]);
    }
    const response = await fetch(`${h.base}/v1/tasks/${task.id}`);
    expect(response.status).toBe(200);
    const body = (await response.json()) as {
      task: { id: string; prompt: string; result: string | null };
      events: Array<{ id: number; type: string; message: string }>;
    };
    expect(body.task).toMatchObject({ id: task.id, prompt: "P", result: null });
    expect(body.events).toHaveLength(200);
    expect(body.events[0]?.message).toBe("step 6");
    expect(body.events[199]?.message).toBe("step 205");
    expect(body.events.map((event) => event.id)).toEqual(body.events.map((event) => event.id).sort((a, b) => a - b));

    expect((await fetch(`${h.base}/v1/tasks/missing`)).status).toBe(404);
  });

  test("cancel and delete follow their status rules and wrong methods return 405", async () => {
    const h = harness();
    const queued = insertTask(h.db, { botId: h.bot.id, chatId: h.chat.id, title: "Cancel me", prompt: "P" });
    const canceled = await fetch(`${h.base}/v1/tasks/${queued.id}/cancel`, { method: "POST" });
    expect(canceled.status).toBe(200);
    const canceledBody = (await canceled.json()) as { task: Record<string, unknown> };
    expect(canceledBody.task).toMatchObject({
      id: queued.id,
      status: "canceled",
      title: "Cancel me",
    });
    expect(canceledBody.task["completedAt"]).not.toBeNull();
    const canceledAgain = await fetch(`${h.base}/v1/tasks/${queued.id}/cancel`, { method: "POST" });
    expect(canceledAgain.status).toBe(409);
    const canceledAgainBody = (await canceledAgain.json()) as { error: string; message: string };
    expect(canceledAgainBody).toEqual({
      error: "task_finished",
      message: "The task has already finished.",
    });

    const removed = await fetch(`${h.base}/v1/tasks/${queued.id}`, { method: "DELETE" });
    expect(removed.status).toBe(204);
    expect(await removed.text()).toBe("");
    expect((await fetch(`${h.base}/v1/tasks/${queued.id}`)).status).toBe(404);
    expect((await fetch(`${h.base}/v1/tasks/${queued.id}`, { method: "DELETE" })).status).toBe(404);
    expect((await fetch(`${h.base}/v1/tasks/${queued.id}/cancel`, { method: "POST" })).status).toBe(404);

    const unfinished = insertTask(h.db, { botId: h.bot.id, chatId: h.chat.id, title: "Active", prompt: "P" });
    const refusedDelete = await fetch(`${h.base}/v1/tasks/${unfinished.id}`, { method: "DELETE" });
    expect(refusedDelete.status).toBe(409);
    expect(await refusedDelete.json()).toEqual({
      error: "task_active",
      message: "The task has not finished. Cancel it first.",
    });
    expect((await fetch(`${h.base}/v1/tasks/${unfinished.id}`)).status).toBe(200);
    expect((await fetch(`${h.base}/v1/tasks/${unfinished.id}/cancel`, { method: "POST" })).status).toBe(200);
    expect((await fetch(`${h.base}/v1/tasks/${unfinished.id}`, { method: "DELETE" })).status).toBe(204);

    const completed = insertTask(h.db, { botId: h.bot.id, chatId: h.chat.id, title: "Done", prompt: "P" });
    claimNextQueuedTask(h.db);
    completeTask(h.db, completed.id, { summary: "S", result: "R" });
    const refusedCancel = await fetch(`${h.base}/v1/tasks/${completed.id}/cancel`, { method: "POST" });
    expect(refusedCancel.status).toBe(409);
    expect(await refusedCancel.json()).toMatchObject({ error: "task_finished" });
    expect((await fetch(`${h.base}/v1/tasks/${completed.id}`, { method: "DELETE" })).status).toBe(204);

    const wrongCollection = await fetch(`${h.base}/v1/tasks`, { method: "DELETE" });
    expect(wrongCollection.status).toBe(405);
    expect(wrongCollection.headers.get("allow")).toBe("GET, POST");
    const wrongEvents = await fetch(`${h.base}/v1/tasks/events`, { method: "POST" });
    expect(wrongEvents.status).toBe(405);
    expect(wrongEvents.headers.get("allow")).toBe("GET");
    const wrongItem = await fetch(`${h.base}/v1/tasks/${completed.id}`, { method: "PATCH" });
    expect(wrongItem.status).toBe(405);
    expect(wrongItem.headers.get("allow")).toBe("GET, DELETE");
    const wrongCancel = await fetch(`${h.base}/v1/tasks/${completed.id}/cancel`);
    expect(wrongCancel.status).toBe(405);
    expect(wrongCancel.headers.get("allow")).toBe("POST");
    const wrongTaskEvents = await fetch(`${h.base}/v1/tasks/${completed.id}/events`, { method: "DELETE" });
    expect(wrongTaskEvents.status).toBe(405);
    expect(wrongTaskEvents.headers.get("allow")).toBe("GET");
    expect((await fetch(`${h.base}/v1/tasks/${completed.id}/other`)).status).toBe(404);
  });

  test("the all-tasks SSE stream sends no first state, filters live events, stays open and pings", async () => {
    const h = harness(
      [{ events: toolCall("finish_task", { result: "done" }) }],
      { pingIntervalMs: 20 },
    );
    insertTask(h.db, { botId: h.other.id, chatId: h.otherChat.id, title: "Old", prompt: "P" });
    const response = await fetch(`${h.base}/v1/tasks/events?botId=${h.bot.id}&chatId=${h.chat.id}`);
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe("text/event-stream; charset=utf-8");
    const reader = new SseReader(response);
    const first = await reader.nextBlock();
    expect(first.comment).toBe("connected");
    const ping = await reader.nextBlock();
    expect(ping.comment).toBe("ping");

    const secondChat = insertChat(h.db, { botId: h.bot.id, title: "second chat" });
    const filteredBot = ((await (
      await sendJson(h.base, "POST", "/v1/tasks", { botId: h.other.id, chatId: h.otherChat.id, title: "B", prompt: "P" })
    ).json()) as { task: { id: string } }).task;
    const filteredChat = ((await (
      await sendJson(h.base, "POST", "/v1/tasks", { botId: h.bot.id, chatId: secondChat.id, title: "C", prompt: "P" })
    ).json()) as { task: { id: string } }).task;
    expect(filteredBot.id).not.toBe(filteredChat.id);

    const included = ((await (
      await sendJson(h.base, "POST", "/v1/tasks", { botId: h.bot.id, chatId: h.chat.id, title: "Included", prompt: "P" })
    ).json()) as { task: { id: string } }).task;
    const types: string[] = [];
    const ids: string[] = [];
    while (true) {
      const event = await reader.nextEvent();
      expect(event.data["type"]).toBe(event.event);
      const task = event.data["task"] as { id: string; summary?: unknown; result?: unknown };
      expect("result" in task).toBe(false);
      if (event.event === "task.progress") {
        expect(event.data["taskId"]).toBe(included.id);
      } else {
        expect(task.id).toBe(included.id);
      }
      types.push(event.event);
      ids.push(event.id);
      if (event.event === "task.completed") break;
    }
    expect(types).toEqual(["task.created", "task.updated", "task.completed"]);
    expect(ids).toEqual(["1", "2", "3"]);

    const second = ((await (
      await sendJson(h.base, "POST", "/v1/tasks", { botId: h.bot.id, chatId: h.chat.id, title: "Second", prompt: "P" })
    ).json()) as { task: { id: string } }).task;
    const next = await reader.nextEvent();
    expect(next.event).toBe("task.created");
    expect((next.data["task"] as { id: string }).id).toBe(second.id);
    await reader.cancel();
  });

  test("the per-task SSE stream sends the current state, live events, pings and closes after the final event", async () => {
    const gate = makeGate();
    const h = harness(
      [
        { gate: gate.promise, events: toolCall("report_progress", { text: "step one" }) },
        { events: toolCall("finish_task", { result: "finished" }) },
      ],
      { pingIntervalMs: 20 },
    );
    const createdResponse = await sendJson(h.base, "POST", "/v1/tasks", {
      botId: h.bot.id,
      chatId: h.chat.id,
      title: "Streamed",
      prompt: "P",
    });
    const created = ((await createdResponse.json()) as { task: { id: string } }).task;
    const response = await fetch(`${h.base}/v1/tasks/${created.id}/events`);
    expect(response.status).toBe(200);
    const reader = new SseReader(response);
    const first = await reader.nextBlock();
    expect(first.comment).toBe("connected");
    const initial = await reader.nextEvent();
    expect(initial.event).toBe("task.updated");
    expect(initial.data).toMatchObject({ type: "task.updated", task: { id: created.id, status: "running" } });
    const ping = await reader.nextBlock();
    expect(ping.comment).toBe("ping");

    gate.open();
    const progress = await reader.nextEvent();
    expect(progress.event).toBe("task.progress");
    expect(progress.data).toMatchObject({
      type: "task.progress",
      taskId: created.id,
      botId: h.bot.id,
      chatId: h.chat.id,
      event: { taskId: created.id, type: "progress", message: "step one" },
    });
    const progressEvent = progress.data["event"] as { id: number };
    expect(typeof progressEvent.id).toBe("number");
    const completed = await reader.nextEvent();
    expect(completed.event).toBe("task.completed");
    const completedTask = completed.data["task"] as Record<string, unknown>;
    expect(completedTask).toMatchObject({ id: created.id, status: "completed", summary: "finished" });
    expect("result" in completedTask).toBe(false);
    await reader.expectEnded();

    // A finished task's stream starts with its final event and closes at once.
    const finishedResponse = await fetch(`${h.base}/v1/tasks/${created.id}/events`);
    expect(finishedResponse.status).toBe(200);
    const finishedText = await finishedResponse.text();
    expect(finishedText.startsWith(": connected\n\n")).toBe(true);
    const finishedEvents = parseSse(finishedText);
    expect(finishedEvents).toHaveLength(1);
    expect(finishedEvents[0]?.event).toBe("task.completed");
    expect(finishedEvents[0]?.data).toMatchObject({
      type: "task.completed",
      task: { id: created.id, status: "completed" },
    });
  });

  test("the per-task SSE stream closes on cancel and unknown tasks get JSON 404", async () => {
    const gate = makeGate();
    const h = harness([{ gate: gate.promise, events: toolCall("finish_task", { result: "late" }) }]);
    const created = ((await (
      await sendJson(h.base, "POST", "/v1/tasks", { botId: h.bot.id, chatId: h.chat.id, title: "Cancel", prompt: "P" })
    ).json()) as { task: { id: string } }).task;
    const response = await fetch(`${h.base}/v1/tasks/${created.id}/events`);
    const reader = new SseReader(response);
    expect((await reader.nextBlock()).comment).toBe("connected");
    const initial = await reader.nextEvent();
    expect(initial.event).toBe("task.updated");
    const canceled = await fetch(`${h.base}/v1/tasks/${created.id}/cancel`, { method: "POST" });
    expect(canceled.status).toBe(200);
    const canceledEvent = await reader.nextEvent();
    expect(canceledEvent.event).toBe("task.canceled");
    expect(canceledEvent.data).toMatchObject({
      type: "task.canceled",
      task: { id: created.id, status: "canceled" },
    });
    await reader.expectEnded();

    const missing = await fetch(`${h.base}/v1/tasks/missing/events`);
    expect(missing.status).toBe(404);
    expect(missing.headers.get("content-type")?.startsWith("application/json")).toBe(true);
    expect(await missing.json()).toMatchObject({ error: "not_found" });
  });

  test("task streams close on shutdown and new tasks are refused", async () => {
    const gate = makeGate();
    const driverEnd = makeGate();
    const h = harness(
      [
        {
          gate: gate.promise,
          ignoreSignal: true,
          events: toolCall("finish_task", { result: "late" }),
          onEnd: () => driverEnd.open(),
        },
      ],
      { taskConcurrency: 1 },
    );
    const allResponse = await fetch(`${h.base}/v1/tasks/events`);
    const allReader = new SseReader(allResponse);
    expect((await allReader.nextBlock()).comment).toBe("connected");
    const first = ((await (
      await sendJson(h.base, "POST", "/v1/tasks", { botId: h.bot.id, chatId: h.chat.id, title: "First", prompt: "P" })
    ).json()) as { task: { id: string } }).task;
    expect((await allReader.nextEvent()).event).toBe("task.created");
    const firstUpdated = await allReader.nextEvent();
    expect(firstUpdated.event).toBe("task.updated");
    expect(firstUpdated.data).toMatchObject({ task: { id: first.id, status: "running" } });

    const second = ((await (
      await sendJson(h.base, "POST", "/v1/tasks", { botId: h.bot.id, chatId: h.chat.id, title: "Second", prompt: "P" })
    ).json()) as { task: { id: string } }).task;
    const secondCreated = await allReader.nextEvent();
    expect(secondCreated.event).toBe("task.created");
    expect(secondCreated.data).toMatchObject({ task: { id: second.id, status: "queued" } });
    const secondStream = await fetch(`${h.base}/v1/tasks/${second.id}/events`);
    const secondReader = new SseReader(secondStream);
    expect((await secondReader.nextBlock()).comment).toBe("connected");
    const secondInitial = await secondReader.nextEvent();
    expect(secondInitial.event).toBe("task.updated");
    expect(secondInitial.data).toMatchObject({ task: { id: second.id, status: "queued" } });

    await h.app.shutdown();
    const failedEvent = await allReader.nextEvent();
    expect(failedEvent.event).toBe("task.failed");
    expect(failedEvent.data).toMatchObject({
      type: "task.failed",
      task: {
        id: first.id,
        status: "failed",
        error: { code: "interrupted", message: "The server stopped while the task was running." },
      },
    });
    await allReader.expectEnded();
    await secondReader.expectEnded();
    const firstAfter = (await (await fetch(`${h.base}/v1/tasks/${first.id}`)).json()) as {
      task: { status: string };
    };
    expect(firstAfter.task.status).toBe("failed");
    const secondAfter = (await (await fetch(`${h.base}/v1/tasks/${second.id}`)).json()) as {
      task: { status: string };
    };
    expect(secondAfter.task.status).toBe("queued");

    const refused = await sendJson(h.base, "POST", "/v1/tasks", {
      botId: h.bot.id,
      title: "Refused",
      prompt: "P",
    });
    expect(refused.status).toBe(503);
    expect(await refused.json()).toMatchObject({ error: "shutting_down" });
    gate.open();
    await driverEnd.promise;
  });

  test("a chat turn stream keeps its exact event bytes and has no task open comment", async () => {
    const h = harness([{ events: sendMessageCallFragmented("hello world", 5) }]);
    const response = await sendJson(h.base, "POST", `/v1/chats/${h.chat.id}/messages`, { text: "hi there" });
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe("text/event-stream; charset=utf-8");
    expect(response.headers.get("cache-control")).toBe("no-store");
    expect(response.headers.get("x-accel-buffering")).toBe("no");
    const text = await response.text();
    expect(text.startsWith(": connected")).toBe(false);
    const events = parseSse(text);
    expect(events.map((event) => event.event)).toEqual([
      "turn.started",
      "message.started",
      "block.started",
      "block.delta",
      "block.delta",
      "block.delta",
      "block.completed",
      "message.completed",
      "turn.completed",
    ]);
    expect(events.map((event) => event.id)).toEqual(["1", "2", "3", "4", "5", "6", "7", "8", "9"]);
    for (const event of events) expect(event.data["type"]).toBe(event.event);
  });
});

class TrackingEvents extends TaskEvents {
  active = 0;
  private readonly waiters: Array<{ target: number; resolve: () => void }> = [];

  override subscribe(filter: TaskEventFilter, listener: TaskEventListener): () => void {
    this.active += 1;
    const base = super.subscribe(filter, listener);
    let called = false;
    return () => {
      if (called) return;
      called = true;
      this.active -= 1;
      base();
      this.notify();
    };
  }

  waitForActive(target: number): Promise<void> {
    if (this.active === target) return Promise.resolve();
    return new Promise((resolve) => {
      this.waiters.push({ target, resolve });
    });
  }

  private notify(): void {
    for (let i = this.waiters.length - 1; i >= 0; i--) {
      const waiter = this.waiters[i];
      if (waiter !== undefined && waiter.target === this.active) {
        this.waiters.splice(i, 1);
        waiter.resolve();
      }
    }
  }
}

describe("task stream lifecycle", () => {
  test("disconnecting and finishing final events unsubscribe from TaskEvents, and per-task streams filter", async () => {
    const db = openDatabase(":memory:");
    const driver = new MockDriver([]);
    const providers = new ProviderRegistry([driver]);
    const events = new TrackingEvents();
    const tasks = new TaskRunner({ db, providers, events });
    const turns = new TurnRunner({ db, providers, tasks });
    const router = new Router({
      db,
      providers,
      providerManager: new ProviderManager({ db, registry: providers }),
      runner: turns,
      tasks,
      taskEvents: events,
    });
    const app: App = {
      fetch: async (request, server) =>
        (await router.handle(request, server)) ?? new Response(null, { status: 204 }),
      shutdown: async () => {
        await Promise.all([turns.shutdown(), tasks.shutdown()]);
      },
      recoverInterruptedTurns: () => turns.recoverInterruptedTurns(),
      recoverTasks: () => tasks.recover(),
    };
    const server = startServer(DEFAULT_CONFIG, 0, app);
    const base = `http://127.0.0.1:${server.port}`;
    const bot = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
    const chat = insertChat(db, { botId: bot.id, title: "chat" });
    try {
      const taskA = insertTask(db, { botId: bot.id, chatId: chat.id, title: "A", prompt: "P" });
      const taskB = insertTask(db, { botId: bot.id, chatId: chat.id, title: "B", prompt: "P" });
      expect(events.active).toBe(0);
      const allResponse = await fetch(`${base}/v1/tasks/events`);
      const allReader = new SseReader(allResponse);
      expect((await allReader.nextBlock()).comment).toBe("connected");
      await events.waitForActive(1);

      const taskResponse = await fetch(`${base}/v1/tasks/${taskA.id}/events`);
      const taskReader = new SseReader(taskResponse);
      expect((await taskReader.nextBlock()).comment).toBe("connected");
      await events.waitForActive(2);
      const initial = await taskReader.nextEvent();
      expect(initial.data).toMatchObject({ type: "task.updated", task: { id: taskA.id, status: "queued" } });

      tasks.cancel(taskB.id);
      tasks.cancel(taskA.id);
      await events.waitForActive(1);
      const final = await taskReader.nextEvent();
      expect(final.event).toBe("task.canceled");
      expect(final.data).toMatchObject({ type: "task.canceled", task: { id: taskA.id } });
      await taskReader.expectEnded();

      await allReader.cancel();
      await events.waitForActive(0);
    } finally {
      await app.shutdown().catch(() => {});
      await server.stop(true);
      db.close();
    }
  });
});
