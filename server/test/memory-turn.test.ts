import { describe, expect, spyOn, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { createApp } from "../src/app.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import type { ProviderEvent } from "../src/providers/types.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { getMessage, listMessagePage } from "../src/store/messages.ts";
import { getMemoryNode, insertMemoryNode } from "../src/store/memory.ts";
import type { TurnEvent } from "../src/turns/events.ts";
import { TurnRunner } from "../src/turns/runner.ts";
import {
  MockDriver,
  sendMessageCall,
  toolCall,
  type MockCall,
} from "./support/mock-driver.ts";

interface Harness {
  readonly db: Database;
  readonly driver: MockDriver;
  readonly providers: ProviderRegistry;
  readonly runner: TurnRunner;
  readonly bot: Bot;
  readonly chat: Chat;
}

function harness(calls: readonly MockCall[]): Harness {
  const db = openDatabase(":memory:");
  const driver = new MockDriver(calls);
  const providers = new ProviderRegistry([driver]);
  const runner = new TurnRunner({ db, providers });
  const bot = insertBot(db, { name: "Testbot", instructions: "Be brief.", provider: "mock", model: "test-model" });
  const chat = insertChat(db, { botId: bot.id, title: "" });
  return { db, driver, providers, runner, bot, chat };
}

function collector(): {
  readonly events: TurnEvent[];
  readonly emit: (event: TurnEvent) => void;
  readonly finished: Promise<void>;
} {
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

function startTurn(h: Harness, c: ReturnType<typeof collector>, text = "hi"): void {
  h.runner.start({
    chat: h.chat,
    bot: h.bot,
    text,
    signal: new AbortController().signal,
    emit: c.emit,
  });
}

describe("memory tools in turns", () => {
  test("recall then send_message returns the tool result and stores internal blocks out of events and history", async () => {
    const h = harness([
      { events: toolCall("recall_memory", { query: "lantern" }) },
      { events: sendMessageCall("Found it.") },
    ]);
    const node = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "world/paris",
      title: "Trip note",
      body: "The hidden token is lantern.",
    });
    const c = collector();
    startTurn(h, c, "what was the token?");
    await c.finished;

    expect(h.driver.requests).toHaveLength(2);
    expect(h.driver.requests[0]?.tools.map((tool) => tool.name)).toEqual([
      "send_message",
      "recall_memory",
      "update_memory",
      "write_page",
      "edit_page",
      "read_page",
      "list_pages",
      "web_search",
      "web_fetch",
    ]);
    const secondMessages = h.driver.requests[1]?.messages ?? [];
    const toolResult = secondMessages[secondMessages.length - 1];
    expect(toolResult?.role).toBe("tool");
    if (toolResult?.role === "tool") {
      expect(toolResult.callId).toBe("call_0");
      expect(toolResult.output).toContain(node.id);
      expect(toolResult.output).toContain("lantern");
    }
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    const serializedEvents = JSON.stringify(c.events);
    expect(serializedEvents).not.toContain("recall_memory");
    expect(serializedEvents).not.toContain("lantern");

    const internalIds = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
      .all()
      .map((row) => row.id);
    expect(internalIds).toHaveLength(1);
    const internal = getMessage(h.db, internalIds[0] ?? "");
    expect(internal?.blocks.map((block) => block.type)).toEqual(["tool_call", "tool_result"]);
    expect(internal?.blocks[0]).toMatchObject({
      type: "tool_call",
      name: "recall_memory",
      arguments: { query: "lantern" },
    });
    const resultBlock = internal?.blocks[1];
    expect(resultBlock).toMatchObject({ type: "tool_result", name: "recall_memory", ok: true });
    if (resultBlock?.type === "tool_result") {
      expect(resultBlock.output).toContain("lantern");
    }

    const app = createApp({ db: h.db, providers: h.providers });
    const response = await app.fetch(new Request(`http://localhost/v1/chats/${h.chat.id}/messages`));
    const body = (await response.json()) as { messages: { role: string; blocks: { type: string; text?: string }[] }[] };
    expect(body.messages.map((message) => message.role)).toEqual(["user", "assistant"]);
    expect(JSON.stringify(body)).not.toContain("recall_memory");
    expect(JSON.stringify(body)).not.toContain("lantern");
    await app.shutdown();
    h.db.close();
  });

  test("a memory written in one step is in the system prompt of the next step", async () => {
    const h = harness([
      {
        events: toolCall("update_memory", {
          action: "write",
          path: "rules",
          title: "Fresh rule",
          body: "Say bonsai at noon.",
        }),
      },
      { events: sendMessageCall("Saved.") },
    ]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    expect(h.driver.requests).toHaveLength(2);
    expect(h.driver.requests[0]?.system).not.toContain("Say bonsai at noon.");
    const secondSystem = h.driver.requests[1]?.system ?? "";
    expect(secondSystem).toContain("Rules to follow (rules):");
    expect(secondSystem).toContain("Fresh rule: Say bonsai at noon.");
    expect(secondSystem.indexOf("Be brief.")).toBeLessThan(secondSystem.indexOf("Long-term memory"));
    expect(secondSystem.indexOf("send_message")).toBeLessThan(secondSystem.indexOf("Long-term memory"));
    const stored = h.db
      .query<{ id: string; bot_id: string | null; path: string }, []>(
        "SELECT id, bot_id, path FROM memory_nodes",
      )
      .all();
    expect(stored).toHaveLength(1);
    expect(stored[0]?.bot_id).toBe(h.bot.id);
    expect(stored[0]?.path).toBe("rules");
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    h.db.close();
  });

  test("forget removes a node and the next prompt no longer lists it", async () => {
    const h = harness([{ events: sendMessageCall("placeholder") }]);
    const node = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "rules",
      title: "Forgotten rule",
      body: "forgottenbodytoken",
    });
    const driver = new MockDriver([
      { events: toolCall("update_memory", { action: "forget", id: node.id }) },
      { events: sendMessageCall("Forgotten.") },
    ]);
    const providers = new ProviderRegistry([driver]);
    const runner = new TurnRunner({ db: h.db, providers });
    const active: Harness = { db: h.db, driver, providers, runner, bot: h.bot, chat: h.chat };
    const c = collector();
    startTurn(active, c);
    await c.finished;

    expect(driver.requests).toHaveLength(2);
    expect(getMemoryNode(h.db, node.id)).toBeNull();
    expect(driver.requests[1]?.system).not.toContain("Forgotten rule");
    expect(driver.requests[1]?.system).not.toContain("forgottenbodytoken");
    const lastMessage = driver.requests[1]?.messages.at(-1);
    expect(lastMessage).toEqual({
      role: "tool",
      callId: "call_0",
      output: JSON.stringify({ forgotten: node.id }),
    });
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    h.db.close();
  });

  test("invalid arguments are fed back and the model can recover", async () => {
    const h = harness([
      { events: toolCall("update_memory", "{not json") },
      { events: sendMessageCall("Sorry, retried.") },
    ]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    expect(h.driver.requests).toHaveLength(2);
    const toolResult = h.driver.requests[1]?.messages.at(-1);
    expect(toolResult?.role).toBe("tool");
    if (toolResult?.role === "tool") {
      expect(toolResult.output.startsWith("error: ")).toBe(true);
      expect(toolResult.output).toContain("valid JSON");
    }
    expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM memory_nodes").get()?.n).toBe(0);
    const internal = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
      .get();
    const stored = getMessage(h.db, internal?.id ?? "");
    expect(stored?.blocks[1]).toMatchObject({ type: "tool_result", name: "update_memory", ok: false });
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    h.db.close();
  });

  test("a memory call beside a valid send_message continues the turn and the user gets each message once", async () => {
    const events: readonly ProviderEvent[] = [
      { type: "tool_call_start", index: 0, id: "mem0", name: "update_memory" },
      {
        type: "tool_call_delta",
        index: 0,
        argumentsDelta: JSON.stringify({
          action: "write",
          path: "profile",
          title: "Name",
          body: "Sam",
        }),
      },
      { type: "tool_call_end", index: 0 },
      { type: "tool_call_start", index: 1, id: "msg1", name: "send_message" },
      { type: "tool_call_delta", index: 1, argumentsDelta: JSON.stringify({ text: "one moment" }) },
      { type: "tool_call_end", index: 1 },
      { type: "finish", reason: "tool_calls" },
    ];
    const h = harness([{ events }, { events: sendMessageCall("all done") }]);
    const c = collector();
    startTurn(h, c);
    await c.finished;

    expect(h.driver.requests).toHaveLength(2);
    const secondMessages = h.driver.requests[1]?.messages ?? [];
    const toolResults = secondMessages.filter((message) => message.role === "tool");
    expect(toolResults).toHaveLength(2);
    expect(toolResults[0]?.output).toContain('"saved"');
    expect(toolResults[1]?.output).toBe("sent");

    const page = listMessagePage(h.db, h.chat.id, { limit: 50, before: null });
    expect(page.messages.map((message) => message.role)).toEqual(["user", "assistant", "assistant"]);
    const replies = page.messages.slice(1).map((message) =>
      message.blocks.map((block) => (block.type === "text" ? block.text : "")).join(""),
    );
    expect(replies).toEqual(["one moment", "all done"]);
    const completed = c.events.filter(
      (event): event is Extract<TurnEvent, { type: "message.completed" }> => event.type === "message.completed",
    );
    expect(completed).toHaveLength(2);
    expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
    h.db.close();
  });

  test("memory calls every step hit the step limit", async () => {
    const h = harness([{ events: toolCall("recall_memory", { query: "nothing" }) }]);
    const c = collector();
    startTurn(h, c);
    await c.finished;
    expect(h.driver.requests).toHaveLength(8);
    expect(c.events[c.events.length - 1]).toMatchObject({
      type: "turn.failed",
      error: { code: "step_limit" },
    });
    h.db.close();
  });

  test("a database failure in a memory tool gives an error result and the turn still completes", async () => {
    const h = harness([
      {
        events: toolCall("update_memory", {
          action: "write",
          path: "rules",
          title: "Will fail",
          body: "secret fail body",
        }),
      },
      { events: sendMessageCall("still here") },
    ]);
    h.db.run(`CREATE TRIGGER memory_fail BEFORE INSERT ON memory_nodes
      BEGIN SELECT RAISE(ABORT, 'memory boom'); END`);
    const errorSpy = spyOn(console, "error").mockImplementation(() => {});
    try {
      const c = collector();
      startTurn(h, c);
      await c.finished;

      expect(h.driver.requests).toHaveLength(2);
      const lastMessage = h.driver.requests[1]?.messages.at(-1);
      expect(lastMessage).toEqual({
        role: "tool",
        callId: "call_0",
        output: "error: the memory could not be used right now",
      });
      expect(errorSpy).toHaveBeenCalled();
      const logged = errorSpy.mock.calls[0] ?? [];
      expect(logged).toHaveLength(1);
      expect(JSON.stringify(logged)).not.toContain("secret fail body");
      expect(c.events[c.events.length - 1]?.type).toBe("turn.completed");
      const internal = h.db
        .query<{ id: string }, []>("SELECT id FROM messages WHERE visibility = 'internal'")
        .get();
      const stored = getMessage(h.db, internal?.id ?? "");
      expect(stored?.blocks).toHaveLength(2);
      expect(stored?.blocks[0]).toMatchObject({
        type: "tool_call",
        name: "update_memory",
        arguments: { action: "write", path: "rules", title: "Will fail", body: "secret fail body" },
      });
      expect(stored?.blocks[1]).toMatchObject({
        type: "tool_result",
        name: "update_memory",
        ok: false,
        output: "error: the memory could not be used right now",
      });
      expect(h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM memory_nodes").get()?.n).toBe(0);
    } finally {
      errorSpy.mockRestore();
    }
    h.db.close();
  });
});
