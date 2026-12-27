import { describe, expect, spyOn, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { ApiError } from "../src/api/errors.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Task, TaskListItem } from "../src/domain/tasks.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { ProviderError, type ProviderEvent } from "../src/providers/types.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { insertMemoryNode } from "../src/store/memory.ts";
import { getPage, getPageRevision } from "../src/store/pages.ts";
import {
  claimNextQueuedTask,
  getTask,
  insertTask,
  listTaskEvents,
} from "../src/store/tasks.ts";
import { TaskEvents, type TaskStreamEvent } from "../src/tasks/events.ts";
import { TaskRunner } from "../src/tasks/runner.ts";
import {
  MockDriver,
  textThenFinish,
  toolCall,
  unknownToolCall,
  type MockCall,
} from "./support/mock-driver.ts";

interface Harness {
  readonly db: Database;
  readonly driver: MockDriver;
  readonly events: TaskEvents;
  readonly runner: TaskRunner;
  readonly bot: Bot;
  readonly chat: Chat;
  readonly stream: TaskStreamEvent[];
  waitFor(predicate: (events: readonly TaskStreamEvent[]) => boolean): Promise<void>;
  waitFinal(id: string): Promise<TaskStreamEvent>;
}

function harness(calls: readonly MockCall[], options: { concurrency?: number; maxSteps?: number } = {}): Harness {
  const db = openDatabase(":memory:");
  const driver = new MockDriver(calls);
  const providers = new ProviderRegistry([driver]);
  const events = new TaskEvents();
  const runner = new TaskRunner({
    db,
    providers,
    events,
    concurrency: options.concurrency,
    maxSteps: options.maxSteps,
  });
  const bot = insertBot(db, { name: "Testbot", instructions: "Be brief.", provider: "mock", model: "test-model" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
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
  const waitFor = (predicate: (events: readonly TaskStreamEvent[]) => boolean): Promise<void> => {
    if (predicate(stream)) return Promise.resolve();
    return new Promise((resolve) => {
      waiters.push({ predicate, resolve });
    });
  };
  const waitFinal = async (id: string): Promise<TaskStreamEvent> => {
    const find = (): TaskStreamEvent | undefined =>
      stream.find(
        (event) =>
          (event.type === "task.completed" || event.type === "task.failed" || event.type === "task.canceled") &&
          event.task.id === id,
      );
    await waitFor(() => find() !== undefined);
    const found = find();
    if (found === undefined) throw new Error("expected a final task event");
    return found;
  };
  return { db, driver, events, runner, bot, chat, stream, waitFor, waitFinal };
}

function createTask(h: Harness, title = "Task", prompt = "Do the thing."): Task {
  return h.runner.create({ botId: h.bot.id, chatId: h.chat.id, title, prompt });
}

async function finish(h: Harness): Promise<void> {
  await h.runner.shutdown();
  h.db.close();
}

function makeGate(): { readonly promise: Promise<void>; readonly open: () => void } {
  let open: () => void = () => {};
  const promise = new Promise<void>((resolve) => {
    open = resolve;
  });
  return { promise, open };
}

function expectApiError(fn: () => unknown, status: number, code: string, message: string): void {
  let caught: unknown;
  try {
    fn();
  } catch (error) {
    caught = error;
  }
  expect(caught).toBeInstanceOf(ApiError);
  if (caught instanceof ApiError) {
    expect(caught.status).toBe(status);
    expect(caught.code).toBe(code);
    expect(caught.message).toBe(message);
  }
}

describe("TaskRunner", () => {
  test("create, progress and finish run in order with complete requests and no task tools", async () => {
    const h = harness([
      { events: toolCall("report_progress", { text: "  Halfway  " }) },
      { events: toolCall("finish_task", { result: "The final answer.", summary: "  Short summary  " }) },
    ]);
    const task = createTask(h, "Big task", "Do the whole thing.");
    expect(task.status).toBe("queued");
    expect(h.driver.requests).toHaveLength(0);
    const final = await h.waitFinal(task.id);
    expect(final.type).toBe("task.completed");
    expect(h.stream.map((event) => event.type)).toEqual([
      "task.created",
      "task.updated",
      "task.progress",
      "task.completed",
    ]);
    const updated = h.stream[1];
    expect(updated?.type).toBe("task.updated");
    if (updated?.type === "task.updated") {
      expect(updated.task.status).toBe("running");
      expect(updated.task.startedAt).not.toBeNull();
    }
    const progress = h.stream[2];
    expect(progress?.type).toBe("task.progress");
    if (progress?.type === "task.progress") {
      expect(progress.taskId).toBe(task.id);
      expect(progress.botId).toBe(h.bot.id);
      expect(progress.chatId).toBe(h.chat.id);
      expect(progress.event).toMatchObject({ taskId: task.id, type: "progress", message: "Halfway" });
    }
    if (final.type === "task.completed") {
      expect(final.task.status).toBe("completed");
      expect(final.task.summary).toBe("Short summary");
      expect(final.task.error).toBeNull();
      expect(final.task.completedAt).not.toBeNull();
      expect("prompt" in final.task).toBe(false);
      expect("result" in final.task).toBe(false);
    }
    const stored = getTask(h.db, task.id);
    expect(stored).toMatchObject({
      status: "completed",
      summary: "Short summary",
      result: "The final answer.",
      error: null,
    });
    expect(listTaskEvents(h.db, task.id, 10).map((event) => [event.type, event.message])).toEqual([
      ["created", ""],
      ["started", ""],
      ["progress", "Halfway"],
      ["completed", "Short summary"],
    ]);

    expect(h.driver.requests).toHaveLength(2);
    const first = h.driver.requests[0];
    expect(first?.model).toBe("test-model");
    expect(first?.messages).toEqual([{ role: "user", text: "Big task\n\nDo the whole thing." }]);
    expect(first?.tools.map((tool) => tool.name)).toEqual([
      "report_progress",
      "finish_task",
      "recall_memory",
      "update_memory",
      "write_page",
      "edit_page",
      "read_page",
      "list_pages",
      "web_search",
      "web_fetch",
    ]);
    for (const forbidden of ["create_task", "list_tasks", "get_task", "cancel_task"]) {
      expect(first?.tools.some((tool) => tool.name === forbidden)).toBe(false);
    }
    const system = first?.system ?? "";
    expect(system).toContain("Be brief.");
    expect(system).toContain("Testbot, working alone on a background task.");
    expect(system).toContain("Nobody can answer questions");
    expect(system).toContain("sensible assumptions");
    expect(system).toContain("report_progress");
    expect(system).toContain("finish_task");
    expect(system).toContain("Long-term memory is kept across chats.");
    expect(system.indexOf("Be brief.")).toBeLessThan(system.indexOf("Testbot"));

    const secondMessages = h.driver.requests[1]?.messages ?? [];
    expect(secondMessages.map((message) => message.role)).toEqual(["user", "assistant", "tool"]);
    expect(secondMessages[1]).toMatchObject({
      role: "assistant",
      text: "",
      toolCalls: [{ id: "call_0", name: "report_progress" }],
    });
    expect(secondMessages[2]).toEqual({ role: "tool", callId: "call_0", output: "noted" });
    await finish(h);
  });

  test("plain text is the result and a missing summary collapses whitespace", async () => {
    const h = harness([{ events: textThenFinish("  Plain   text\nresult  ") }]);
    const task = createTask(h);
    const final = await h.waitFinal(task.id);
    expect(final.type).toBe("task.completed");
    const stored = getTask(h.db, task.id);
    expect(stored?.result).toBe("  Plain   text\nresult  ");
    expect(stored?.summary).toBe("Plain text result");
    expect(listTaskEvents(h.db, task.id, 10).at(-1)).toMatchObject({
      type: "completed",
      message: "Plain text result",
    });
    await finish(h);
  });

  test("a long result is cut without splitting surrogate pairs and a default summary is cut to 500", async () => {
    const long = "x".repeat(50_001);
    const h = harness([{ events: toolCall("finish_task", { result: long }) }]);
    const task = createTask(h);
    await h.waitFinal(task.id);
    const stored = getTask(h.db, task.id);
    expect(stored?.result).toBe(`${"x".repeat(50_000)}… [cut]`);
    expect(stored?.summary).toBe(`${"x".repeat(500)}… [cut]`);

    const pairRaw = `${"a".repeat(49_999)}\u{1F600}tail`;
    const h2 = harness([{ events: toolCall("finish_task", { result: pairRaw }) }]);
    const pairTask = createTask(h2);
    await h2.waitFinal(pairTask.id);
    const pairStored = getTask(h2.db, pairTask.id);
    expect(pairStored?.result).toBe(`${"a".repeat(49_999)}… [cut]`);
    expect(pairStored?.result?.isWellFormed()).toBe(true);
    await finish(h);
    await finish(h2);
  });

  test("memory tools work inside a task and the next step sees a written memory", async () => {
    const h = harness([
      { events: toolCall("recall_memory", { query: "lantern" }) },
      {
        events: toolCall("update_memory", {
          action: "write",
          path: "rules",
          title: "Fresh rule",
          body: "Say bonsai at noon.",
        }),
      },
      { events: toolCall("finish_task", { result: "done" }) },
    ]);
    const node = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "world/paris",
      title: "Note",
      body: "The token is lantern.",
    });
    const task = createTask(h);
    const final = await h.waitFinal(task.id);
    expect(final.type).toBe("task.completed");
    expect(h.driver.requests).toHaveLength(3);
    const recallResult = h.driver.requests[1]?.messages.at(-1);
    expect(recallResult?.role).toBe("tool");
    if (recallResult?.role === "tool") {
      expect(recallResult.output).toContain(node.id);
      expect(recallResult.output).toContain("lantern");
    }
    expect(h.driver.requests[2]?.system).toContain("Fresh rule: Say bonsai at noon.");
    expect(h.driver.requests[0]?.system).not.toContain("Fresh rule");
    const updateResult = h.driver.requests[2]?.messages.at(-1);
    expect(updateResult?.role).toBe("tool");
    if (updateResult?.role === "tool") {
      expect(JSON.parse(updateResult.output)).toMatchObject({ saved: { path: "rules", title: "Fresh rule" } });
    }
    const stored = h.db
      .query<{ bot_id: string | null }, []>("SELECT bot_id FROM memory_nodes WHERE title = 'Fresh rule'")
      .get();
    expect(stored?.bot_id).toBe(h.bot.id);
    await finish(h);
  });

  test("bad arguments and unknown tools are fed back and the task keeps going", async () => {
    const h = harness([
      { events: toolCall("finish_task", { result: "x", extra: 1 }) },
      { events: unknownToolCall("dance", "{}") },
      { events: toolCall("report_progress", { text: "   " }) },
      { events: toolCall("finish_task", { result: "ok", summary: "" }) },
      { events: toolCall("finish_task", { result: "finally" }) },
    ]);
    const task = createTask(h);
    const final = await h.waitFinal(task.id);
    expect(final.type).toBe("task.completed");
    expect(h.driver.requests).toHaveLength(5);
    const outputs = [1, 2, 3, 4].map((index) => {
      const message = h.driver.requests[index]?.messages.at(-1);
      expect(message?.role).toBe("tool");
      return message?.role === "tool" ? message.output : "";
    });
    expect(outputs[0]).toContain("Unknown field");
    expect(outputs[1]).toBe('error: unknown tool "dance"');
    expect(outputs[2]).toContain("text");
    expect(outputs[3]).toContain("summary");
    expect(getTask(h.db, task.id)?.result).toBe("finally");
    await finish(h);
  });

  test("the model gets one nudge and a second blank reply fails with no_reply", async () => {
    const h = harness([{ events: textThenFinish("") }]);
    const task = createTask(h);
    const final = await h.waitFinal(task.id);
    expect(final.type).toBe("task.failed");
    if (final.type === "task.failed") {
      expect(final.task.error).toEqual({
        code: "no_reply",
        message: "The model finished without a result.",
      });
    }
    expect(h.driver.requests).toHaveLength(2);
    expect(h.driver.requests[1]?.messages.at(-1)).toEqual({
      role: "user",
      text: "You have not finished the task yet. Call finish_task with the result.",
    });
    expect(listTaskEvents(h.db, task.id, 10).at(-1)).toMatchObject({
      type: "failed",
      message: "The model finished without a result.",
    });
    await finish(h);

    const h2 = harness([
      { events: textThenFinish("") },
      { events: toolCall("finish_task", { result: "after nudge" }) },
    ]);
    const task2 = createTask(h2);
    const final2 = await h2.waitFinal(task2.id);
    expect(final2.type).toBe("task.completed");
    expect(getTask(h2.db, task2.id)?.result).toBe("after nudge");
    await finish(h2);
  });

  test("the task stops at its step limit", async () => {
    const h = harness([{ events: toolCall("recall_memory", { query: "nothing" }) }], { maxSteps: 3 });
    const task = createTask(h);
    const final = await h.waitFinal(task.id);
    expect(final.type).toBe("task.failed");
    if (final.type === "task.failed") {
      expect(final.task.error).toEqual({
        code: "step_limit",
        message: "The task reached its step limit.",
      });
    }
    expect(h.driver.requests).toHaveLength(3);
    await finish(h);
  });

  test("content_filter, length and unfinished calls fail before any tool runs", async () => {
    const filter = harness([{ events: textThenFinish("private", "content_filter") }]);
    const filterTask = createTask(filter);
    const filterFinal = await filter.waitFinal(filterTask.id);
    expect(filterFinal.type).toBe("task.failed");
    if (filterFinal.type === "task.failed") {
      expect(filterFinal.task.error).toEqual({
        code: "content_filtered",
        message: "The provider filtered its output.",
      });
    }
    expect(getTask(filter.db, filterTask.id)?.result).toBeNull();
    await finish(filter);

    const truncated = harness([{ events: textThenFinish("partial", "length") }]);
    const truncatedTask = createTask(truncated);
    const truncatedFinal = await truncated.waitFinal(truncatedTask.id);
    expect(truncatedFinal.type).toBe("task.failed");
    if (truncatedFinal.type === "task.failed") {
      expect(truncatedFinal.task.error).toEqual({
        code: "output_truncated",
        message: "The provider output was cut off.",
      });
    }
    await finish(truncated);

    const unfinishedEvents: readonly ProviderEvent[] = [
      { type: "tool_call_start", index: 0, id: "call_0", name: "report_progress" },
      { type: "tool_call_delta", index: 0, argumentsDelta: '{"text":"x"}' },
      { type: "finish", reason: "length" },
    ];
    const lengthUnfinished = harness([{ events: unfinishedEvents }]);
    const lengthTask = createTask(lengthUnfinished);
    const lengthFinal = await lengthUnfinished.waitFinal(lengthTask.id);
    expect(lengthFinal.type).toBe("task.failed");
    if (lengthFinal.type === "task.failed") {
      expect(lengthFinal.task.error?.code).toBe("output_truncated");
    }
    expect(lengthUnfinished.stream.some((event) => event.type === "task.progress")).toBe(false);
    expect(listTaskEvents(lengthUnfinished.db, lengthTask.id, 10).some((event) => event.type === "progress")).toBe(
      false,
    );
    await finish(lengthUnfinished);

    const finishedCallEvents: readonly ProviderEvent[] = [
      { type: "tool_call_start", index: 0, id: "call_0", name: "finish_task" },
      { type: "tool_call_delta", index: 0, argumentsDelta: '{"result":"despite length"}' },
      { type: "tool_call_end", index: 0 },
      { type: "finish", reason: "length" },
    ];
    const lengthFinished = harness([{ events: finishedCallEvents }]);
    const lengthFinishedTask = createTask(lengthFinished);
    const lengthFinishedFinal = await lengthFinished.waitFinal(lengthFinishedTask.id);
    expect(lengthFinishedFinal.type).toBe("task.completed");
    expect(getTask(lengthFinished.db, lengthFinishedTask.id)?.result).toBe("despite length");
    await finish(lengthFinished);

    const missingEnd: readonly ProviderEvent[] = [
      { type: "tool_call_start", index: 0, id: "call_0", name: "report_progress" },
      { type: "tool_call_delta", index: 0, argumentsDelta: '{"text":"x"}' },
      { type: "finish", reason: "stop" },
    ];
    const unfinished = harness([{ events: missingEnd }]);
    const unfinishedTask = createTask(unfinished);
    const unfinishedFinal = await unfinished.waitFinal(unfinishedTask.id);
    expect(unfinishedFinal.type).toBe("task.failed");
    if (unfinishedFinal.type === "task.failed") {
      expect(unfinishedFinal.task.error).toEqual({
        code: "provider_protocol",
        message: "The provider did not finish a tool call.",
      });
    }
    expect(unfinished.stream.some((event) => event.type === "task.progress")).toBe(false);
    await finish(unfinished);
  });

  test("provider protocol problems fail with the fixed provider_protocol sentences", async () => {
    const cases: [string, readonly ProviderEvent[], string][] = [
      [
        "duplicate start",
        [
          { type: "tool_call_start", index: 0, id: "a", name: "report_progress" },
          { type: "tool_call_start", index: 0, id: "b", name: "report_progress" },
          { type: "finish", reason: "tool_calls" },
        ],
        "The provider started a tool call twice.",
      ],
      [
        "unknown delta",
        [
          { type: "tool_call_delta", index: 0, argumentsDelta: "{}" },
          { type: "finish", reason: "tool_calls" },
        ],
        "The provider sent a fragment for an unknown tool call.",
      ],
      [
        "unknown end",
        [
          { type: "tool_call_end", index: 0 },
          { type: "finish", reason: "tool_calls" },
        ],
        "The provider ended an unknown tool call.",
      ],
      [
        "arguments too long",
        [
          { type: "tool_call_start", index: 0, id: "a", name: "report_progress" },
          { type: "tool_call_delta", index: 0, argumentsDelta: "x".repeat(256 * 1024 + 1) },
          { type: "finish", reason: "tool_calls" },
        ],
        "The provider sent tool call arguments that are too long.",
      ],
      [
        "stream ends without finish",
        [
          { type: "tool_call_start", index: 0, id: "a", name: "report_progress" },
          { type: "tool_call_delta", index: 0, argumentsDelta: '{"text":"x"}' },
          { type: "tool_call_end", index: 0 },
        ],
        "The provider stream ended before it finished.",
      ],
    ];
    for (const [label, events, message] of cases) {
      const h = harness([{ events }]);
      const task = createTask(h);
      const final = await h.waitFinal(task.id);
      expect(final.type, label).toBe("task.failed");
      if (final.type === "task.failed") {
        expect(final.task.error, label).toEqual({ code: "provider_protocol", message });
      }
      await finish(h);
    }
  });

  test("canceling a queued task never calls the provider for it", async () => {
    const gate = makeGate();
    const h = harness(
      [
        { gate: gate.promise, events: toolCall("finish_task", { result: "first" }) },
        { events: toolCall("finish_task", { result: "second" }) },
      ],
      { concurrency: 1 },
    );
    const first = createTask(h, "First");
    await h.waitFor((events) =>
      events.some((event) => event.type === "task.updated" && event.task.id === first.id && event.task.status === "running"),
    );
    const second = createTask(h, "Second");
    const canceled = h.runner.cancel(second.id);
    expect(canceled?.status).toBe("canceled");
    expect(h.driver.requests).toHaveLength(1);
    gate.open();
    const final = await h.waitFinal(first.id);
    expect(final.type).toBe("task.completed");
    expect(h.driver.requests).toHaveLength(1);
    expect(getTask(h.db, second.id)?.status).toBe("canceled");
    expect(listTaskEvents(h.db, second.id, 10).map((event) => event.type)).toEqual(["created", "canceled"]);
    await finish(h);
  });

  test("canceling mid-flight frees the slot even when the driver ignores the signal and nothing overwrites canceled", async () => {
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
        { events: toolCall("finish_task", { result: "second done" }) },
      ],
      { concurrency: 1 },
    );
    const first = createTask(h, "First");
    await h.waitFor((events) =>
      events.some((event) => event.type === "task.updated" && event.task.id === first.id && event.task.status === "running"),
    );
    await h.waitFor(() => h.driver.requests.length >= 1);
    const second = createTask(h, "Second");
    const canceled = h.runner.cancel(first.id);
    expect(canceled?.status).toBe("canceled");
    const secondFinal = await h.waitFinal(second.id);
    expect(secondFinal.type).toBe("task.completed");
    expect(getTask(h.db, second.id)?.result).toBe("second done");
    expect(getTask(h.db, first.id)?.status).toBe("canceled");
    expect(getTask(h.db, first.id)?.result).toBeNull();

    gate.open();
    await driverEnd.promise;
    await Promise.resolve();
    expect(getTask(h.db, first.id)?.status).toBe("canceled");
    expect(getTask(h.db, first.id)?.result).toBeNull();
    expect(listTaskEvents(h.db, first.id, 10).map((event) => event.type)).toEqual([
      "created",
      "started",
      "canceled",
    ]);
    expect(
      h.stream.some((event) => event.type === "task.completed" && event.task.id === first.id),
    ).toBe(false);
    expect(h.driver.requests).toHaveLength(2);
    await finish(h);
  });

  test("canceling a finished task is refused and remove follows its rules", async () => {
    const h = harness([{ events: toolCall("finish_task", { result: "done" }) }]);
    const task = createTask(h);
    await h.waitFinal(task.id);
    expectApiError(
      () => h.runner.cancel(task.id),
      409,
      "task_finished",
      "The task has already finished.",
    );
    expect(h.runner.cancel("missing")).toBeNull();
    expect(h.runner.remove("missing")).toBe(false);
    expect(h.runner.remove(task.id)).toBe(true);
    expect(getTask(h.db, task.id)).toBeNull();
    expect(listTaskEvents(h.db, task.id, 10)).toEqual([]);
    await finish(h);

    const gate = makeGate();
    const h2 = harness([{ gate: gate.promise, events: toolCall("finish_task", { result: "slow" }) }], {
      concurrency: 1,
    });
    const active = createTask(h2);
    await h2.waitFor((events) =>
      events.some((event) => event.type === "task.updated" && event.task.id === active.id && event.task.status === "running"),
    );
    expectApiError(
      () => h2.runner.remove(active.id),
      409,
      "task_active",
      "The task has not finished. Cancel it first.",
    );
    expect(getTask(h2.db, active.id)?.status).toBe("running");
    h2.runner.cancel(active.id);
    expect(h2.runner.remove(active.id)).toBe(true);
    expect(getTask(h2.db, active.id)).toBeNull();
    gate.open();
    await finish(h2);
  });

  test("provider errors and unexpected throws fail one task and the next task still runs", async () => {
    const h = harness(
      [
        { error: new ProviderError("provider_unavailable", "The provider is unavailable (HTTP 503).") },
        { error: new Error("unexpected boom") },
        { events: toolCall("finish_task", { result: "third works" }) },
      ],
      { concurrency: 1 },
    );
    const errorSpy = spyOn(console, "error").mockImplementation(() => {});
    try {
      const first = createTask(h, "First");
      const second = createTask(h, "Second");
      const third = createTask(h, "Third");
      const firstFinal = await h.waitFinal(first.id);
      expect(firstFinal.type).toBe("task.failed");
      if (firstFinal.type === "task.failed") {
        expect(firstFinal.task.error).toEqual({
          code: "provider_unavailable",
          message: "The provider is unavailable (HTTP 503).",
        });
      }
      const secondFinal = await h.waitFinal(second.id);
      expect(secondFinal.type).toBe("task.failed");
      if (secondFinal.type === "task.failed") {
        expect(secondFinal.task.error).toEqual({
          code: "internal_error",
          message: "The task failed because of an internal error.",
        });
      }
      const thirdFinal = await h.waitFinal(third.id);
      expect(thirdFinal.type).toBe("task.completed");
      expect(getTask(h.db, third.id)?.result).toBe("third works");
      expect(errorSpy).toHaveBeenCalled();
      expect(JSON.stringify(errorSpy.mock.calls)).not.toContain("Do the thing.");
      expect(listTaskEvents(h.db, first.id, 10).at(-1)).toMatchObject({
        type: "failed",
        message: "The provider is unavailable (HTTP 503).",
      });
      await finish(h);
    } finally {
      errorSpy.mockRestore();
    }
  });

  test("a missing provider fails with provider_not_configured without calling anything", async () => {
    const h = harness([{ events: toolCall("finish_task", { result: "never" }) }]);
    const stranger = insertBot(h.db, { name: "S", instructions: "", provider: "nope", model: "m" });
    const task = h.runner.create({ botId: stranger.id, chatId: null, title: "T", prompt: "P" });
    const final = await h.waitFinal(task.id);
    expect(final.type).toBe("task.failed");
    if (final.type === "task.failed") {
      expect(final.task.error).toEqual({
        code: "provider_not_configured",
        message: "The bot's provider is not configured.",
      });
    }
    expect(h.driver.requests).toHaveLength(0);
    await finish(h);
  });

  test("a failed state write is logged and the run slot is still freed", async () => {
    const h = harness(
      [
        { error: new ProviderError("provider_unavailable", "down") },
        { events: toolCall("finish_task", { result: "still works" }) },
      ],
      { concurrency: 1 },
    );
    h.db.run(`CREATE TRIGGER no_fail BEFORE UPDATE ON tasks WHEN new.status = 'failed'
      BEGIN SELECT RAISE(ABORT, 'fail blocked'); END`);
    const errorSpy = spyOn(console, "error").mockImplementation(() => {});
    try {
      const first = createTask(h, "First");
      const second = createTask(h, "Second");
      const secondFinal = await h.waitFinal(second.id);
      expect(secondFinal.type).toBe("task.completed");
      expect(getTask(h.db, second.id)?.result).toBe("still works");
      expect(getTask(h.db, first.id)?.status).toBe("running");
      expect(errorSpy).toHaveBeenCalled();
      expect(JSON.stringify(errorSpy.mock.calls)).not.toContain("Do the thing.");
      await h.runner.shutdown();
      h.db.close();
    } finally {
      errorSpy.mockRestore();
    }
  });

  test("five gated tasks run FIFO with at most two at once", async () => {
    const gates = Array.from({ length: 5 }, () => makeGate());
    const h = harness(
      gates.map((gate, index) => ({
        gate: gate.promise,
        events: toolCall("finish_task", { result: `result ${index}` }),
      })),
    );
    const ids = Array.from({ length: 5 }, (_, index) => createTask(h, `Task ${index}`).id);
    const runningIds = (events: readonly TaskStreamEvent[]): string[] =>
      events.flatMap((event) =>
        event.type === "task.updated" && event.task.status === "running" ? [event.task.id] : [],
      );
    const finalCount = (events: readonly TaskStreamEvent[]): number =>
      events.filter(
        (event) =>
          event.type === "task.completed" || event.type === "task.failed" || event.type === "task.canceled",
      ).length;
    const maxActive = (events: readonly TaskStreamEvent[]): number => {
      let active = 0;
      let max = 0;
      for (const event of events) {
        if (event.type === "task.updated" && event.task.status === "running") {
          active += 1;
          max = Math.max(max, active);
        } else if (
          event.type === "task.completed" ||
          event.type === "task.failed" ||
          event.type === "task.canceled"
        ) {
          active -= 1;
        }
      }
      return max;
    };

    await h.waitFor((events) => runningIds(events).length >= 2);
    expect(runningIds(h.stream)).toEqual(ids.slice(0, 2));
    expect(h.driver.requests).toHaveLength(2);
    expect(maxActive(h.stream)).toBe(2);

    gates[0]?.open();
    await h.waitFor((events) => runningIds(events).length >= 3);
    expect(runningIds(h.stream)).toEqual(ids.slice(0, 3));
    gates[1]?.open();
    await h.waitFor((events) => runningIds(events).length >= 4);
    expect(runningIds(h.stream)).toEqual(ids.slice(0, 4));
    gates[2]?.open();
    await h.waitFor((events) => runningIds(events).length >= 5);
    expect(runningIds(h.stream)).toEqual(ids);
    gates[3]?.open();
    gates[4]?.open();
    await h.waitFor((events) => finalCount(events) >= 5);
    expect(maxActive(h.stream)).toBe(2);
    expect(h.driver.requests).toHaveLength(5);
    for (const [index, id] of ids.entries()) {
      expect(getTask(h.db, id)?.result).toBe(`result ${index}`);
    }
    await finish(h);
  });

  test("a custom concurrency caps running tasks and keeps FIFO order", async () => {
    const gates = Array.from({ length: 5 }, () => makeGate());
    const h = harness(
      gates.map((gate, index) => ({
        gate: gate.promise,
        events: toolCall("finish_task", { result: `custom ${index}` }),
      })),
      { concurrency: 3 },
    );
    const ids = Array.from({ length: 5 }, (_, index) => createTask(h, `Task ${index}`).id);
    const runningIds = (events: readonly TaskStreamEvent[]): string[] =>
      events.flatMap((event) =>
        event.type === "task.updated" && event.task.status === "running" ? [event.task.id] : [],
      );
    await h.waitFor((events) => runningIds(events).length >= 3);
    expect(runningIds(h.stream)).toEqual(ids.slice(0, 3));
    expect(h.driver.requests).toHaveLength(3);
    for (const gate of gates) gate.open();
    await h.waitFor(
      (events) =>
        events.filter(
          (event) =>
            event.type === "task.completed" || event.type === "task.failed" || event.type === "task.canceled",
        ).length >= 5,
    );
    expect(runningIds(h.stream)).toEqual(ids);
    expect(h.driver.requests).toHaveLength(5);
    await finish(h);
  });

  test("recover fails running tasks as interrupted, resumes queued tasks and leaves waiting_approval alone", async () => {
    const h = harness([{ events: toolCall("finish_task", { result: "resumed" }) }]);
    const running = insertTask(h.db, { botId: h.bot.id, chatId: null, title: "Was running", prompt: "P" });
    const claimed = claimNextQueuedTask(h.db);
    expect(claimed?.id).toBe(running.id);
    const queued = insertTask(h.db, { botId: h.bot.id, chatId: null, title: "Queued", prompt: "Q" });
    const waiting = insertTask(h.db, { botId: h.bot.id, chatId: null, title: "Waiting", prompt: "W" });
    h.db.run("UPDATE tasks SET status = 'waiting_approval' WHERE id = ?", [waiting.id]);

    h.runner.recover();

    const failed = getTask(h.db, running.id);
    expect(failed?.status).toBe("failed");
    expect(failed?.error).toEqual({
      code: "interrupted",
      message: "The server restarted while the task was running.",
    });
    expect(failed?.completedAt).not.toBeNull();
    expect(listTaskEvents(h.db, running.id, 10).map((event) => [event.type, event.message])).toEqual([
      ["created", ""],
      ["started", ""],
      ["failed", "The server restarted while the task was running."],
    ]);
    const failedEvent = h.stream.find(
      (event) => event.type === "task.failed" && event.task.id === running.id,
    );
    expect(failedEvent).toBeDefined();
    if (failedEvent?.type === "task.failed") {
      expect(failedEvent.task.error?.code).toBe("interrupted");
    }

    const queuedFinal = await h.waitFinal(queued.id);
    expect(queuedFinal.type).toBe("task.completed");
    expect(getTask(h.db, queued.id)?.result).toBe("resumed");
    expect(h.driver.requests).toHaveLength(1);
    expect(getTask(h.db, waiting.id)?.status).toBe("waiting_approval");
    expect(listTaskEvents(h.db, waiting.id, 10).map((event) => event.type)).toEqual(["created"]);
    await finish(h);
  });

  test("shutdown fails running tasks, keeps queued ones, refuses new tasks and closes events", async () => {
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
        { events: toolCall("finish_task", { result: "queued" }) },
      ],
      { concurrency: 1 },
    );
    const first = createTask(h, "First");
    await h.waitFor((events) =>
      events.some((event) => event.type === "task.updated" && event.task.id === first.id && event.task.status === "running"),
    );
    const second = createTask(h, "Second");
    const shutdown = h.runner.shutdown();
    expect(h.runner.shutdown()).toBe(shutdown);
    expectApiError(
      () => createTask(h, "Refused"),
      503,
      "shutting_down",
      "The server is shutting down.",
    );
    await shutdown;

    const firstFinal = await h.waitFinal(first.id);
    expect(firstFinal.type).toBe("task.failed");
    if (firstFinal.type === "task.failed") {
      expect(firstFinal.task.error).toEqual({
        code: "interrupted",
        message: "The server stopped while the task was running.",
      });
    }
    expect(getTask(h.db, first.id)?.status).toBe("failed");
    expect(getTask(h.db, second.id)?.status).toBe("queued");
    expect(h.driver.requests).toHaveLength(1);

    let closedNow = false;
    h.events.subscribe(
      {},
      {
        onEvent: () => {},
        onClose: () => {
          closedNow = true;
        },
      },
    );
    expect(closedNow).toBe(true);

    gate.open();
    await driverEnd.promise;
    await Promise.resolve();
    expect(getTask(h.db, first.id)?.status).toBe("failed");
    expect(getTask(h.db, second.id)?.status).toBe("queued");
    h.db.close();
  });

  test("a background task writes a page with the task's chat id and with null when it has no chat", async () => {
    const h = harness([
      { events: toolCall("write_page", { title: "Task page", content: "body" }) },
      { events: toolCall("finish_task", { result: "done" }) },
    ]);
    const task = createTask(h);
    const final = await h.waitFinal(task.id);
    expect(final.type).toBe("task.completed");
    expect(h.driver.requests).toHaveLength(2);
    const toolResult = h.driver.requests[1]?.messages.at(-1);
    expect(toolResult?.role).toBe("tool");
    let pageId = "";
    if (toolResult?.role === "tool") {
      const parsed = JSON.parse(toolResult.output) as { saved: { id: string } };
      pageId = parsed.saved.id;
    }
    const page = getPage(h.db, pageId);
    expect(page).toMatchObject({
      botId: h.bot.id,
      chatId: h.chat.id,
      title: "Task page",
      content: "body",
      version: 1,
    });
    expect(getPageRevision(h.db, pageId, 1)?.author).toBe("assistant");
    await finish(h);

    const noChat = harness([
      { events: toolCall("write_page", { title: "No chat page", content: "body" }) },
      { events: toolCall("finish_task", { result: "done" }) },
    ]);
    const noChatTask = noChat.runner.create({
      botId: noChat.bot.id,
      chatId: null,
      title: "No chat task",
      prompt: "P",
    });
    const noChatFinal = await noChat.waitFinal(noChatTask.id);
    expect(noChatFinal.type).toBe("task.completed");
    const noChatResult = noChat.driver.requests[1]?.messages.at(-1);
    let noChatPageId = "";
    if (noChatResult?.role === "tool") {
      noChatPageId = (JSON.parse(noChatResult.output) as { saved: { id: string } }).saved.id;
    }
    expect(getPage(noChat.db, noChatPageId)?.chatId).toBeNull();
    await finish(noChat);

    const deletedChat = harness([
      { events: toolCall("write_page", { title: "Deleted chat page", content: "body" }) },
      { events: toolCall("finish_task", { result: "done" }) },
    ]);
    const deletedChatTask = createTask(deletedChat);
    deletedChat.db.run("DELETE FROM chats WHERE id = ?", [deletedChat.chat.id]);
    const deletedFinal = await deletedChat.waitFinal(deletedChatTask.id);
    expect(deletedFinal.type).toBe("task.completed");
    const deletedResult = deletedChat.driver.requests[1]?.messages.at(-1);
    let deletedPageId = "";
    if (deletedResult?.role === "tool") {
      deletedPageId = (JSON.parse(deletedResult.output) as { saved: { id: string } }).saved.id;
    }
    expect(getPage(deletedChat.db, deletedPageId)?.chatId).toBeNull();
    await finish(deletedChat);
  });
});

describe("TaskEvents", () => {
  function taskItem(overrides: Partial<TaskListItem> = {}): TaskListItem {
    return {
      id: "task_a",
      botId: "bot_1",
      chatId: "chat_1",
      routineId: null,
      title: "T",
      status: "running",
      summary: null,
      error: null,
      createdAt: "2024-01-01T00:00:00.000Z",
      updatedAt: "2024-01-01T00:00:00.000Z",
      startedAt: "2024-01-01T00:00:00.000Z",
      completedAt: null,
      ...overrides,
    };
  }

  test("filters by taskId, botId and chatId for task and progress events", () => {
    const events = new TaskEvents();
    const createdAt = "2024-01-01T00:00:00.000Z";
    const a = taskItem();
    const b = taskItem({ id: "task_b", botId: "bot_2", chatId: "chat_2", status: "completed" });
    const all: TaskStreamEvent[] = [
      { type: "task.created", task: a },
      {
        type: "task.progress",
        taskId: "task_a",
        botId: "bot_1",
        chatId: "chat_1",
        event: { id: 1, taskId: "task_a", type: "progress", message: "hi", createdAt },
      },
      { type: "task.completed", task: b },
    ];
    const collect = (filter: { taskId?: string; botId?: string; chatId?: string }): TaskStreamEvent[] => {
      const got: TaskStreamEvent[] = [];
      const unsubscribe = events.subscribe(filter, { onEvent: (event) => got.push(event), onClose: () => {} });
      for (const event of all) events.emit(event);
      unsubscribe();
      return got;
    };
    expect(collect({ taskId: "task_a" }).map((event) => event.type)).toEqual(["task.created", "task.progress"]);
    expect(collect({ botId: "bot_1" }).map((event) => event.type)).toEqual(["task.created", "task.progress"]);
    expect(collect({ chatId: "chat_2" }).map((event) => event.type)).toEqual(["task.completed"]);
    expect(collect({ taskId: "task_a", botId: "bot_2" })).toEqual([]);
    expect(collect({}).map((event) => event.type)).toEqual(["task.created", "task.progress", "task.completed"]);
  });

  test("throwing listeners and unsubscribing during emit are safe", () => {
    const events = new TaskEvents();
    const item = taskItem();
    const calls: string[] = [];
    events.subscribe(
      {},
      {
        onEvent: () => {
          calls.push("thrower");
          throw new Error("broken listener");
        },
        onClose: () => {},
      },
    );
    const secondGot: string[] = [];
    const unsubscribeSecond = events.subscribe(
      {},
      {
        onEvent: (event) => {
          calls.push("second");
          secondGot.push(event.type);
        },
        onClose: () => {},
      },
    );
    let unsubscribeSelf: () => void = () => {};
    unsubscribeSelf = events.subscribe(
      {},
      {
        onEvent: () => {
          calls.push("self");
          unsubscribeSelf();
          unsubscribeSecond();
        },
        onClose: () => {},
      },
    );
    expect(() => events.emit({ type: "task.created", task: item })).not.toThrow();
    expect(calls).toEqual(["thrower", "second", "self"]);
    expect(secondGot).toEqual(["task.created"]);
    calls.length = 0;
    events.emit({ type: "task.updated", task: item });
    expect(calls).toEqual(["thrower"]);
  });

  test("close calls every onClose once, empties listeners and closes late subscribers at once", () => {
    const events = new TaskEvents();
    let firstCloses = 0;
    let secondCloses = 0;
    let received = 0;
    events.subscribe(
      {},
      {
        onEvent: () => {
          received += 1;
        },
        onClose: () => {
          firstCloses += 1;
        },
      },
    );
    events.subscribe(
      {},
      {
        onEvent: () => {
          received += 1;
        },
        onClose: () => {
          secondCloses += 1;
          throw new Error("close failed");
        },
      },
    );
    events.close();
    events.close();
    expect(firstCloses).toBe(1);
    expect(secondCloses).toBe(1);
    events.emit({ type: "task.created", task: taskItem() });
    expect(received).toBe(0);
    let lateCloses = 0;
    events.subscribe(
      {},
      {
        onEvent: () => {
          received += 1;
        },
        onClose: () => {
          lateCloses += 1;
        },
      },
    );
    expect(lateCloses).toBe(1);
    events.emit({ type: "task.created", task: taskItem() });
    expect(received).toBe(0);
  });
});

describe("TaskRunner tool call extra data", () => {
  test("keeps extra data on the running transcript and not in stored task output", async () => {
    const extra = { sig: "task-extra-marker" };
    const h = harness([
      {
        events: [
          { type: "tool_call_start", index: 0, id: "call_0", name: "report_progress" },
          { type: "tool_call_delta", index: 0, argumentsDelta: '{"text":"halfway"}' },
          { type: "tool_call_end", index: 0, extra },
          { type: "finish", reason: "tool_calls" },
        ],
      },
      { events: toolCall("finish_task", { result: "done" }, 0, "call_1") },
    ]);
    const task = createTask(h);
    const final = await h.waitFinal(task.id);
    expect(final.type).toBe("task.completed");

    const transcript = h.driver.requests[1]?.messages ?? [];
    const assistant = transcript.find((message) => message.role === "assistant");
    expect(assistant?.role).toBe("assistant");
    if (assistant?.role === "assistant") {
      expect(assistant.toolCalls[0]?.extra).toEqual(extra);
    }
    expect(JSON.stringify(h.stream)).not.toContain("task-extra-marker");
    expect(JSON.stringify(getTask(h.db, task.id))).not.toContain("task-extra-marker");
    const blocks = h.db.query<{ data: string }, []>("SELECT data FROM message_blocks").all();
    expect(blocks).toEqual([]);
    await finish(h);
  });
});
