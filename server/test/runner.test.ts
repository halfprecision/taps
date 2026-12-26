import { describe, expect, spyOn, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { openDatabase } from "../src/db/database.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { ProviderError } from "../src/providers/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { getMessage, listMessagePage } from "../src/store/messages.ts";
import { getTurn, insertTurn } from "../src/store/turns.ts";
import { insertMessage } from "../src/store/messages.ts";
import type { TurnEvent } from "../src/turns/events.ts";
import { TurnRunner } from "../src/turns/runner.ts";
import { MockDriver, sendMessageCall, sendMessageCallFragmented, textThenFinish, unknownToolCall, type MockCall } from "./support/mock-driver.ts";

interface Harness {
  readonly db: Database;
  readonly driver: MockDriver;
  readonly runner: TurnRunner;
  readonly bot: Bot;
  readonly chat: Chat;
}

function harness(calls: readonly MockCall[], providerId = "mock"): Harness {
  const db = openDatabase(":memory:");
  const driver = new MockDriver(calls, providerId);
  const runner = new TurnRunner({ db, providers: new ProviderRegistry([driver]) });
  const bot = insertBot(db, { name: "Testbot", instructions: "Be brief.", provider: providerId, model: "test-model" });
  const chat = insertChat(db, { botId: bot.id, title: "" });
  return { db, driver, runner, bot, chat };
}

interface Collector {
  readonly events: TurnEvent[];
  readonly emit: (event: TurnEvent) => void;
  readonly finished: Promise<void>;
}

function collector(): Collector {
  const events: TurnEvent[] = [];
  let resolveFinished: () => void = () => {};
  const finished = new Promise<void>((resolve) => {
    resolveFinished = resolve;
  });
  return {
    events,
    finished,
    emit: (event) => {
      events.push(event);
      if (event.type === "turn.completed" || event.type === "turn.failed") resolveFinished();
    },
  };
}

function eventTypes(events: readonly TurnEvent[]): string[] {
  return events.map((event) => event.type);
}

function startTurn(h: Harness, c: Collector, text = "hi", signal?: AbortSignal): void {
  h.runner.start({
    chat: h.chat,
    bot: h.bot,
    text,
    signal: signal ?? new AbortController().signal,
    emit: c.emit,
  });
}

describe("TurnRunner", () => {
  test("a normal reply streams and stores one assistant message", async () => {
    const h = harness([{ events: sendMessageCallFragmented("hello there", 4) }]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    expect(eventTypes(c.events)).toEqual([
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
    const started = c.events[0];
    expect(started?.type).toBe("turn.started");
    if (started?.type === "turn.started") {
      expect(started.chatId).toBe(h.chat.id);
      expect(started.message.role).toBe("user");
      expect(started.message.blocks).toEqual([{ type: "text", text: "hi" }]);
      expect(started.message.turn).toEqual({ id: started.turnId, status: "running", error: null });
    }
    const completed = c.events[c.events.length - 2];
    if (completed?.type === "message.completed") {
      expect(completed.message.status).toBe("complete");
      expect(completed.message.blocks).toEqual([{ type: "text", text: "hello there" }]);
    } else {
      throw new Error("expected message.completed");
    }

    const turn = getTurn(h.db, started?.type === "turn.started" ? started.turnId : "");
    expect(turn?.status).toBe("completed");
    const page = listMessagePage(h.db, h.chat.id, { limit: 50, before: null });
    expect(page.messages.map((m) => [m.role, m.status])).toEqual([
      ["user", "complete"],
      ["assistant", "complete"],
    ]);
    expect(page.messages[1]?.blocks).toEqual([{ type: "text", text: "hello there" }]);
    h.db.close();
  });

  test("two send_message calls in one reply become two messages", async () => {
    const h = harness([
      {
        events: [
          { type: "tool_call_start", index: 0, id: "a", name: "send_message" },
          { type: "tool_call_start", index: 1, id: "b", name: "send_message" },
          { type: "tool_call_delta", index: 0, argumentsDelta: "{\"text\":\"one\"}" },
          { type: "tool_call_delta", index: 1, argumentsDelta: "{\"text\":\"two\"}" },
          { type: "tool_call_end", index: 0 },
          { type: "tool_call_end", index: 1 },
          { type: "finish", reason: "tool_calls" },
        ],
      },
    ]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    const page = listMessagePage(h.db, h.chat.id, { limit: 50, before: null });
    expect(page.messages.map((m) => m.role)).toEqual(["user", "assistant", "assistant"]);
    expect(page.messages[1]?.blocks).toEqual([{ type: "text", text: "one" }]);
    expect(page.messages[2]?.blocks).toEqual([{ type: "text", text: "two" }]);
    expect(page.messages[1]?.seq).toBe(2);
    expect(page.messages[2]?.seq).toBe(3);
    expect(c.events.filter((e) => e.type === "message.completed")).toHaveLength(2);
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    h.db.close();
  });

  test("private text stays private: not in events, not in the database", async () => {
    const h = harness([
      {
        events: [
          { type: "text_delta", text: "secret working text" },
          ...sendMessageCall("visible reply"),
        ],
      },
    ]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    const serialized = JSON.stringify(c.events);
    expect(serialized).not.toContain("secret working text");
    const rows = h.db.query<{ data: string }, []>("SELECT data FROM message_blocks").all();
    for (const row of rows) {
      expect(row.data).not.toContain("secret working text");
    }
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    h.db.close();
  });

  test("no calls nudges once, then a reply completes the turn", async () => {
    const h = harness([{ events: textThenFinish("thinking out loud") }, { events: sendMessageCall("hello") }]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    expect(h.driver.requests).toHaveLength(2);
    const second = h.driver.requests[1];
    const lastTwo = second?.messages.slice(-2);
    expect(lastTwo?.[0]).toEqual({ role: "assistant", text: "thinking out loud", toolCalls: [] });
    expect(lastTwo?.[1]?.role).toBe("user");
    expect(JSON.stringify(lastTwo?.[1])).toContain("send_message");
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    // The private text was never stored.
    const rows = h.db.query<{ data: string }, []>("SELECT data FROM message_blocks").all();
    for (const row of rows) {
      expect(row.data).not.toContain("thinking out loud");
    }
    h.db.close();
  });

  test("no calls twice fails with no_reply", async () => {
    const h = harness([{ events: textThenFinish("") }]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    expect(h.driver.requests).toHaveLength(2);
    const last = c.events[c.events.length - 1];
    expect(last).toMatchObject({ type: "turn.failed", error: { code: "no_reply" } });
    const turn = getTurn(h.db, last?.type === "turn.failed" ? last.turnId : "");
    expect(turn?.status).toBe("failed");
    expect(turn?.errorCode).toBe("no_reply");
    h.db.close();
  });

  test("an unknown tool is recorded internally and the model retries", async () => {
    const h = harness([{ events: unknownToolCall("dance", "{\"steps\":2}") }, { events: sendMessageCall("ok") }]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    expect(h.driver.requests).toHaveLength(2);
    const secondMessages = h.driver.requests[1]?.messages ?? [];
    const toolResult = secondMessages[secondMessages.length - 1];
    expect(toolResult).toEqual({ role: "tool", callId: "call_0", output: 'error: unknown tool "dance"' });

    // The internal message is stored but not visible.
    const internal = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
      .all();
    expect(internal).toHaveLength(1);
    const internalMessage = getMessage(h.db, internal[0]?.id ?? "");
    expect(internalMessage?.status).toBe("complete");
    expect(internalMessage?.blocks).toEqual([
      { type: "tool_call", callId: "call_0", name: "dance", arguments: { steps: 2 } },
      { type: "tool_result", callId: "call_0", name: "dance", ok: false, output: 'error: unknown tool "dance"' },
    ]);
    const visible = listMessagePage(h.db, h.chat.id, { limit: 50, before: null });
    expect(visible.messages.every((m) => m.visibility === "visible")).toBe(true);
    expect(c.events.some((e) => JSON.stringify(e).includes("dance"))).toBe(false);
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    h.db.close();
  });

  test("invalid arguments fail the message and the model retries", async () => {
    const h = harness([
      {
        events: [
          { type: "tool_call_start", index: 0, id: "a", name: "send_message" },
          { type: "tool_call_delta", index: 0, argumentsDelta: "{\"text\":\"hel" },
          { type: "tool_call_end", index: 0 },
          { type: "finish", reason: "tool_calls" },
        ],
      },
      { events: sendMessageCall("hello") },
    ]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    const failed = c.events.find((e) => e.type === "message.failed");
    expect(failed).toMatchObject({ type: "message.failed", error: { code: "invalid_tool_call" } });
    if (failed?.type === "message.failed") {
      expect(failed.message.status).toBe("failed");
      expect(failed.message.blocks).toEqual([{ type: "text", text: "hel" }]);
    }
    // The model got the reason as a tool result.
    const secondMessages = h.driver.requests[1]?.messages ?? [];
    const toolResult = secondMessages[secondMessages.length - 1];
    expect(toolResult?.role).toBe("tool");
    expect(JSON.stringify(toolResult)).toContain("error:");
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    h.db.close();
  });

  test("a length finish with no calls fails with output_truncated", async () => {
    const h = harness([{ events: textThenFinish("partial", "length") }]);
    const c = collector();
    startTurn(h, c);
    await c.finished;
    expect(c.events[c.events.length - 1]).toMatchObject({ type: "turn.failed", error: { code: "output_truncated" } });
    h.db.close();
  });

  test("a length finish with an unfinished call fails with output_truncated", async () => {
    const h = harness([
      {
        events: [
          { type: "tool_call_start", index: 0, id: "a", name: "send_message" },
          { type: "tool_call_delta", index: 0, argumentsDelta: "{\"text\":\"hel" },
          { type: "finish", reason: "length" },
        ],
      },
    ]);
    const c = collector();
    startTurn(h, c);
    await c.finished;
    expect(c.events[c.events.length - 1]).toMatchObject({ type: "turn.failed", error: { code: "output_truncated" } });
    // The streaming message was failed with its partial text.
    const failed = c.events.find((e) => e.type === "message.failed");
    expect(failed).toMatchObject({ type: "message.failed" });
    h.db.close();
  });

  test("content_filter fails the turn", async () => {
    const h = harness([{ events: textThenFinish("", "content_filter") }]);
    const c = collector();
    startTurn(h, c);
    await c.finished;
    expect(c.events[c.events.length - 1]).toMatchObject({ type: "turn.failed", error: { code: "content_filtered" } });
    h.db.close();
  });

  test("unknown tools every step hit the step limit", async () => {
    const h = harness([{ events: unknownToolCall("loop", "{}") }]);
    const c = collector();
    startTurn(h, c);
    await c.finished;
    expect(h.driver.requests).toHaveLength(8);
    expect(c.events[c.events.length - 1]).toMatchObject({ type: "turn.failed", error: { code: "step_limit" } });
    h.db.close();
  });

  test("a provider error mid-message fails the turn and keeps the partial text", async () => {
    const h = harness([
      {
        events: [
          { type: "tool_call_start", index: 0, id: "a", name: "send_message" },
          { type: "tool_call_delta", index: 0, argumentsDelta: "{\"text\":\"hel" },
        ],
        error: new ProviderError("provider_unavailable", "The provider is unavailable (HTTP 503)."),
      },
    ]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    const last = c.events[c.events.length - 1];
    expect(last).toMatchObject({
      type: "turn.failed",
      error: { code: "provider_unavailable", message: "The provider is unavailable (HTTP 503)." },
    });
    const failed = c.events.find((e) => e.type === "message.failed");
    if (failed?.type === "message.failed") {
      expect(failed.message.status).toBe("failed");
      expect(failed.message.blocks).toEqual([{ type: "text", text: "hel" }]);
    } else {
      throw new Error("expected message.failed");
    }
    const turn = getTurn(h.db, last?.type === "turn.failed" ? last.turnId : "");
    expect(turn?.status).toBe("failed");
    expect(turn?.errorCode).toBe("provider_unavailable");
    h.db.close();
  });

  test("an unregistered provider fails the turn with provider_not_configured", async () => {
    const h = harness([], "mock");
    const stranger = insertBot(h.db, { name: "S", instructions: "", provider: "nope", model: "m" });
    const c = collector();
    h.runner.start({ chat: h.chat, bot: stranger, text: "hi", signal: new AbortController().signal, emit: c.emit });
    await c.finished;
    expect(c.events.map((e) => e.type)).toEqual(["turn.started", "turn.failed"]);
    expect(c.events[1]).toMatchObject({ type: "turn.failed", error: { code: "provider_not_configured" } });
    h.db.close();
  });

  test("a second turn in the same chat is refused with 409 before storing anything", async () => {
    let openGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      openGate = resolve;
    });
    const h = harness([{ gate, events: sendMessageCall("done") }]);
    const c1 = collector();
    startTurn(h, c1);

    const countBefore = h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM messages").get()?.n;
    const c2 = collector();
    expect(() => startTurn(h, c2, "again")).toThrow(/already running/);
    expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM messages").get()?.n).toBe(countBefore);

    openGate();
    await c1.finished;
    expect(c1.events[c1.events.length - 1]?.type).toBe("turn.completed");
    h.db.close();
  });

  test("abort stops the turn even when the driver ignores its signal, with no writes afterwards", async () => {
    let openGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      openGate = resolve;
    });
    const h = harness([{ gate, ignoreSignal: true, events: sendMessageCall("late reply") }]);
    const controller = new AbortController();
    const c = collector();
    startTurn(h, c, "hi", controller.signal);

    controller.abort();
    await c.finished;
    const last = c.events[c.events.length - 1];
    expect(last).toMatchObject({ type: "turn.failed", error: { code: "aborted" } });
    const turnId = last?.type === "turn.failed" ? last.turnId : "";
    expect(getTurn(h.db, turnId)?.status).toBe("aborted");

    // The driver ignores the signal and delivers events late; nothing may be written.
    const messagesBefore = h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM messages").get()?.n;
    const blocksBefore = h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM message_blocks").get()?.n;
    openGate();
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM messages").get()?.n).toBe(messagesBefore);
    expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM message_blocks").get()?.n).toBe(blocksBefore);
    expect(getTurn(h.db, turnId)?.status).toBe("aborted");
    h.db.close();
  });

  test("abort mid-message stores the partial text as aborted", async () => {
    let openGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      openGate = resolve;
    });
    const h = harness([
      {
        gate,
        gateAfter: true,
        events: [
          { type: "tool_call_start", index: 0, id: "a", name: "send_message" },
          { type: "tool_call_delta", index: 0, argumentsDelta: "{\"text\":\"partial" },
        ],
      },
    ]);
    const controller = new AbortController();
    const c = collector();
    startTurn(h, c, "hi", controller.signal);
    // Let the first events flow, then abort while the driver is gated.
    await new Promise((resolve) => setTimeout(resolve, 20));
    controller.abort();
    await c.finished;
    openGate();

    const failed = c.events.find((e) => e.type === "message.failed");
    if (failed?.type === "message.failed") {
      expect(failed.message.status).toBe("aborted");
      expect(failed.message.blocks).toEqual([{ type: "text", text: "partial" }]);
      expect(failed.error.code).toBe("aborted");
    } else {
      throw new Error("expected message.failed");
    }
    expect(c.events[c.events.length - 1]).toMatchObject({ type: "turn.failed", error: { code: "aborted" } });
    h.db.close();
  });

  test("the second turn sends the visible history to the driver", async () => {
    const h = harness([{ events: sendMessageCall("hello") }, { events: sendMessageCall("again") }]);
    const c1 = collector();
    startTurn(h, c1, "hi");
    await c1.finished;
    const c2 = collector();
    startTurn(h, c2, "second question");
    await c2.finished;

    expect(h.driver.requests).toHaveLength(2);
    const messages = h.driver.requests[1]?.messages ?? [];
    expect(messages[0]).toEqual({ role: "user", text: "hi" });
    const assistant = messages[1];
    expect(assistant?.role).toBe("assistant");
    let assistantCallId = "";
    if (assistant?.role === "assistant") {
      expect(assistant.text).toBe("");
      expect(assistant.toolCalls).toHaveLength(1);
      expect(assistant.toolCalls[0]?.name).toBe("send_message");
      expect(assistant.toolCalls[0]?.arguments).toBe("{\"text\":\"hello\"}");
      assistantCallId = assistant.toolCalls[0]?.id ?? "";
    }
    expect(messages[2]).toEqual({ role: "tool", callId: assistantCallId, output: "sent" });
    expect(messages[3]).toEqual({ role: "user", text: "second question" });
    // The system prompt carries the instructions and the bot name.
    const system = h.driver.requests[1]?.system ?? "";
    expect(system).toContain("Be brief.");
    expect(system).toContain("Testbot");
    expect(system).toContain("send_message");
    h.db.close();
  });

  test("recovery fails running turns and aborts their streaming messages", () => {
    const h = harness([]);
    const turn = insertTurn(h.db, { chatId: h.chat.id, provider: "mock", model: "m" });
    const streaming = insertMessage(h.db, {
      chatId: h.chat.id,
      turnId: turn.id,
      role: "assistant",
      visibility: "visible",
      status: "streaming",
      blocks: [{ type: "text", text: "" }],
    });
    const complete = insertMessage(h.db, {
      chatId: h.chat.id,
      turnId: turn.id,
      role: "user",
      visibility: "visible",
      status: "complete",
      blocks: [{ type: "text", text: "hi" }],
    });

    h.runner.recoverInterruptedTurns();

    const recovered = getTurn(h.db, turn.id);
    expect(recovered?.status).toBe("failed");
    expect(recovered?.errorCode).toBe("interrupted");
    expect(getMessage(h.db, streaming.id)?.status).toBe("aborted");
    expect(getMessage(h.db, complete.id)?.status).toBe("complete");
    h.db.close();
  });

  test("shutdown refuses new turns, aborts active ones and resolves", async () => {
    let openGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      openGate = resolve;
    });
    const h = harness([{ gate, ignoreSignal: true, events: sendMessageCall("late") }]);
    const c = collector();
    startTurn(h, c);

    const shutdown = h.runner.shutdown();
    expect(() => startTurn(h, collector(), "again")).toThrow(/shutting down/);
    await shutdown;
    expect(c.events[c.events.length - 1]).toMatchObject({ type: "turn.failed", error: { code: "aborted" } });
    openGate();
    h.db.close();
  });

  test("a throwing emit does not break the turn", async () => {
    const h = harness([{ events: sendMessageCall("hello") }]);
    const c = collector();
    const emit = (event: TurnEvent): void => {
      c.emit(event);
      throw new Error("listener broken");
    };
    h.runner.start({ chat: h.chat, bot: h.bot, text: "hi", signal: new AbortController().signal, emit });
    await c.finished;
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    const turn = h.db.query<{ status: string }, []>("SELECT status FROM turns").get();
    expect(turn?.status).toBe("completed");
    h.db.close();
  });

  test("a stream that ends without finish is a protocol error", async () => {
    const h = harness([
      {
        events: [
          { type: "tool_call_start", index: 0, id: "a", name: "send_message" },
          { type: "tool_call_delta", index: 0, argumentsDelta: "{\"text\":\"hel" },
          { type: "tool_call_end", index: 0 },
        ],
      },
    ]);
    const c = collector();
    startTurn(h, c);
    await c.finished;
    expect(c.events[c.events.length - 1]).toMatchObject({ type: "turn.failed", error: { code: "provider_protocol" } });
    h.db.close();
  });

  test("the chat updated_at moves when the turn ends", async () => {
    const h = harness([{ events: sendMessageCall("hello") }]);
    const before = h.chat.updatedAt;
    const c = collector();
    startTurn(h, c);
    await c.finished;
    const after = h.db.query<{ updated_at: string }, [string]>("SELECT updated_at FROM chats WHERE id = ?").get(h.chat.id);
    const afterUpdated = after?.updated_at ?? "";
    expect(afterUpdated >= before).toBe(true);
    h.db.close();
  });

  test("tool results of every earlier step stay in the request, and sent messages appear once", async () => {
    const h = harness([
      { events: [...sendMessageCall("working on it", 0, "a").slice(0, -1), ...unknownToolCall("first", "{}", 1)] },
      { events: unknownToolCall("second", "{}") },
      { events: sendMessageCall("done") },
    ]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    const last = h.driver.requests[2]?.messages ?? [];
    const callNames = last.flatMap((m) => (m.role === "assistant" ? m.toolCalls.map((call) => call.name) : []));
    expect(callNames).toEqual(["send_message", "first", "second"]);
    expect(last.map((m) => m.role)).toEqual(["user", "assistant", "tool", "tool", "assistant", "tool"]);
    h.db.close();
  });

  test("a tool call the provider never ends fails the turn and its message", async () => {
    const h = harness([
      { events: [...sendMessageCall("half").slice(0, 2), { type: "finish", reason: "tool_calls" }] },
    ]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    expect(c.events.at(-1)).toMatchObject({ type: "turn.failed", error: { code: "provider_protocol" } });
    const page = listMessagePage(h.db, h.chat.id, { limit: 50, before: null });
    expect(page.messages.map((m) => m.status)).toEqual(["complete", "failed"]);
    h.db.close();
  });

  test("a turn that cannot be finalised still ends the stream", async () => {
    const h = harness([{ events: sendMessageCall("hello") }]);
    h.db.run(`CREATE TRIGGER block_finish BEFORE UPDATE ON turns WHEN new.status = 'completed'
      BEGIN SELECT RAISE(ABORT, 'disk trouble'); END`);
    const errorLog = spyOn(console, "error").mockImplementation(() => {});
    try {
      const c = collector();
      startTurn(h, c);
      await c.finished;
      expect(c.events.at(-1)).toMatchObject({ type: "turn.failed", error: { code: "internal_error" } });
      expect(getTurn(h.db, c.events[0]?.type === "turn.started" ? c.events[0].turnId : "")?.status).toBe("failed");
    } finally {
      errorLog.mockRestore();
    }
    h.db.close();
  });

  test("tool call extra data stays on the running transcript only", async () => {
    const extra = { sig: "turn-extra-marker" };
    const h = harness([
      {
        events: [
          { type: "tool_call_start", index: 0, id: "a", name: "unknown_one" },
          { type: "tool_call_delta", index: 0, argumentsDelta: "{}" },
          { type: "tool_call_end", index: 0, extra },
          { type: "tool_call_start", index: 1, id: "b", name: "unknown_two" },
          { type: "tool_call_delta", index: 1, argumentsDelta: "{}" },
          { type: "tool_call_end", index: 1 },
          { type: "finish", reason: "tool_calls" },
        ],
      },
      { events: sendMessageCall("done") },
    ]);
    const c = collector();
    startTurn(h, c);
    await c.finished;
    expect(c.events.at(-1)?.type).toBe("turn.completed");

    const transcript = h.driver.requests[1]?.messages ?? [];
    const assistant = transcript.find((message) => message.role === "assistant");
    expect(assistant?.role).toBe("assistant");
    if (assistant?.role === "assistant") {
      expect(assistant.toolCalls[0]?.extra).toEqual(extra);
      expect(assistant.toolCalls[1] && "extra" in assistant.toolCalls[1]!).toBe(false);
    }
    expect(JSON.stringify(c.events)).not.toContain("turn-extra-marker");
    const rows = h.db.query<{ data: string }, []>("SELECT data FROM message_blocks").all();
    for (const row of rows) expect(row.data).not.toContain("turn-extra-marker");
    h.db.close();
  });
});
