import { afterEach, describe, expect, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { join } from "node:path";
import { openDatabase } from "../src/db/database.ts";
import type { Connector } from "../src/domain/connectors.ts";
import type { Task } from "../src/domain/tasks.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { ConnectorManager, type ConnectorLimits } from "../src/mcp/manager.ts";
import { codexAdapter } from "../src/providers/cli/codex.ts";
import { CliDriver } from "../src/providers/cli/driver.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { insertConnector, updateConnector } from "../src/store/connectors.ts";
import { listMessagePage } from "../src/store/messages.ts";
import { getTask } from "../src/store/tasks.ts";
import { TaskEvents } from "../src/tasks/events.ts";
import { TaskRunner } from "../src/tasks/runner.ts";
import type { TurnEvent } from "../src/turns/events.ts";
import { TurnRunner } from "../src/turns/runner.ts";
import { createTempDir, fakeBunScript, printLines, readCapture, type TempDir } from "./support/fake-cli.ts";
import { startMockMcp, type MockMcp, type MockMcpOptions } from "./support/mock-mcp.ts";
import {
  MockDriver,
  sendMessageCall,
  toolCall,
  type MockCall,
} from "./support/mock-driver.ts";

const mocks: MockMcp[] = [];
const managers: ConnectorManager[] = [];
const databases: Database[] = [];
const taskRunners: TaskRunner[] = [];
const temps: TempDir[] = [];

function mock(options: MockMcpOptions = {}): MockMcp {
  const started = startMockMcp(options);
  mocks.push(started);
  return started;
}

function temp(): TempDir {
  const t = createTempDir();
  temps.push(t);
  return t;
}

const signal = (): AbortSignal => new AbortController().signal;

const FAST_LIMITS: Partial<ConnectorLimits> = {
  connectTimeoutMs: 1000,
  callTimeoutMs: 1000,
  prepareWaitMs: 800,
  retryDelayMs: 100,
  maxResponseBytes: 4 * 1024 * 1024,
};

function httpConnector(id: string, name: string, url: string): Connector {
  return { id, name, enabled: true, transport: "streamable-http", url, headers: {} };
}

interface TurnHarness {
  readonly db: Database;
  readonly manager: ConnectorManager;
  readonly driver: MockDriver;
  readonly runner: TurnRunner;
  readonly bot: Bot;
  readonly chat: Chat;
}

function turnHarness(
  calls: readonly MockCall[],
  options: {
    connectors?: readonly Connector[];
    limits?: Partial<ConnectorLimits>;
    prepareDb?: (db: Database) => void;
  } = {},
): TurnHarness {
  const db = openDatabase(":memory:");
  databases.push(db);
  options.prepareDb?.(db);
  const manager = new ConnectorManager({
    db,
    config: options.connectors,
    limits: { ...FAST_LIMITS, ...options.limits },
  });
  managers.push(manager);
  const driver = new MockDriver(calls);
  const runner = new TurnRunner({
    db,
    providers: new ProviderRegistry([driver]),
    connectors: manager,
  });
  const bot = insertBot(db, { name: "Testbot", instructions: "Be brief.", provider: "mock", model: "test-model" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
  return { db, manager, driver, runner, bot, chat };
}

async function runTurn(
  h: TurnHarness,
  text = "hi",
  abort?: AbortController,
): Promise<{ readonly events: TurnEvent[]; readonly elapsed: number }> {
  const events: TurnEvent[] = [];
  const started = Date.now();
  await new Promise<void>((resolve) => {
    h.runner.start({
      chat: h.chat,
      bot: h.bot,
      text,
      signal: abort?.signal ?? signal(),
      emit: (event) => {
        events.push(event);
        if (event.type === "turn.completed" || event.type === "turn.failed") resolve();
      },
    });
  });
  return { events, elapsed: Date.now() - started };
}

function internalBlocks(db: Database): Array<{ type: string; data: string }> {
  return db
    .query<{ type: string; data: string }, []>(
      "SELECT b.type, b.data FROM message_blocks b JOIN messages m ON m.id = b.message_id WHERE m.visibility = 'internal' ORDER BY b.message_id, b.position",
    )
    .all();
}

function toolMessages(request: { readonly messages: readonly unknown[] }): Array<Record<string, unknown>> {
  return request.messages.filter((message): message is Record<string, unknown> => {
    return typeof message === "object" && message !== null && (message as Record<string, unknown>)["role"] === "tool";
  });
}

interface TaskHarness {
  readonly db: Database;
  readonly driver: MockDriver;
  readonly runner: TaskRunner;
  readonly bot: Bot;
}

function taskHarness(
  calls: readonly MockCall[],
  options: { connectors?: readonly Connector[]; limits?: Partial<ConnectorLimits> } = {},
): TaskHarness {
  const db = openDatabase(":memory:");
  databases.push(db);
  const manager = new ConnectorManager({
    db,
    config: options.connectors,
    limits: { ...FAST_LIMITS, ...options.limits },
  });
  managers.push(manager);
  const driver = new MockDriver(calls);
  const events = new TaskEvents();
  const runner = new TaskRunner({
    db,
    providers: new ProviderRegistry([driver]),
    events,
    connectors: manager,
  });
  taskRunners.push(runner);
  const bot = insertBot(db, { name: "Taskbot", instructions: "Be brief.", provider: "mock", model: "test-model" });
  return { db, driver, runner, bot };
}

async function waitForTask(db: Database, id: string, status: string): Promise<Task> {
  const deadline = Date.now() + 3000;
  while (Date.now() < deadline) {
    const task = getTask(db, id);
    if (task !== null && task.status === status) return task;
    await Bun.sleep(10);
  }
  throw new Error(`task did not reach ${status}`);
}

afterEach(async () => {
  for (const runner of taskRunners.splice(0)) await runner.shutdown().catch(() => {});
  for (const manager of managers.splice(0)) await manager.shutdown().catch(() => {});
  for (const db of databases.splice(0)) {
    try {
      db.close();
    } catch {
      // Already closed.
    }
  }
  for (const server of mocks.splice(0)) await server.stop();
  for (const t of temps.splice(0)) t.cleanup();
});

describe("connector tools in turns", () => {
  test("calls a connector tool, returns its output to the model and hides internal blocks", async () => {
    const server = mock();
    const h = turnHarness(
      [{ events: toolCall("mcp__mock__echo", { text: "hello" }) }, { events: sendMessageCall("Got it.") }],
      { connectors: [httpConnector("mock", "Mock", server.url)] },
    );
    const { events } = await runTurn(h);
    expect(events.at(-1)?.type).toBe("turn.completed");
    expect(h.driver.requests).toHaveLength(2);
    const firstRequest = h.driver.requests[0];
    expect(firstRequest?.tools.map((tool) => tool.name)).toEqual([
      "send_message",
      "recall_memory",
      "update_memory",
      "write_page",
      "edit_page",
      "read_page",
      "list_pages",
      "web_search",
      "web_fetch",
      "mcp__mock__echo",
    ]);
    expect(firstRequest?.tools.at(-1)).toMatchObject({
      name: "mcp__mock__echo",
      description: "[Mock] Echo text back.",
    });
    const secondRequest = h.driver.requests[1];
    expect(secondRequest?.messages.at(-2)).toMatchObject({
      role: "assistant",
      toolCalls: [{ id: "call_0", name: "mcp__mock__echo", arguments: '{"text":"hello"}' }],
    });
    expect(secondRequest?.messages.at(-1)).toEqual({ role: "tool", callId: "call_0", output: "hello" });

    const blocks = internalBlocks(h.db);
    expect(blocks.map((block) => block.type)).toEqual(["tool_call", "tool_result"]);
    expect(JSON.parse(blocks[0]?.data ?? "{}")).toMatchObject({
      callId: "call_0",
      name: "mcp__mock__echo",
      arguments: { text: "hello" },
    });
    expect(JSON.parse(blocks[1]?.data ?? "{}")).toEqual({
      callId: "call_0",
      name: "mcp__mock__echo",
      ok: true,
      output: "hello",
    });
    const page = listMessagePage(h.db, h.chat.id, { limit: 50, before: null });
    expect(page.messages.map((message) => message.role)).toEqual(["user", "assistant"]);
    expect(JSON.stringify(page.messages)).not.toContain("mcp__mock__echo");
    expect(JSON.stringify(events)).not.toContain("mcp__mock__echo");
  });

  test("isError results come back with an error prefix and a failed result block", async () => {
    const server = mock({
      callTool: () => ({ isError: true, content: [{ type: "text", text: "bad things" }] }),
    });
    const h = turnHarness(
      [{ events: toolCall("mcp__mock__echo", { text: "x" }) }, { events: sendMessageCall("Handled.") }],
      { connectors: [httpConnector("mock", "Mock", server.url)] },
    );
    await runTurn(h);
    expect(h.driver.requests[1]?.messages.at(-1)).toEqual({
      role: "tool",
      callId: "call_0",
      output: "error: bad things",
    });
    const blocks = internalBlocks(h.db);
    expect(JSON.parse(blocks[1]?.data ?? "{}")).toMatchObject({ ok: false, output: "error: bad things" });
  });

  test("unreachable and timed out connectors come back as tool errors and the turn continues", async () => {
    let fail = false;
    const failServer = mock({
      override(message) {
        if (fail && message["method"] === "tools/call") {
          return Response.json({ error: "boom" }, { status: 500 });
        }
        return undefined;
      },
    });
    const h = turnHarness(
      [{ events: toolCall("mcp__mock__echo", { text: "x" }) }, { events: sendMessageCall("Still here.") }],
      { connectors: [httpConnector("mock", "Mock", failServer.url)] },
    );
    fail = true;
    await runTurn(h);
    const unreachableOutput = toolMessages(h.driver.requests[1] ?? { messages: [] })[0]?.["output"];
    expect(unreachableOutput).toStartWith("error: the connector could not be reached:");
    expect(h.manager.describe("mock")?.status).toBe("error");

    const slowServer = mock({
      delayFor(message) {
        return message["method"] === "tools/call" ? 300 : 0;
      },
    });
    const slow = turnHarness(
      [{ events: toolCall("mcp__slow__echo", { text: "x" }) }, { events: sendMessageCall("Moved on.") }],
      { connectors: [httpConnector("slow", "Slow", slowServer.url)], limits: { callTimeoutMs: 60 } },
    );
    const { events } = await runTurn(slow);
    expect(events.at(-1)?.type).toBe("turn.completed");
    expect(toolMessages(slow.driver.requests[1] ?? { messages: [] })[0]?.["output"]).toBe(
      "error: the connector did not answer in time",
    );
    expect(slow.manager.describe("slow")?.status).toBe("connected");
  });

  test("a connector deleted or disabled mid-turn answers with a safe tool error", async () => {
    const server = mock();
    const deleted = turnHarness(
      [
        { events: toolCall("mcp__kept__echo", { text: "one" }) },
        { events: toolCall("mcp__kept__echo", { text: "two" }), onStart: () => void deleted.manager.drop("kept") },
        { events: sendMessageCall("Done.") },
      ],
      {
        prepareDb(db) {
          insertConnector(db, {
            id: "kept",
            name: "Kept",
            transport: "streamable-http",
            url: server.url,
            headers: {},
          });
        },
      },
    );
    await runTurn(deleted);
    expect(toolMessages(deleted.driver.requests[2] ?? { messages: [] }).map((message) => message["output"])).toEqual([
      "one",
      "error: this connector was removed",
    ]);
    expect(deleted.manager.describe("kept")).toBeNull();

    const disabled = turnHarness(
      [
        { events: toolCall("mcp__off__echo", { text: "one" }) },
        {
          events: toolCall("mcp__off__echo", { text: "two" }),
          onStart: () => {
            const row = updateConnector(disabled.db, "off", { enabled: false });
            if (row !== null) disabled.manager.apply(row);
          },
        },
        { events: sendMessageCall("Done.") },
      ],
      {
        prepareDb(db) {
          insertConnector(db, {
            id: "off",
            name: "Off",
            transport: "streamable-http",
            url: server.url,
            headers: {},
          });
        },
      },
    );
    await runTurn(disabled);
    expect(toolMessages(disabled.driver.requests[2] ?? { messages: [] }).map((message) => message["output"])).toEqual([
      "one",
      "error: this connector is turned off",
    ]);
  });

  test("invalid connector arguments are recorded once and returned to the model", async () => {
    const server = mock();
    const h = turnHarness(
      [{ events: toolCall("mcp__mock__echo", "{bad") }, { events: sendMessageCall("Fixed.") }],
      { connectors: [httpConnector("mock", "Mock", server.url)] },
    );
    await runTurn(h);
    expect(server.requests.filter((request) => request.rpcMethod === "tools/call")).toHaveLength(0);
    expect(toolMessages(h.driver.requests[1] ?? { messages: [] })[0]?.["output"]).toBe(
      "error: The arguments are not valid JSON.",
    );
    const blocks = internalBlocks(h.db);
    expect(blocks.map((block) => block.type)).toEqual(["tool_call", "tool_result"]);
    expect(JSON.parse(blocks[1]?.data ?? "{}")).toMatchObject({
      ok: false,
      output: "error: The arguments are not valid JSON.",
    });
  });

  test("a connector call beside a valid send_message continues the turn", async () => {
    const server = mock();
    const firstStep = [
      ...sendMessageCall("first").slice(0, -1),
      ...toolCall("mcp__mock__echo", { text: "side" }, 1),
    ];
    const h = turnHarness(
      [{ events: firstStep }, { events: sendMessageCall("second") }],
      { connectors: [httpConnector("mock", "Mock", server.url)] },
    );
    const { events } = await runTurn(h);
    expect(events.at(-1)?.type).toBe("turn.completed");
    expect(h.driver.requests).toHaveLength(2);
    expect(toolMessages(h.driver.requests[1] ?? { messages: [] }).map((message) => message["output"])).toEqual([
      "sent",
      "side",
    ]);
    const page = listMessagePage(h.db, h.chat.id, { limit: 50, before: null });
    expect(page.messages.filter((message) => message.role === "assistant").map((message) => message.blocks)).toEqual([
      [{ type: "text", text: "first" }],
      [{ type: "text", text: "second" }],
    ]);
  });

  test("content_filter replies run no connector call", async () => {
    const server = mock();
    const events = toolCall("mcp__mock__echo", { text: "never" }).map((event) =>
      event.type === "finish" ? { type: "finish" as const, reason: "content_filter" as const } : event,
    );
    const h = turnHarness([{ events }], { connectors: [httpConnector("mock", "Mock", server.url)] });
    const result = await runTurn(h);
    expect(result.events.at(-1)).toMatchObject({
      type: "turn.failed",
      error: { code: "content_filtered" },
    });
    expect(server.requests.filter((request) => request.rpcMethod === "tools/call")).toHaveLength(0);
    expect(internalBlocks(h.db)).toEqual([]);
  });

  test("aborting during a connector call ends the turn promptly as aborted and records the attempt", async () => {
    const server = mock({
      delayFor(message) {
        return message["method"] === "tools/call" ? 1500 : 0;
      },
    });
    const h = turnHarness([{ events: toolCall("mcp__mock__echo", { text: "slow" }) }], {
      connectors: [httpConnector("mock", "Mock", server.url)],
      limits: { callTimeoutMs: 5000 },
    });
    const controller = new AbortController();
    const promise = runTurn(h, "hi", controller);
    const deadline = Date.now() + 1000;
    while (Date.now() < deadline && !server.requests.some((request) => request.rpcMethod === "tools/call")) {
      await Bun.sleep(5);
    }
    expect(server.requests.some((request) => request.rpcMethod === "tools/call")).toBe(true);
    const abortedAt = Date.now();
    controller.abort();
    const result = await promise;
    expect(Date.now() - abortedAt).toBeLessThan(800);
    expect(result.events.at(-1)).toMatchObject({ type: "turn.failed", error: { code: "aborted" } });
    const blocks = internalBlocks(h.db);
    expect(JSON.parse(blocks[1]?.data ?? "{}")).toMatchObject({
      ok: false,
      output: "error: the call was stopped",
    });
    expect(h.manager.describe("mock")?.status).toBe("connected");
  });

  test("two connectors with the same tool name do not collide", async () => {
    const serverA = mock({ callTool: () => ({ content: [{ type: "text", text: "from-a" }] }) });
    const serverB = mock({ callTool: () => ({ content: [{ type: "text", text: "from-b" }] }) });
    const first = [
      ...toolCall("mcp__a__echo", { text: "one" }, 0).slice(0, -1),
      ...toolCall("mcp__b__echo", { text: "two" }, 1),
    ];
    const h = turnHarness([{ events: first }, { events: sendMessageCall("Both done.") }], {
      connectors: [httpConnector("a", "A", serverA.url), httpConnector("b", "B", serverB.url)],
    });
    await runTurn(h);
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
      "mcp__a__echo",
      "mcp__b__echo",
    ]);
    expect(toolMessages(h.driver.requests[1] ?? { messages: [] })).toEqual([
      { role: "tool", callId: "call_0", output: "from-a" },
      { role: "tool", callId: "call_1", output: "from-b" },
    ]);
    expect(serverA.requests.some((request) => request.rpcMethod === "tools/call")).toBe(true);
    expect(serverB.requests.some((request) => request.rpcMethod === "tools/call")).toBe(true);
  });

  test("command-line providers are offered connector tool names in their system text", async () => {
    const dir = temp();
    const capturePath = join(dir.dir, "capture.json");
    const base = turnHarness([], {
      connectors: [httpConnector("mock", "Mock", mock().url)],
    });
    const script = fakeBunScript(
      dir.dir,
      "codex",
      capturePath,
      printLines([
        JSON.stringify({
          type: "item.completed",
          item: {
            type: "agent_message",
            text: JSON.stringify({ calls: [{ name: "send_message", arguments: JSON.stringify({ text: "from-cli" }) }] }),
          },
        }),
        JSON.stringify({ type: "turn.completed" }),
      ]),
    );
    const cli = new CliDriver(codexAdapter, {
      id: "cli",
      name: "CLI",
      command: script,
      extraArgs: [],
      passEnv: [],
      timeoutSeconds: 30,
    });
    const runner = new TurnRunner({
      db: base.db,
      providers: new ProviderRegistry([cli]),
      connectors: base.manager,
    });
    const bot = insertBot(base.db, { name: "CliBot", instructions: "", provider: "cli", model: "gpt-test" });
    const chat = insertChat(base.db, { botId: bot.id, title: "cli" });
    const events: TurnEvent[] = [];
    await new Promise<void>((resolve) => {
      runner.start({
        chat,
        bot,
        text: "hello",
        signal: signal(),
        emit: (event) => {
          events.push(event);
          if (event.type === "turn.completed" || event.type === "turn.failed") resolve();
        },
      });
    });
    expect(events.at(-1)?.type).toBe("turn.completed");
    const captured = readCapture(capturePath);
    expect(captured.system).toContain("mcp__mock__echo");
    expect(captured.system).toContain("[Mock] Echo text back.");
  });
});

describe("connector tools in background tasks", () => {
  test("a task calls a connector tool, receives its output and completes", async () => {
    const server = mock({
      callTool: (_name, args) => ({ content: [{ type: "text", text: `task:${String(args["text"])}` }] }),
    });
    const h = taskHarness(
      [
        { events: toolCall("mcp__mock__echo", { text: "work" }) },
        { events: toolCall("finish_task", { result: "finished" }) },
      ],
      { connectors: [httpConnector("mock", "Mock", server.url)] },
    );
    const task = h.runner.create({ botId: h.bot.id, title: "Task", prompt: "Do it." });
    const done = await waitForTask(h.db, task.id, "completed");
    expect(done.result).toBe("finished");
    expect(h.driver.requests[0]?.tools.map((tool) => tool.name)).toEqual([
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
      "mcp__mock__echo",
    ]);
    expect(toolMessages(h.driver.requests[1] ?? { messages: [] })).toEqual([
      { role: "tool", callId: "call_0", output: "task:work" },
    ]);
    const messageCount = h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM messages").get()?.n;
    expect(messageCount).toBe(0);
  });

  test("canceling a task during a connector call leaves it canceled and stops the run", async () => {
    const server = mock({
      delayFor(message) {
        return message["method"] === "tools/call" ? 1500 : 0;
      },
    });
    const h = taskHarness([{ events: toolCall("mcp__mock__echo", { text: "slow" }) }], {
      connectors: [httpConnector("mock", "Mock", server.url)],
      limits: { callTimeoutMs: 5000 },
    });
    const task = h.runner.create({ botId: h.bot.id, title: "Task", prompt: "Do it." });
    const deadline = Date.now() + 1000;
    while (Date.now() < deadline && !server.requests.some((request) => request.rpcMethod === "tools/call")) {
      await Bun.sleep(5);
    }
    expect(server.requests.some((request) => request.rpcMethod === "tools/call")).toBe(true);
    const canceledAt = Date.now();
    const canceled = h.runner.cancel(task.id);
    expect(canceled?.status).toBe("canceled");
    const shutdown = h.runner.shutdown();
    await shutdown;
    expect(Date.now() - canceledAt).toBeLessThan(1000);
    expect(getTask(h.db, task.id)?.status).toBe("canceled");
    expect(h.driver.requests).toHaveLength(1);
  });
});
