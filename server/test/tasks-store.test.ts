import { describe, expect, test } from "bun:test";
import { openDatabase } from "../src/db/database.ts";
import {
  cutTaskText,
  parseTaskPrompt,
  parseTaskTitle,
  TASK_STATUSES,
} from "../src/domain/tasks.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import {
  addTaskProgress,
  cancelTask,
  claimNextQueuedTask,
  completeTask,
  countUnfinishedTasks,
  failRunningTasks,
  failTask,
  getTask,
  insertTask,
  listTaskEvents,
  listTaskProgressMessages,
  listTasks,
  removeTask,
} from "../src/store/tasks.ts";

function setup() {
  const db = openDatabase(":memory:");
  const bot = insertBot(db, { name: "Bot", instructions: "", provider: "mock", model: "m" });
  const other = insertBot(db, { name: "Other", instructions: "", provider: "mock", model: "m" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
  return { db, bot, other, chat };
}

describe("task domain helpers", () => {
  test("statuses, parsers and the cut helper behave as documented", () => {
    expect(TASK_STATUSES).toEqual([
      "queued",
      "running",
      "waiting_approval",
      "completed",
      "failed",
      "canceled",
    ]);
    expect(parseTaskTitle("  Title  ")).toEqual({ ok: true, value: "Title" });
    expect(parseTaskTitle("   ").ok).toBe(false);
    expect(parseTaskTitle(5).ok).toBe(false);
    expect(parseTaskTitle("a".repeat(201)).ok).toBe(false);
    const badTitle = parseTaskTitle(5);
    if (!badTitle.ok) expect(badTitle.reason).toContain("title");
    expect(parseTaskPrompt("  Do it  ")).toEqual({ ok: true, value: "Do it" });
    expect(parseTaskPrompt("a".repeat(32_001)).ok).toBe(false);
    const badPrompt = parseTaskPrompt(null);
    if (!badPrompt.ok) expect(badPrompt.reason).toContain("prompt");
    expect(parseTaskTitle("bad\uD800")).toEqual({ ok: true, value: "bad\uFFFD" });
    expect(cutTaskText("short", 10)).toBe("short");
    const cut = cutTaskText("a".repeat(20), 10);
    expect(cut).toBe(`${"a".repeat(10)}… [cut]`);
    // A high surrogate just before the limit is dropped instead of split.
    const pair = `${"a".repeat(9)}\u{1F600}tail`;
    const cutPair = cutTaskText(pair, 10);
    expect(cutPair).toBe(`${"a".repeat(9)}… [cut]`);
    expect(cutPair.isWellFormed()).toBe(true);
  });
});

describe("tasks store", () => {
  test("insert creates a queued task and its created event", () => {
    const { db, bot, chat } = setup();
    const task = insertTask(db, { botId: bot.id, chatId: chat.id, title: "T", prompt: "P" });
    expect(task).toMatchObject({
      botId: bot.id,
      chatId: chat.id,
      title: "T",
      prompt: "P",
      status: "queued",
      summary: null,
      result: null,
      error: null,
      startedAt: null,
      completedAt: null,
    });
    expect(task.createdAt).toBe(task.updatedAt);
    expect(getTask(db, task.id)).toEqual(task);
    expect(listTaskEvents(db, task.id, 10)).toEqual([
      { id: expect.any(Number), taskId: task.id, type: "created", message: "", createdAt: task.createdAt },
    ]);
    const noChat = insertTask(db, { botId: bot.id, chatId: null, title: "No chat", prompt: "P" });
    expect(noChat.chatId).toBeNull();
    db.close();
  });

  test("list returns newest first, filters, limits and omits prompt and result", () => {
    const { db, bot, other, chat } = setup();
    const first = insertTask(db, { botId: bot.id, chatId: chat.id, title: "First", prompt: "secret prompt" });
    db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-01T00:00:00.000Z", first.id]);
    const second = insertTask(db, { botId: bot.id, chatId: null, title: "Second", prompt: "P2" });
    db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-02T00:00:00.000Z", second.id]);
    const third = insertTask(db, { botId: other.id, chatId: null, title: "Third", prompt: "P3" });
    db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-03T00:00:00.000Z", third.id]);

    const all = listTasks(db, { limit: 10 });
    expect(all.map((task) => task.id)).toEqual([third.id, second.id, first.id]);
    for (const item of all) {
      expect("prompt" in item).toBe(false);
      expect("result" in item).toBe(false);
    }
    expect(listTasks(db, { botId: bot.id, limit: 10 }).map((task) => task.id)).toEqual([second.id, first.id]);
    expect(listTasks(db, { chatId: chat.id, limit: 10 }).map((task) => task.id)).toEqual([first.id]);
    expect(listTasks(db, { status: "queued", limit: 10 })).toHaveLength(3);
    expect(listTasks(db, { status: "running", limit: 10 })).toEqual([]);
    expect(listTasks(db, { limit: 1 }).map((task) => task.id)).toEqual([third.id]);
    expect(listTasks(db, { status: "running", botId: bot.id, chatId: chat.id, limit: 10 })).toEqual([]);
    db.close();
  });

  test("claim takes the oldest queued task and writes a started event", () => {
    const { db, bot } = setup();
    const older = insertTask(db, { botId: bot.id, chatId: null, title: "Older", prompt: "P" });
    db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-01T00:00:00.000Z", older.id]);
    const newer = insertTask(db, { botId: bot.id, chatId: null, title: "Newer", prompt: "P" });
    db.run("UPDATE tasks SET created_at = ? WHERE id = ?", ["2024-01-02T00:00:00.000Z", newer.id]);

    const claimed = claimNextQueuedTask(db);
    expect(claimed?.id).toBe(older.id);
    expect(claimed?.status).toBe("running");
    expect(claimed?.startedAt).not.toBeNull();
    expect(claimed?.updatedAt).toBe(claimed?.startedAt ?? "missing");
    const events = listTaskEvents(db, older.id, 10);
    expect(events.map((event) => event.type)).toEqual(["created", "started"]);
    expect(claimNextQueuedTask(db)?.id).toBe(newer.id);
    expect(claimNextQueuedTask(db)).toBeNull();
    db.close();
  });

  test("progress only works while running and bumps updated_at", () => {
    const { db, bot } = setup();
    const task = insertTask(db, { botId: bot.id, chatId: null, title: "T", prompt: "P" });
    expect(addTaskProgress(db, task.id, "too early")).toBeNull();
    const running = claimNextQueuedTask(db);
    expect(running).not.toBeNull();
    db.run("UPDATE tasks SET updated_at = ? WHERE id = ?", ["2000-01-01T00:00:00.000Z", task.id]);
    const event = addTaskProgress(db, task.id, "halfway");
    expect(event).toMatchObject({ taskId: task.id, type: "progress", message: "halfway" });
    const after = getTask(db, task.id);
    expect(after?.updatedAt).not.toBe("2000-01-01T00:00:00.000Z");
    expect(listTaskEvents(db, task.id, 10).map((row) => row.type)).toEqual(["created", "started", "progress"]);

    completeTask(db, task.id, { summary: "Done", result: "All done" });
    expect(addTaskProgress(db, task.id, "too late")).toBeNull();
    expect(listTaskEvents(db, task.id, 10).map((row) => row.type)).toEqual([
      "created",
      "started",
      "progress",
      "completed",
    ]);
    db.close();
  });

  test("complete, fail and cancel guard the current status and store events", () => {
    const { db, bot } = setup();
    const done = insertTask(db, { botId: bot.id, chatId: null, title: "Done", prompt: "P" });
    claimNextQueuedTask(db);
    expect(completeTask(db, done.id, { summary: "Summarized", result: "Full result" })).toMatchObject({
      status: "completed",
      summary: "Summarized",
      result: "Full result",
      error: null,
    });
    const completed = getTask(db, done.id);
    expect(completed?.completedAt).not.toBeNull();
    expect(completeTask(db, done.id, { summary: "Again", result: "Again" })).toBeNull();
    expect(failTask(db, done.id, "x", "y")).toBeNull();
    expect(cancelTask(db, done.id)).toBeNull();
    const completedEvents = listTaskEvents(db, done.id, 10);
    expect(completedEvents.map((event) => event.type)).toEqual(["created", "started", "completed"]);
    expect(completedEvents[2]?.message).toBe("Summarized");

    const failed = insertTask(db, { botId: bot.id, chatId: null, title: "Fail", prompt: "P" });
    claimNextQueuedTask(db);
    const failedTask = failTask(db, failed.id, "provider_timeout", "The provider timed out.");
    expect(failedTask).toMatchObject({
      status: "failed",
      error: { code: "provider_timeout", message: "The provider timed out." },
    });
    expect(failedTask?.completedAt).not.toBeNull();
    expect(listTaskEvents(db, failed.id, 10).map((event) => [event.type, event.message])).toEqual([
      ["created", ""],
      ["started", ""],
      ["failed", "The provider timed out."],
    ]);
    expect(failTask(db, failed.id, "again", "again")).toBeNull();

    const queued = insertTask(db, { botId: bot.id, chatId: null, title: "Queued", prompt: "P" });
    expect(cancelTask(db, queued.id)).toMatchObject({ status: "canceled" });
    expect(getTask(db, queued.id)?.completedAt).not.toBeNull();
    expect(cancelTask(db, queued.id)).toBeNull();
    expect(listTaskEvents(db, queued.id, 10).map((event) => [event.type, event.message])).toEqual([
      ["created", ""],
      ["canceled", ""],
    ]);

    const waiting = insertTask(db, { botId: bot.id, chatId: null, title: "Waiting", prompt: "P" });
    db.run("UPDATE tasks SET status = 'waiting_approval' WHERE id = ?", [waiting.id]);
    const waitingCount = countUnfinishedTasks(db, bot.id);
    expect(waitingCount).toBe(1);
    expect(cancelTask(db, waiting.id)?.status).toBe("canceled");
    expect(countUnfinishedTasks(db, bot.id)).toBe(0);
    db.close();
  });

  test("countUnfinishedTasks only counts unfinished tasks of one bot", () => {
    const { db, bot, other } = setup();
    const a = insertTask(db, { botId: bot.id, chatId: null, title: "A", prompt: "P" });
    insertTask(db, { botId: bot.id, chatId: null, title: "B", prompt: "P" });
    const c = insertTask(db, { botId: other.id, chatId: null, title: "C", prompt: "P" });
    expect(countUnfinishedTasks(db, bot.id)).toBe(2);
    expect(countUnfinishedTasks(db, other.id)).toBe(1);
    claimNextQueuedTask(db);
    expect(countUnfinishedTasks(db, bot.id)).toBe(2);
    completeTask(db, a.id, { summary: "s", result: "r" });
    expect(countUnfinishedTasks(db, bot.id)).toBe(1);
    cancelTask(db, c.id);
    expect(countUnfinishedTasks(db, other.id)).toBe(0);
    db.close();
  });

  test("failRunningTasks fails every running task and leaves the others", () => {
    const { db, bot } = setup();
    const first = insertTask(db, { botId: bot.id, chatId: null, title: "1", prompt: "P" });
    const second = insertTask(db, { botId: bot.id, chatId: null, title: "2", prompt: "P" });
    claimNextQueuedTask(db);
    claimNextQueuedTask(db);
    const waiting = insertTask(db, { botId: bot.id, chatId: null, title: "3", prompt: "P" });
    db.run("UPDATE tasks SET status = 'waiting_approval' WHERE id = ?", [waiting.id]);
    const failed = failRunningTasks(db, "interrupted", "Gone.");
    expect(failed.map((task) => task.id).sort()).toEqual([first.id, second.id].sort());
    for (const task of failed) {
      expect(task.status).toBe("failed");
      expect(task.error?.code).toBe("interrupted");
      expect(listTaskEvents(db, task.id, 10).at(-1)).toMatchObject({ type: "failed", message: "Gone." });
    }
    expect(getTask(db, waiting.id)?.status).toBe("waiting_approval");
    expect(failRunningTasks(db, "interrupted", "Gone.")).toEqual([]);
    db.close();
  });

  test("remove deletes only finished tasks and listTaskEvents returns newest ascending", () => {
    const { db, bot } = setup();
    const queued = insertTask(db, { botId: bot.id, chatId: null, title: "Q", prompt: "P" });
    expect(removeTask(db, queued.id)).toBe(false);
    expect(getTask(db, queued.id)).not.toBeNull();
    claimNextQueuedTask(db);
    completeTask(db, queued.id, { summary: "S", result: "R" });
    expect(removeTask(db, queued.id)).toBe(true);
    expect(getTask(db, queued.id)).toBeNull();
    expect(listTaskEvents(db, queued.id, 10)).toEqual([]);
    expect(removeTask(db, queued.id)).toBe(false);

    const many = insertTask(db, { botId: bot.id, chatId: null, title: "Many", prompt: "P" });
    claimNextQueuedTask(db);
    for (let i = 1; i <= 5; i++) addTaskProgress(db, many.id, `step ${i}`);
    const newest = listTaskEvents(db, many.id, 3);
    expect(newest.map((event) => event.message)).toEqual(["step 3", "step 4", "step 5"]);
    expect(newest.map((event) => event.id)).toEqual(newest.map((event) => event.id).sort((a, b) => a - b));
    expect(listTaskProgressMessages(db, many.id, 3)).toEqual(["step 3", "step 4", "step 5"]);
    db.close();
  });
});
