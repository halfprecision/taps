import { describe, expect, spyOn, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { openDatabase } from "../src/db/database.ts";
import { cutTaskText } from "../src/domain/tasks.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { getMessage, listMessagePage } from "../src/store/messages.ts";
import {
  addTaskProgress,
  cancelTask,
  claimNextQueuedTask,
  completeTask,
  countUnfinishedTasks,
  failTask,
  getTask,
  insertTask,
  listTasks,
} from "../src/store/tasks.ts";
import { TaskEvents, type TaskStreamEvent } from "../src/tasks/events.ts";
import { TaskRunner } from "../src/tasks/runner.ts";
import type { TurnEvent } from "../src/turns/events.ts";
import { TurnRunner } from "../src/turns/runner.ts";
import {
  isTaskTool,
  MAX_UNFINISHED_TASKS,
  runTaskTool,
  TASK_TOOLS,
  type TaskToolResult,
} from "../src/turns/task-tools.ts";
import { MockDriver, sendMessageCall, toolCall, type MockCall } from "./support/mock-driver.ts";

interface ToolHarness {
  readonly db: Database;
  readonly driver: MockDriver;
  readonly events: TaskEvents;
  readonly runner: TaskRunner;
  readonly botA: Bot;
  readonly botB: Bot;
  readonly chatA: Chat;
  readonly chatB: Chat;
}

function toolHarness(calls: readonly MockCall[] = []): ToolHarness {
  const db = openDatabase(":memory:");
  const driver = new MockDriver(calls);
  const events = new TaskEvents();
  const runner = new TaskRunner({ db, providers: new ProviderRegistry([driver]), events });
  const botA = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
  const botB = insertBot(db, { name: "B", instructions: "", provider: "mock", model: "m" });
  const chatA = insertChat(db, { botId: botA.id, title: "a" });
  const chatB = insertChat(db, { botId: botB.id, title: "b" });
  return { db, driver, events, runner, botA, botB, chatA, chatB };
}

function scope(harness: ToolHarness, bot: Bot, chat: Chat): { botId: string; chatId: string } {
  return { botId: bot.id, chatId: chat.id };
}

function run(
  h: ToolHarness,
  who: { botId: string; chatId: string },
  name: string,
  args: unknown,
): TaskToolResult {
  const raw = typeof args === "string" ? args : JSON.stringify(args);
  return runTaskTool(h.db, h.runner, who, name, raw);
}

function expectFailure(result: TaskToolResult, fragment?: string): void {
  expect(result.ok).toBe(false);
  expect(result.output.startsWith("error: ")).toBe(true);
  if (fragment !== undefined) expect(result.output).toContain(fragment);
}

function makeGate(): { readonly promise: Promise<void>; readonly open: () => void } {
  let open: () => void = () => {};
  const promise = new Promise<void>((resolve) => {
    open = resolve;
  });
  return { promise, open };
}

function track(
  events: TaskEvents,
): {
  readonly stream: TaskStreamEvent[];
  waitFor(predicate: (events: readonly TaskStreamEvent[]) => boolean): Promise<void>;
} {
  const stream: TaskStreamEvent[] = [];
  const waiters: Array<{ predicate: (events: readonly TaskStreamEvent[]) => boolean; resolve: () => void }> = [];
  events.subscribe(
    {},
    {
      onEvent: (event) => {
        stream.push(event);
        for (let i = waiters.length - 1; i >= 0; i--) {
          const waiter = waiters[i];
          if (waiter !== undefined && waiter.predicate(stream)) {
            waiters.splice(i, 1);
            waiter.resolve();
          }
        }
      },
      onClose: () => {},
    },
  );
  return {
    stream,
    waitFor(predicate) {
      if (predicate(stream)) return Promise.resolve();
      return new Promise((resolve) => {
        waiters.push({ predicate, resolve });
      });
    },
  };
}

describe("task tool definitions", () => {
  test("expose four flat schemas in the documented order with descriptions on every field", () => {
    expect(TASK_TOOLS.map((tool) => tool.name)).toEqual([
      "create_task",
      "list_tasks",
      "get_task",
      "cancel_task",
    ]);
    for (const name of ["create_task", "list_tasks", "get_task", "cancel_task"]) {
      expect(isTaskTool(name)).toBe(true);
    }
    expect(isTaskTool("send_message")).toBe(false);
    expect(isTaskTool("recall_memory")).toBe(false);
    expect(isTaskTool("other")).toBe(false);
    for (const tool of TASK_TOOLS) {
      const schema = tool.parameters;
      expect(schema["type"]).toBe("object");
      expect(schema["additionalProperties"]).toBe(false);
      expect("oneOf" in schema).toBe(false);
      const properties = schema["properties"] as Record<string, Record<string, unknown>>;
      expect(Object.keys(properties).length).toBeGreaterThan(0);
      for (const property of Object.values(properties)) {
        expect(typeof property["description"]).toBe("string");
        expect((property["description"] as string).length).toBeGreaterThan(0);
        expect("oneOf" in property).toBe(false);
      }
      expect(tool.description.length).toBeGreaterThan(0);
    }
    const create = TASK_TOOLS[0]?.description ?? "";
    expect(create).toContain("background on its own");
    expect(create).toContain("only the prompt and memory");
    expect(create).toContain("not the chat");
    expect(create).toContain("prompt must be complete");
    expect(create).toContain("does not come back into the chat by itself");
    expect(create).toContain("get_task");
    expect(create).toContain("longer work");
    expect(create).toContain("answer now");
  });
});

describe("runTaskTool argument validation", () => {
  test("every invalid shape is rejected as invalid and writes nothing", () => {
    const h = toolHarness();
    const whoA = scope(h, h.botA, h.chatA);
    const invalid: [string, unknown, string?][] = [
      ["create_task", "{not json"],
      ["create_task", "[]"],
      ["create_task", "null"],
      ["create_task", "true"],
      ["create_task", {}, "title"],
      ["create_task", { title: 5, prompt: "p" }, "title"],
      ["create_task", { title: "   ", prompt: "p" }, "title"],
      ["create_task", { title: "t".repeat(201), prompt: "p" }, "title"],
      ["create_task", { title: "t" }, "prompt"],
      ["create_task", { title: "t", prompt: 5 }, "prompt"],
      ["create_task", { title: "t", prompt: "   " }, "prompt"],
      ["create_task", { title: "t", prompt: "p".repeat(32_001) }, "prompt"],
      ["create_task", { title: "t", prompt: "p", extra: 1 }, "extra"],
      ["list_tasks", "{bad"],
      ["list_tasks", "[]"],
      ["list_tasks", "null"],
      ["list_tasks", { extra: 1 }, "extra"],
      ["list_tasks", { status: "bogus" }, "status"],
      ["list_tasks", { status: 5 }, "status"],
      ["list_tasks", { status: null }, "status"],
      ["list_tasks", { limit: "2" }, "limit"],
      ["list_tasks", { limit: 2.5 }, "limit"],
      ["list_tasks", { limit: 0 }, "limit"],
      ["list_tasks", { limit: 21 }, "limit"],
      ["list_tasks", { limit: null }, "limit"],
      ["get_task", "{bad"],
      ["get_task", "[]"],
      ["get_task", "false"],
      ["get_task", {}, "id"],
      ["get_task", { id: 5 }, "id"],
      ["get_task", { id: "  " }, "id"],
      ["get_task", { id: "x", extra: 1 }, "extra"],
      ["cancel_task", "{bad"],
      ["cancel_task", "[]"],
      ["cancel_task", {}, "id"],
      ["cancel_task", { id: 5 }, "id"],
      ["cancel_task", { id: "" }, "id"],
      ["cancel_task", { id: "x", extra: 1 }, "extra"],
      ["other_tool", {}],
    ];
    for (const [name, args, fragment] of invalid) {
      const result = run(h, whoA, name, args);
      expect(result.valid, `${name} ${JSON.stringify(args)}`).toBe(false);
      expectFailure(result, fragment);
    }
    expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM tasks").get()?.n).toBe(0);
    h.db.close();
  });
});

describe("task tools", () => {
  test("create_task creates a queued task for the calling bot and chat", async () => {
    const h = toolHarness([{ events: toolCall("finish_task", { result: "done" }) }]);
    const whoA = scope(h, h.botA, h.chatA);
    const result = run(h, whoA, "create_task", { title: "  Background  ", prompt: "  Do it  " });
    expect(result).toMatchObject({ valid: true, ok: true });
    const parsed = JSON.parse(result.output) as {
      created: { id: string; title: string; status: string };
    };
    expect(Object.keys(parsed.created).sort()).toEqual(["id", "status", "title"]);
    expect(parsed.created.title).toBe("Background");
    expect(parsed.created.status).toBe("queued");
    const task = getTask(h.db, parsed.created.id);
    expect(task).toMatchObject({
      botId: h.botA.id,
      chatId: h.chatA.id,
      title: "Background",
      prompt: "Do it",
      status: "queued",
    });
    await h.runner.shutdown();
    h.db.close();
  });

  test("list_tasks filters by bot and status, orders newest first and includes thisChat", async () => {
    const h = toolHarness();
    const a1 = insertTask(h.db, { botId: h.botA.id, chatId: h.chatA.id, title: "A1", prompt: "P1" });
    h.db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-01T00:00:00.000Z", a1.id]);
    claimNextQueuedTask(h.db);
    completeTask(h.db, a1.id, { summary: "S1", result: "R1" });
    const a2 = insertTask(h.db, { botId: h.botA.id, chatId: h.chatA.id, title: "A2", prompt: "P2" });
    h.db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-02T00:00:00.000Z", a2.id]);
    claimNextQueuedTask(h.db);
    failTask(h.db, a2.id, "provider_timeout", "Timed out.");
    const a4 = insertTask(h.db, { botId: h.botA.id, chatId: h.chatB.id, title: "A4", prompt: "P4" });
    h.db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-05T00:00:00.000Z", a4.id]);
    claimNextQueuedTask(h.db);
    completeTask(h.db, a4.id, { summary: "S4", result: "R4" });
    const a3 = insertTask(h.db, { botId: h.botA.id, chatId: h.chatA.id, title: "A3", prompt: "P3" });
    h.db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-04T00:00:00.000Z", a3.id]);
    const b1 = insertTask(h.db, { botId: h.botB.id, chatId: h.chatB.id, title: "B1", prompt: "PB" });
    h.db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-03T00:00:00.000Z", b1.id]);

    const whoA = scope(h, h.botA, h.chatA);
    const listed = run(h, whoA, "list_tasks", {});
    expect(listed).toMatchObject({ valid: true, ok: true });
    const parsed = JSON.parse(listed.output) as {
      tasks: Array<{
        id: string;
        title: string;
        status: string;
        summary: string | null;
        error: { code: string; message: string } | null;
        createdAt: string;
        completedAt: string | null;
        thisChat: boolean;
      }>;
    };
    expect(parsed.tasks.map((task) => task.id)).toEqual([a4.id, a3.id, a2.id, a1.id]);
    for (const item of parsed.tasks) {
      expect(Object.keys(item).sort()).toEqual([
        "completedAt",
        "createdAt",
        "error",
        "id",
        "status",
        "summary",
        "thisChat",
        "title",
      ]);
    }
    expect(parsed.tasks[0]).toMatchObject({
      id: a4.id,
      title: "A4",
      status: "completed",
      summary: "S4",
      error: null,
      thisChat: false,
    });
    expect(parsed.tasks[0]?.completedAt).not.toBeNull();
    expect(parsed.tasks[1]).toMatchObject({
      id: a3.id,
      status: "queued",
      summary: null,
      error: null,
      thisChat: true,
      completedAt: null,
    });
    expect(parsed.tasks[2]).toMatchObject({
      id: a2.id,
      status: "failed",
      error: { code: "provider_timeout", message: "Timed out." },
      thisChat: true,
    });
    expect(parsed.tasks[3]).toMatchObject({ id: a1.id, status: "completed", summary: "S1", error: null });

    const failed = JSON.parse(run(h, whoA, "list_tasks", { status: "failed" }).output) as { tasks: { id: string }[] };
    expect(failed.tasks.map((task) => task.id)).toEqual([a2.id]);
    const completed = JSON.parse(run(h, whoA, "list_tasks", { status: "completed" }).output) as {
      tasks: { id: string }[];
    };
    expect(completed.tasks.map((task) => task.id)).toEqual([a4.id, a1.id]);
    const limited = JSON.parse(run(h, whoA, "list_tasks", { limit: 1 }).output) as { tasks: { id: string }[] };
    expect(limited.tasks.map((task) => task.id)).toEqual([a4.id]);
    const other = JSON.parse(run(h, scope(h, h.botB, h.chatB), "list_tasks", {}).output) as {
      tasks: { id: string }[];
    };
    expect(other.tasks.map((task) => task.id)).toEqual([b1.id]);
    h.db.close();
  });

  test("get_task returns cuts, recent progress and hides other bots' tasks", async () => {
    const h = toolHarness();
    const prompt = "p".repeat(2500);
    const task = insertTask(h.db, { botId: h.botA.id, chatId: h.chatA.id, title: "Long", prompt });
    claimNextQueuedTask(h.db);
    for (let i = 1; i <= 12; i++) addTaskProgress(h.db, task.id, `step ${i}`);
    const resultText = "r".repeat(17_000);
    completeTask(h.db, task.id, { summary: "Sum", result: resultText });
    const whoA = scope(h, h.botA, h.chatA);
    const got = run(h, whoA, "get_task", { id: task.id });
    expect(got).toMatchObject({ valid: true, ok: true });
    const parsed = JSON.parse(got.output) as {
      task: {
        id: string;
        title: string;
        prompt: string;
        status: string;
        summary: string | null;
        result: string | null;
        error: unknown;
        createdAt: string;
        startedAt: string | null;
        completedAt: string | null;
        progress: string[];
      };
    };
    expect(Object.keys(parsed.task).sort()).toEqual([
      "completedAt",
      "createdAt",
      "error",
      "id",
      "progress",
      "prompt",
      "result",
      "startedAt",
      "status",
      "summary",
      "title",
    ]);
    expect(parsed.task).toMatchObject({
      id: task.id,
      title: "Long",
      status: "completed",
      summary: "Sum",
      error: null,
    });
    expect(parsed.task.prompt).toBe(cutTaskText(prompt, 2000));
    expect(parsed.task.result).toBe(cutTaskText(resultText, 16000));
    expect(parsed.task.startedAt).not.toBeNull();
    expect(parsed.task.completedAt).not.toBeNull();
    expect(parsed.task.progress).toEqual(["step 3", "step 4", "step 5", "step 6", "step 7", "step 8", "step 9", "step 10", "step 11", "step 12"]);

    const other = insertTask(h.db, { botId: h.botB.id, chatId: h.chatB.id, title: "Secret", prompt: "B" });
    const unknown = run(h, whoA, "get_task", { id: "missing" });
    const foreign = run(h, whoA, "get_task", { id: other.id });
    expect(unknown).toEqual({ valid: true, ok: false, output: "error: No task has this id." });
    expect(foreign).toEqual(unknown);
    h.db.close();
  });

  test("cancel_task cancels its own task, refuses finished tasks and hides other bots' tasks", async () => {
    const h = toolHarness();
    const whoA = scope(h, h.botA, h.chatA);
    const task = insertTask(h.db, { botId: h.botA.id, chatId: h.chatA.id, title: "Cancel me", prompt: "P" });
    const canceled = run(h, whoA, "cancel_task", { id: task.id });
    expect(canceled).toEqual({
      valid: true,
      ok: true,
      output: JSON.stringify({ canceled: { id: task.id, title: "Cancel me" } }),
    });
    expect(getTask(h.db, task.id)?.status).toBe("canceled");

    const finished = insertTask(h.db, { botId: h.botA.id, chatId: h.chatA.id, title: "Done", prompt: "P" });
    claimNextQueuedTask(h.db);
    completeTask(h.db, finished.id, { summary: "S", result: "R" });
    expect(run(h, whoA, "cancel_task", { id: finished.id })).toEqual({
      valid: true,
      ok: false,
      output: "error: The task has already finished.",
    });

    const foreign = insertTask(h.db, { botId: h.botB.id, chatId: h.chatB.id, title: "Theirs", prompt: "P" });
    const unknown = run(h, whoA, "cancel_task", { id: "missing" });
    const other = run(h, whoA, "cancel_task", { id: foreign.id });
    expect(unknown).toEqual({ valid: true, ok: false, output: "error: No task has this id." });
    expect(other).toEqual(unknown);
    expect(getTask(h.db, foreign.id)?.status).toBe("queued");
    h.db.close();
  });

  test("create_task stops at the unfinished task cap", async () => {
    const h = toolHarness();
    const whoA = scope(h, h.botA, h.chatA);
    for (let i = 0; i < MAX_UNFINISHED_TASKS; i++) {
      insertTask(h.db, { botId: h.botA.id, chatId: h.chatA.id, title: `Task ${i}`, prompt: "P" });
    }
    expect(countUnfinishedTasks(h.db, h.botA.id)).toBe(MAX_UNFINISHED_TASKS);
    const refused = run(h, whoA, "create_task", { title: "Too many", prompt: "P" });
    expect(refused).toEqual({
      valid: true,
      ok: false,
      output: "error: Too many tasks are unfinished. Wait for some to finish or cancel them.",
    });
    expect(countUnfinishedTasks(h.db, h.botA.id)).toBe(MAX_UNFINISHED_TASKS);

    const one = listTasks(h.db, { botId: h.botA.id, limit: 1 })[0];
    if (one !== undefined) cancelTask(h.db, one.id);
    expect(countUnfinishedTasks(h.db, h.botA.id)).toBe(MAX_UNFINISHED_TASKS - 1);
    const allowed = run(h, whoA, "create_task", { title: "Allowed", prompt: "P" });
    expect(allowed).toMatchObject({ valid: true, ok: true });
    expect(countUnfinishedTasks(h.db, h.botA.id)).toBe(MAX_UNFINISHED_TASKS);
    await h.runner.shutdown();
    h.db.close();
  });

  test("an ApiError from the runner becomes a semantic failure and other errors propagate", async () => {
    const h = toolHarness();
    const whoA = scope(h, h.botA, h.chatA);
    await h.runner.shutdown();
    const refused = run(h, whoA, "create_task", { title: "T", prompt: "P" });
    expect(refused).toEqual({
      valid: true,
      ok: false,
      output: "error: The server is shutting down.",
    });

    const h2 = toolHarness();
    h2.db.run(`CREATE TRIGGER block_insert BEFORE INSERT ON tasks
      BEGIN SELECT RAISE(ABORT, 'blocked'); END`);
    expect(() => run(h2, scope(h2, h2.botA, h2.chatA), "create_task", { title: "T", prompt: "P" })).toThrow();
    expect(h2.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM tasks").get()?.n).toBe(0);
    await h2.runner.shutdown();
    h2.db.close();
    h.db.close();
  });
});

interface TurnHarness {
  readonly db: Database;
  readonly bot: Bot;
  readonly chat: Chat;
  readonly events: TaskEvents;
  readonly taskDriver: MockDriver;
  readonly taskRunner: TaskRunner;
}

function turnHarness(taskCalls: readonly MockCall[] = []): TurnHarness {
  const db = openDatabase(":memory:");
  const bot = insertBot(db, { name: "Testbot", instructions: "Be brief.", provider: "mock", model: "test-model" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
  const events = new TaskEvents();
  const taskDriver = new MockDriver(taskCalls);
  const taskRunner = new TaskRunner({ db, providers: new ProviderRegistry([taskDriver]), events });
  return { db, bot, chat, events, taskDriver, taskRunner };
}

interface TurnRunResult {
  readonly driver: MockDriver;
  readonly events: TurnEvent[];
}

async function runTurn(h: TurnHarness, calls: readonly MockCall[], signal?: AbortSignal): Promise<TurnRunResult> {
  const driver = new MockDriver(calls);
  const runner = new TurnRunner({ db: h.db, providers: new ProviderRegistry([driver]), tasks: h.taskRunner });
  const events: TurnEvent[] = [];
  let resolveFinished: () => void = () => {};
  const finished = new Promise<void>((resolve) => {
    resolveFinished = resolve;
  });
  runner.start({
    chat: h.chat,
    bot: h.bot,
    text: "hi",
    signal: signal ?? new AbortController().signal,
    emit: (event) => {
      events.push(event);
      if (event.type === "turn.completed" || event.type === "turn.failed") resolveFinished();
    },
  });
  await finished;
  return { driver, events };
}

function toolOutputs(driver: MockDriver, step: number): string[] {
  const messages = driver.requests[step]?.messages ?? [];
  return messages.flatMap((message) => (message.role === "tool" ? [message.output] : []));
}

describe("task tools in turns", () => {
  test("create, list, get and cancel work through real turns and internal blocks stay hidden", async () => {
    const gateSecond = makeGate();
    const h = turnHarness([
      { events: toolCall("finish_task", { result: "first result" }) },
      { gate: gateSecond.promise, events: toolCall("finish_task", { result: "second result" }) },
    ]);
    const tracked = track(h.events);

    const createdTurn = await runTurn(h, [
      { events: toolCall("create_task", { title: "Background", prompt: "Do it" }) },
      { events: sendMessageCall("Started.") },
    ]);
    expect(createdTurn.events.at(-1)?.type).toBe("turn.completed");
    expect(createdTurn.driver.requests).toHaveLength(2);
    expect(createdTurn.driver.requests[0]?.tools.map((tool) => tool.name)).toEqual([
      "send_message",
      "recall_memory",
      "update_memory",
      "create_task",
      "list_tasks",
      "get_task",
      "cancel_task",
      "write_page",
      "edit_page",
      "read_page",
      "list_pages",
      "web_search",
      "web_fetch",
    ]);
    const createdMessages = createdTurn.driver.requests[1]?.messages ?? [];
    const createdTool = createdMessages.at(-1);
    expect(createdTool?.role).toBe("tool");
    let createdOutput = "";
    if (createdTool?.role === "tool") createdOutput = createdTool.output;
    const createdParsed = JSON.parse(createdOutput) as {
      created: { id: string; title: string; status: string };
    };
    expect(createdParsed.created).toMatchObject({ title: "Background", status: "queued" });
    const firstId = createdParsed.created.id;
    expect(getTask(h.db, firstId)).toMatchObject({
      botId: h.bot.id,
      chatId: h.chat.id,
      title: "Background",
      prompt: "Do it",
    });

    const internalIds = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
      .all()
      .map((row) => row.id);
    expect(internalIds).toHaveLength(1);
    const internal = getMessage(h.db, internalIds[0] ?? "");
    expect(internal?.blocks.map((block) => block.type)).toEqual(["tool_call", "tool_result"]);
    expect(internal?.blocks[0]).toMatchObject({
      type: "tool_call",
      name: "create_task",
      arguments: { title: "Background", prompt: "Do it" },
    });
    expect(internal?.blocks[1]).toMatchObject({
      type: "tool_result",
      name: "create_task",
      ok: true,
      output: createdOutput,
    });
    const visible = listMessagePage(h.db, h.chat.id, { limit: 50, before: null });
    expect(visible.messages.every((message) => message.visibility === "visible")).toBe(true);
    expect(JSON.stringify(visible.messages)).not.toContain("create_task");

    await tracked.waitFor((events) =>
      events.some((event) => event.type === "task.completed" && event.task.id === firstId),
    );
    expect(getTask(h.db, firstId)?.result).toBe("first result");

    const listTurn = await runTurn(h, [
      { events: toolCall("list_tasks", {}) },
      { events: sendMessageCall("Listed.") },
    ]);
    expect(listTurn.events.at(-1)?.type).toBe("turn.completed");
    const listOutput = toolOutputs(listTurn.driver, 1).at(-1) ?? "";
    const listed = JSON.parse(listOutput) as {
      tasks: Array<{
        id: string;
        title: string;
        status: string;
        summary: string | null;
        error: unknown;
        createdAt: string;
        completedAt: string | null;
        thisChat: boolean;
      }>;
    };
    expect(listed.tasks).toHaveLength(1);
    expect(listed.tasks[0]).toMatchObject({
      id: firstId,
      title: "Background",
      status: "completed",
      summary: "first result",
      error: null,
      thisChat: true,
    });
    expect(listed.tasks[0]?.completedAt).not.toBeNull();
    expect(Object.keys(listed.tasks[0] ?? {}).sort()).toEqual([
      "completedAt",
      "createdAt",
      "error",
      "id",
      "status",
      "summary",
      "thisChat",
      "title",
    ]);

    const getTurn = await runTurn(h, [
      { events: toolCall("get_task", { id: firstId }) },
      { events: sendMessageCall("Got.") },
    ]);
    expect(getTurn.events.at(-1)?.type).toBe("turn.completed");
    const getOutput = toolOutputs(getTurn.driver, 1).at(-1) ?? "";
    const got = JSON.parse(getOutput) as {
      task: {
        id: string;
        title: string;
        prompt: string;
        status: string;
        summary: string | null;
        result: string | null;
        error: unknown;
        progress: string[];
      };
    };
    expect(got.task).toMatchObject({
      id: firstId,
      title: "Background",
      prompt: "Do it",
      status: "completed",
      summary: "first result",
      result: "first result",
      error: null,
      progress: [],
    });

    const secondTurn = await runTurn(h, [
      { events: toolCall("create_task", { title: "Second", prompt: "Wait" }) },
      { events: sendMessageCall("Second started.") },
    ]);
    expect(secondTurn.events.at(-1)?.type).toBe("turn.completed");
    const secondOutput = toolOutputs(secondTurn.driver, 1).at(-1) ?? "";
    const secondParsed = JSON.parse(secondOutput) as { created: { id: string; title: string } };
    const secondId = secondParsed.created.id;
    await tracked.waitFor((events) =>
      events.some((event) => event.type === "task.updated" && event.task.id === secondId && event.task.status === "running"),
    );
    expect(getTask(h.db, secondId)?.status).toBe("running");

    const cancelTurn = await runTurn(h, [
      { events: toolCall("cancel_task", { id: secondId }) },
      { events: sendMessageCall("Canceled.") },
    ]);
    expect(cancelTurn.events.at(-1)?.type).toBe("turn.completed");
    const cancelOutput = toolOutputs(cancelTurn.driver, 1).at(-1) ?? "";
    expect(JSON.parse(cancelOutput)).toEqual({
      canceled: { id: secondId, title: "Second" },
    });
    expect(getTask(h.db, secondId)?.status).toBe("canceled");
    gateSecond.open();
    await h.taskRunner.shutdown();
    h.db.close();
  });

  test("bad task arguments keep the turn alive and are recorded as failed internal results", async () => {
    const h = turnHarness();
    const result = await runTurn(h, [
      { events: toolCall("create_task", { title: "", prompt: "x" }) },
      { events: toolCall("create_task", { title: "T", prompt: "P", extra: 1 }) },
      { events: sendMessageCall("Recovered.") },
    ]);
    expect(result.events.at(-1)?.type).toBe("turn.completed");
    expect(result.driver.requests).toHaveLength(3);
    const firstError = toolOutputs(result.driver, 1).at(-1) ?? "";
    expect(firstError.startsWith("error: ")).toBe(true);
    expect(firstError).toContain("title");
    const secondError = toolOutputs(result.driver, 2).at(-1) ?? "";
    expect(secondError).toContain("Unknown field");
    expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM tasks").get()?.n).toBe(0);
    const internalRows = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
      .all();
    expect(internalRows).toHaveLength(1);
    const internal = getMessage(h.db, internalRows[0]?.id ?? "");
    expect(internal?.blocks.map((block) => block.type)).toEqual([
      "tool_call",
      "tool_result",
      "tool_call",
      "tool_result",
    ]);
    expect(internal?.blocks[1]).toMatchObject({ type: "tool_result", name: "create_task", ok: false });
    expect(internal?.blocks[3]).toMatchObject({ type: "tool_result", name: "create_task", ok: false });
    await h.taskRunner.shutdown();
    h.db.close();
  });

  test("a task tool failure becomes an error result, is logged without arguments and keeps the turn going", async () => {
    const h = turnHarness();
    h.db.run(`CREATE TRIGGER block_task_insert BEFORE INSERT ON tasks
      BEGIN SELECT RAISE(ABORT, 'task boom'); END`);
    const errorSpy = spyOn(console, "error").mockImplementation(() => {});
    try {
      const result = await runTurn(h, [
        { events: toolCall("create_task", { title: "Will fail", prompt: "secret prompt body" }) },
        { events: sendMessageCall("still here") },
      ]);
      expect(result.events.at(-1)?.type).toBe("turn.completed");
      expect(result.driver.requests).toHaveLength(2);
      expect(toolOutputs(result.driver, 1).at(-1)).toBe("error: tasks could not be used right now");
      expect(errorSpy).toHaveBeenCalled();
      expect(JSON.stringify(errorSpy.mock.calls)).not.toContain("secret prompt body");
      const internalRow = h.db
        .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
        .get();
      const internal = getMessage(h.db, internalRow?.id ?? "");
      expect(internal?.blocks[1]).toMatchObject({
        type: "tool_result",
        name: "create_task",
        ok: false,
        output: "error: tasks could not be used right now",
      });
      expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM tasks").get()?.n).toBe(0);
    } finally {
      errorSpy.mockRestore();
    }
    await h.taskRunner.shutdown();
    h.db.close();
  });

  test("aborting a turn does not cancel the task it created", async () => {
    const taskGate = makeGate();
    const taskEnd = makeGate();
    const turnGate = makeGate();
    const turnStarted = makeGate();
    const h = turnHarness([
      {
        gate: taskGate.promise,
        events: toolCall("finish_task", { result: "task done" }),
        onEnd: () => taskEnd.open(),
      },
    ]);
    const tracked = track(h.events);
    const driver = new MockDriver([
      { events: toolCall("create_task", { title: "Long", prompt: "Run" }) },
      { gate: turnGate.promise, events: sendMessageCall("late reply"), onStart: () => turnStarted.open() },
    ]);
    const runner = new TurnRunner({ db: h.db, providers: new ProviderRegistry([driver]), tasks: h.taskRunner });
    const turnEvents: TurnEvent[] = [];
    let resolveFinished: () => void = () => {};
    const finished = new Promise<void>((resolve) => {
      resolveFinished = resolve;
    });
    const controller = new AbortController();
    runner.start({
      chat: h.chat,
      bot: h.bot,
      text: "hi",
      signal: controller.signal,
      emit: (event) => {
        turnEvents.push(event);
        if (event.type === "turn.completed" || event.type === "turn.failed") resolveFinished();
      },
    });
    await turnStarted.promise;
    await tracked.waitFor((events) =>
      events.some((event) => event.type === "task.updated" && event.task.status === "running"),
    );
    const taskId = listTasks(h.db, { botId: h.bot.id, limit: 1 })[0]?.id ?? "";
    expect(getTask(h.db, taskId)?.status).toBe("running");
    controller.abort();
    await finished;
    expect(turnEvents.at(-1)).toMatchObject({ type: "turn.failed", error: { code: "aborted" } });
    expect(getTask(h.db, taskId)?.status).toBe("running");
    expect(getTask(h.db, taskId)?.error).toBeNull();
    taskGate.open();
    await taskEnd.promise;
    await tracked.waitFor((events) =>
      events.some((event) => event.type === "task.completed" && event.task.id === taskId),
    );
    expect(getTask(h.db, taskId)?.status).toBe("completed");
    expect(getTask(h.db, taskId)?.result).toBe("task done");
    turnGate.open();
    await h.taskRunner.shutdown();
    h.db.close();
  });
});
