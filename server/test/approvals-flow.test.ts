import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { createApp, type App } from "../src/app.ts";
import { ApprovalService, DENIED_ACTION_OUTPUT } from "../src/approvals/service.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type { ApprovalMode, ApprovalView } from "../src/domain/approvals.ts";
import type { Connector } from "../src/domain/connectors.ts";
import type { Task } from "../src/domain/tasks.ts";
import { connectorConnectionHash, ConnectorManager } from "../src/mcp/manager.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { getApproval, getCheckpoint } from "../src/store/approvals.ts";
import { getBot, insertBot } from "../src/store/bots.ts";
import { getChat, insertChat } from "../src/store/chats.ts";
import { insertConnector, updateConnector } from "../src/store/connectors.ts";
import { listMessagePage } from "../src/store/messages.ts";
import { claimNextQueuedTask, getTask, insertTask, listTaskEvents } from "../src/store/tasks.ts";
import { insertTurn } from "../src/store/turns.ts";
import { TaskEvents } from "../src/tasks/events.ts";
import { TaskRunner } from "../src/tasks/runner.ts";
import { startMockMcp, type MockMcp, type MockMcpOptions } from "./support/mock-mcp.ts";
import { MockDriver, sendMessageCall, textThenFinish, toolCall, type MockCall } from "./support/mock-driver.ts";
import type { ProviderEvent } from "../src/providers/types.ts";

const apps: Array<{ app: App; server: Server<undefined>; db: Database }> = [];
const mocks: MockMcp[] = [];
const temps: string[] = [];

const DELETE_FILE = {
  name: "delete_file",
  description: "Delete a file.",
  inputSchema: {
    type: "object",
    properties: { path: { type: "string" }, force: { type: "boolean" } },
    required: ["path"],
  },
};
const UPDATE_FILE = {
  name: "update_file",
  description: "Update a file.",
  annotations: { destructiveHint: false },
  inputSchema: {
    type: "object",
    properties: { path: { type: "string" }, content: { type: "string" } },
    required: ["path"],
  },
};
const READ_FILE = {
  name: "read_file",
  description: "Read a file.",
  annotations: { readOnlyHint: true },
  inputSchema: { type: "object", properties: { path: { type: "string" } } },
};
const FROBNICATE = {
  name: "frobnicate",
  description: "Frobnicate.",
  inputSchema: { type: "object", properties: {} },
};
const CONTRADICT = {
  name: "read_and_delete",
  description: "Contradictory hints.",
  annotations: { readOnlyHint: true, destructiveHint: true },
  inputSchema: { type: "object", properties: {} },
};
const ALL_TOOLS = [DELETE_FILE, UPDATE_FILE, READ_FILE, FROBNICATE, CONTRADICT];

function mock(options: MockMcpOptions = {}): MockMcp {
  const started = startMockMcp(options);
  mocks.push(started);
  return started;
}

function tempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "taps-approvals-"));
  temps.push(dir);
  return dir;
}

interface Flow {
  readonly db: Database;
  readonly app: App & { startConnectors(): void };
  readonly server: Server<undefined>;
  readonly base: string;
  readonly driver: MockDriver;
  readonly botId: string | null;
  readonly chatId: string | null;
}

async function startFlow(options: {
  dbPath?: string;
  calls: readonly MockCall[];
  connector?: { id?: string; name?: string; url: string; approval?: ApprovalMode };
  configConnectors?: readonly Connector[];
  approvals?: { now?: () => string; ttlMs?: number; sweepMs?: number };
  taskConcurrency?: number;
  bot?: boolean;
  recover?: boolean;
}): Promise<Flow> {
  const db = openDatabase(options.dbPath ?? ":memory:");
  let botId: string | null = null;
  let chatId: string | null = null;
  if (options.bot !== false) {
    const bot = insertBot(db, { name: "Bot", instructions: "Be brief.", provider: "mock", model: "m" });
    const chat = insertChat(db, { botId: bot.id, title: "chat" });
    botId = bot.id;
    chatId = chat.id;
  }
  if (options.connector !== undefined) {
    insertConnector(db, {
      id: options.connector.id ?? "mock",
      name: options.connector.name ?? "Mock",
      transport: "streamable-http",
      url: options.connector.url,
      headers: {},
      ...(options.connector.approval === undefined ? {} : { approval: options.connector.approval }),
    });
  }
  const driver = new MockDriver(options.calls);
  const app = createApp({
    db,
    providers: new ProviderRegistry([driver]),
    connectors: options.configConnectors === undefined ? undefined : { config: options.configConnectors },
    taskConcurrency: options.taskConcurrency,
    approvals: options.approvals,
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  apps.push({ app, server, db });
  const base = `http://127.0.0.1:${server.port}`;
  if (options.recover === true) app.recoverTasks();
  return { db, app, server, base, driver, botId, chatId };
}

async function stopFlow(flow: Flow): Promise<void> {
  const index = apps.findIndex((item) => item.app === flow.app);
  if (index >= 0) apps.splice(index, 1);
  await flow.app.shutdown().catch(() => {});
  await flow.server.stop(true);
  try {
    flow.db.close();
  } catch {
    // Already closed.
  }
}

afterEach(async () => {
  for (const item of apps.splice(0)) {
    await item.app.shutdown().catch(() => {});
    await item.server.stop(true);
    try {
      item.db.close();
    } catch {
      // Already closed.
    }
  }
  for (const server of mocks.splice(0)) await server.stop();
  for (const dir of temps.splice(0)) rmSync(dir, { recursive: true, force: true });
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
  let parsed: Record<string, unknown> = {};
  try {
    parsed = (await response.json()) as Record<string, unknown>;
  } catch {
    parsed = {};
  }
  return { status: response.status, json: parsed };
}

async function sendChatTurn(base: string, chatId: string, text = "Do it."): Promise<void> {
  const response = await fetch(`${base}/v1/chats/${chatId}/messages`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ text }),
  });
  expect(response.status).toBe(200);
  await response.text();
}

async function listApprovals(base: string, query = ""): Promise<ApprovalView[]> {
  const response = await fetch(`${base}/v1/approvals${query}`);
  expect(response.status).toBe(200);
  return ((await response.json()) as { approvals: ApprovalView[] }).approvals;
}

async function createTask(base: string, botId: string, chatId: string | null, title: string, prompt = "Do it."): Promise<Task> {
  const created = await jsonReq(base, "POST", "/v1/tasks", { botId, chatId, title, prompt });
  expect(created.status).toBe(201);
  return created.json["task"] as Task;
}

async function answer(base: string, id: string, body: unknown): Promise<{ readonly status: number; readonly json: Record<string, unknown> }> {
  return jsonReq(base, "POST", `/v1/approvals/${id}/answer`, body);
}

function multiToolCall(calls: readonly { readonly index: number; readonly name: string; readonly args: unknown }[]): ProviderEvent[] {
  const events: ProviderEvent[] = [];
  for (const call of calls) {
    events.push({ type: "tool_call_start", index: call.index, id: `call_${call.index}`, name: call.name });
    events.push({ type: "tool_call_delta", index: call.index, argumentsDelta: JSON.stringify(call.args) });
    events.push({ type: "tool_call_end", index: call.index });
  }
  events.push({ type: "finish", reason: "tool_calls" });
  return events;
}

function visibleTexts(db: Database, chatId: string): string[] {
  const out: string[] = [];
  for (const message of listMessagePage(db, chatId, { limit: 200, before: null }).messages) {
    for (const block of message.blocks) {
      if (block.type === "text") out.push(block.text);
    }
  }
  return out;
}

function approvalBlocks(db: Database, chatId: string) {
  return listMessagePage(db, chatId, { limit: 200, before: null }).messages.flatMap((message) =>
    message.blocks.filter((block) => block.type === "approval"),
  );
}

function connectorCalls(server: MockMcp): MockMcp["requests"] {
  return server.requests.filter((request) => request.rpcMethod === "tools/call");
}

function callParams(server: MockMcp, index = 0): { name?: string; arguments?: Record<string, unknown> } {
  const body = connectorCalls(server)[index]?.body as {
    params?: { name?: string; arguments?: Record<string, unknown> };
  };
  return body.params ?? {};
}

describe("approval gate against a mock MCP", () => {
  test("mode and class combinations gate before contacting the connector, and mode changes apply at once", async () => {
    const server = mock({ tools: ALL_TOOLS });
    const db = openDatabase(":memory:");
    const row = insertConnector(db, {
      id: "matrix",
      name: "Matrix",
      transport: "streamable-http",
      url: server.url,
      headers: {},
    });
    const manager = new ConnectorManager({ db, limits: { connectTimeoutMs: 1000, callTimeoutMs: 1000, prepareWaitMs: 800 } });
    try {
      const toolset = await manager.prepare(new AbortController().signal);
      const callsFor = (name: string, args: Record<string, unknown> = {}) =>
        toolset.call(`mcp__matrix__${name}`, JSON.stringify(args), new AbortController().signal);
      const modes: readonly ApprovalMode[] = ["changes", "always", "never"];
      const tools: readonly { name: string; cls: "read" | "change" | "permanent" }[] = [
        { name: "read_file", cls: "read" },
        { name: "update_file", cls: "change" },
        { name: "frobnicate", cls: "permanent" },
        { name: "read_and_delete", cls: "permanent" },
      ];
      const expected = {
        changes: { read: false, change: true, permanent: true },
        always: { read: true, change: true, permanent: true },
        never: { read: false, change: false, permanent: false },
      } as const;
      for (const mode of modes) {
        const updated = updateConnector(db, row.id, { approval: mode });
        if (updated === null) throw new Error("row vanished");
        manager.apply(updated);
        for (const tool of tools) {
          const before = connectorCalls(server).length;
          const result = await callsFor(tool.name, { path: "x" });
          const asked = result.approval !== undefined;
          expect(asked, `${mode} ${tool.name}`).toBe(expected[mode][tool.cls]);
          if (asked) {
            expect(result.output).toBe("error: this action needs the owner's approval first");
            expect(result.approval?.toolClass).toBe(tool.cls);
            expect(connectorCalls(server).length).toBe(before);
          } else {
            expect(connectorCalls(server).length).toBe(before + 1);
          }
        }
      }
      expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);

      const changed = updateConnector(db, row.id, { approval: "never" });
      if (changed === null) throw new Error("row vanished");
      manager.apply(changed);
      const ran = await callsFor("frobnicate");
      expect(ran.approval).toBeUndefined();
      expect(ran.ok).toBe(true);
      expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(1);
    } finally {
      await manager.shutdown();
      db.close();
    }
  });

  test("tool titles and annotation hints come from the MCP tool metadata", async () => {
    const server = mock({
      tools: [
        { ...DELETE_FILE, title: "  Custom delete title  " },
        { name: "annotated_read", description: "Read.", annotations: { readOnlyHint: true, title: "  Annotation title  " }, inputSchema: { type: "object", properties: {} } },
        { name: "long_title", description: "Long.", title: "x".repeat(150), inputSchema: { type: "object", properties: {} } },
      ],
    });
    const db = openDatabase(":memory:");
    const row = insertConnector(db, {
      id: "titles",
      name: "Titles",
      transport: "streamable-http",
      url: server.url,
      headers: {},
      approval: "always",
    });
    const manager = new ConnectorManager({ db, limits: { connectTimeoutMs: 1000, callTimeoutMs: 1000, prepareWaitMs: 800 } });
    try {
      const toolset = await manager.prepare(new AbortController().signal);
      const deleted = await toolset.call("mcp__titles__delete_file", JSON.stringify({ path: "/x" }), new AbortController().signal);
      expect(deleted.approval?.toolTitle).toBe("Custom delete title");
      expect(deleted.approval?.toolClass).toBe("permanent");
      const annotated = await toolset.call("mcp__titles__annotated_read", "{}", new AbortController().signal);
      expect(annotated.approval?.toolTitle).toBe("Annotation title");
      expect(annotated.approval?.toolClass).toBe("read");
      const long = await toolset.call("mcp__titles__long_title", "{}", new AbortController().signal);
      expect(long.approval?.toolTitle).toHaveLength(100);
      const described = manager.describe("titles");
      expect(described?.approval).toBe("always");
      expect(described?.tools.map((tool) => [tool.name, tool.access])).toEqual([
        ["delete_file", "permanent"],
        ["annotated_read", "read"],
        ["long_title", "permanent"],
      ]);
      const updated = updateConnector(db, row.id, { approval: "changes" });
      if (updated !== null) manager.apply(updated);
      const read = await toolset.call("mcp__titles__annotated_read", "{}", new AbortController().signal);
      expect(read.approval).toBeUndefined();
      expect(read.ok).toBe(true);
    } finally {
      await manager.shutdown();
      db.close();
    }
  });

  test("a tool no longer in the live list counts as permanent and asks without contacting", async () => {
    const first = mock({ tools: [READ_FILE] });
    const second = mock({ tools: [UPDATE_FILE] });
    const db = openDatabase(":memory:");
    const row = insertConnector(db, {
      id: "swap",
      name: "Swap",
      transport: "streamable-http",
      url: first.url,
      headers: {},
    });
    const manager = new ConnectorManager({ db, limits: { connectTimeoutMs: 1000, callTimeoutMs: 1000, prepareWaitMs: 800 } });
    try {
      const toolset = await manager.prepare(new AbortController().signal);
      const updated = updateConnector(db, row.id, { url: second.url });
      if (updated === null) throw new Error("row vanished");
      manager.apply(updated);
      await manager.refresh(row.id);
      const result = await toolset.call("mcp__swap__read_file", JSON.stringify({ path: "x" }), new AbortController().signal);
      expect(result.approval).toBeDefined();
      expect(result.approval?.toolClass).toBe("permanent");
      expect(connectorCalls(second)).toHaveLength(0);
    } finally {
      await manager.shutdown();
      db.close();
    }
  });
});

describe("chat approvals end to end", () => {
  test("ask, approve over HTTP, run exactly once with stored arguments and post the result", async () => {
    const server = mock({ tools: ALL_TOOLS });
    const h = await startFlow({
      calls: [
        { events: toolCall("mcp__mock__delete_file", { path: "/x", force: true }) },
        { events: sendMessageCall("Waiting for your answer.") },
        { events: textThenFinish("Deleted /x.") },
      ],
      connector: { url: server.url },
    });
    await sendChatTurn(h.base, h.chatId ?? "");
    expect(connectorCalls(server)).toHaveLength(0);
    const pending = await listApprovals(h.base, `?chatId=${h.chatId ?? ""}`);
    expect(pending).toHaveLength(1);
    const approval = pending[0];
    if (approval === undefined) throw new Error("missing approval");
    expect(approval).toMatchObject({
      chatId: h.chatId,
      kind: "action",
      title: "Delete file?",
      detail: "Can't be undone",
      actionLabel: "Delete",
      risk: "permanent",
      connectorId: "mock",
      connectorName: "Mock",
      toolName: "delete_file",
      status: "pending",
      execution: "none",
      facts: [
        { label: "Path", value: "/x" },
        { label: "Force", value: "Yes" },
      ],
    });
    const detailResponse = await fetch(`${h.base}/v1/approvals/${approval.id}`);
    expect(((await detailResponse.json()) as { approval: { arguments: unknown } }).approval.arguments).toEqual({
      path: "/x",
      force: true,
    });
    expect(visibleTexts(h.db, h.chatId ?? "")).toEqual(["Do it.", "Waiting for your answer."]);
    expect(approvalBlocks(h.db, h.chatId ?? "")).toEqual([]);

    const approved = await answer(h.base, approval.id, { decision: "approve" });
    expect(approved.status).toBe(200);
    expect((approved.json["approval"] as Record<string, unknown>)["status"]).toBe("approved");
    await waitFor(() => {
      const list = h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM tasks WHERE status = 'completed'").get();
      return (list?.n ?? 0) === 1;
    });
    expect(connectorCalls(server)).toHaveLength(1);
    expect(callParams(server, 0)).toEqual({ name: "delete_file", arguments: { path: "/x", force: true } });
    expect(getApproval(h.db, approval.id)).toMatchObject({ status: "approved", execution: "succeeded" });
    expect(visibleTexts(h.db, h.chatId ?? "")).toEqual(["Do it.", "Waiting for your answer.", "Deleted /x."]);
    expect(approvalBlocks(h.db, h.chatId ?? "")).toEqual([
      { type: "approval", approvalId: approval.id, title: "Delete file", state: "approved", answeredAt: expect.any(String) },
    ]);
    const task = await jsonReq(h.base, "GET", `/v1/tasks?chatId=${h.chatId ?? ""}&limit=1`);
    const tasks = task.json["tasks"] as Task[];
    expect(tasks).toHaveLength(1);
    expect(tasks[0]?.title).toBe("Delete file");
  });

  test("deny never contacts the connector and writes the record line", async () => {
    const server = mock({ tools: ALL_TOOLS });
    const h = await startFlow({
      calls: [
        { events: toolCall("mcp__mock__delete_file", { path: "/keep" }) },
        { events: sendMessageCall("Waiting.") },
      ],
      connector: { url: server.url },
    });
    await sendChatTurn(h.base, h.chatId ?? "");
    const [approval] = await listApprovals(h.base, `?chatId=${h.chatId ?? ""}&status=pending`);
    if (approval === undefined) throw new Error("missing approval");
    const denied = await answer(h.base, approval.id, { decision: "deny" });
    expect(denied.status).toBe(200);
    await Bun.sleep(30);
    expect(connectorCalls(server)).toEqual([]);
    expect(getApproval(h.db, approval.id)?.status).toBe("denied");
    expect(getApproval(h.db, approval.id)?.execution).toBe("none");
    const tasks = h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM tasks").get()?.n;
    expect(tasks).toBe(0);
    expect(approvalBlocks(h.db, h.chatId ?? "")).toEqual([
      { type: "approval", approvalId: approval.id, title: "Delete file", state: "denied", answeredAt: expect.any(String) },
    ]);
  });
});

describe("task approvals end to end", () => {
  test("a waiting task frees its slot, resumes its transcript after approval and runs once", async () => {
    const server = mock({ tools: ALL_TOOLS });
    const h = await startFlow({
      calls: [
        { events: toolCall("mcp__mock__delete_file", { path: "/task" }) },
        { events: textThenFinish("Other task done.") },
        { events: textThenFinish("Task one done.") },
      ],
      connector: { url: server.url },
      taskConcurrency: 1,
    });
    const first = await createTask(h.base, h.botId ?? "", h.chatId, "Task one");
    await waitFor(() => getTask(h.db, first.id)?.status === "waiting_approval", 4000, "waiting task");
    expect(connectorCalls(server)).toHaveLength(0);
    const progress = listTaskEvents(h.db, first.id, 10).map((event) => [event.type, event.message]);
    expect(progress).toEqual([
      ["created", ""],
      ["started", ""],
      ["progress", "Asked you: Delete file?"],
    ]);
    const second = await createTask(h.base, h.botId ?? "", h.chatId, "Task two");
    await waitFor(() => getTask(h.db, second.id)?.status === "completed", 4000, "second task");
    expect(getTask(h.db, second.id)?.result).toBe("Other task done.");
    const approvals = await listApprovals(h.base, `?taskId=${first.id}`);
    expect(approvals).toHaveLength(1);
    const approval = approvals[0];
    if (approval === undefined) throw new Error("missing approval");
    expect(approval.title).toBe("Delete file?");
    const approved = await answer(h.base, approval.id, { decision: "approve" });
    expect(approved.status).toBe(200);
    await waitFor(() => getTask(h.db, first.id)?.status === "completed", 4000, "first task");
    expect(getTask(h.db, first.id)?.result).toBe("Task one done.");
    expect(connectorCalls(server)).toHaveLength(1);
    expect(callParams(server, 0)).toEqual({ name: "delete_file", arguments: { path: "/task" } });
    expect(listTaskEvents(h.db, first.id, 20).map((event) => event.type)).toEqual([
      "created",
      "started",
      "progress",
      "progress",
      "completed",
    ]);
    const resumed = h.driver.requests[2];
    expect(resumed?.messages).toEqual([
      { role: "user", text: "Task one\n\nDo it." },
      {
        role: "assistant",
        text: "",
        toolCalls: [{ id: "call_0", name: "mcp__mock__delete_file", arguments: '{"path":"/task"}' }],
      },
      { role: "tool", callId: "call_0", output: "ok" },
    ]);
  });

  test("two gated calls in one reply ask one after the other", async () => {
    const server = mock({ tools: ALL_TOOLS });
    const h = await startFlow({
      calls: [
        {
          events: multiToolCall([
            { index: 0, name: "mcp__mock__delete_file", args: { path: "/a" } },
            { index: 1, name: "mcp__mock__update_file", args: { path: "/b" } },
          ]),
        },
        { events: textThenFinish("Both done.") },
      ],
      connector: { url: server.url },
    });
    const task = await createTask(h.base, h.botId ?? "", h.chatId, "Two calls");
    await waitFor(() => getTask(h.db, task.id)?.status === "waiting_approval", 4000, "first wait");
    const first = (await listApprovals(h.base, `?taskId=${task.id}`))[0];
    if (first === undefined) throw new Error("missing first approval");
    expect(first.toolName).toBe("delete_file");
    expect(connectorCalls(server)).toHaveLength(0);
    expect((await answer(h.base, first.id, { decision: "approve" })).status).toBe(200);
    await waitUntilApprovals(h, task.id, 2);
    const approvals = await listApprovals(h.base, `?taskId=${task.id}`);
    expect(approvals.map((item) => item.toolName).sort()).toEqual(["delete_file", "update_file"]);
    expect(approvals.find((item) => item.toolName === "delete_file")?.status).toBe("approved");
    expect(approvals.find((item) => item.toolName === "update_file")?.status).toBe("pending");
    expect(getTask(h.db, task.id)?.status).toBe("waiting_approval");
    expect(connectorCalls(server)).toHaveLength(1);
    expect(callParams(server, 0)).toEqual({ name: "delete_file", arguments: { path: "/a" } });
    const second = approvals.find((item) => item.toolName === "update_file");
    if (second === undefined) throw new Error("missing second approval");
    expect((await answer(h.base, second.id, { decision: "approve" })).status).toBe(200);
    await waitFor(() => getTask(h.db, task.id)?.status === "completed", 4000, "task finished");
    expect(getTask(h.db, task.id)?.result).toBe("Both done.");
    expect(connectorCalls(server)).toHaveLength(2);
    expect(callParams(server, 1)).toEqual({ name: "update_file", arguments: { path: "/b" } });
    expect(h.driver.requests).toHaveLength(2);
  });

  test("a denied task sees the refusal and continues without running the action", async () => {
    const server = mock({ tools: ALL_TOOLS });
    const h = await startFlow({
      calls: [
        { events: toolCall("mcp__mock__delete_file", { path: "/no" }) },
        { events: textThenFinish("Not deleted.") },
      ],
      connector: { url: server.url },
    });
    const task = await createTask(h.base, h.botId ?? "", h.chatId, "Deny task");
    await waitFor(() => getTask(h.db, task.id)?.status === "waiting_approval", 4000, "waiting");
    const [approval] = await listApprovals(h.base, `?taskId=${task.id}`);
    if (approval === undefined) throw new Error("missing approval");
    expect((await answer(h.base, approval.id, { decision: "deny" })).status).toBe(200);
    await waitFor(() => getTask(h.db, task.id)?.status === "completed", 4000, "completed");
    expect(getTask(h.db, task.id)?.result).toBe("Not deleted.");
    expect(connectorCalls(server)).toHaveLength(0);
    expect(h.driver.requests[1]?.messages.at(-1)).toEqual({
      role: "tool",
      callId: "call_0",
      output: DENIED_ACTION_OUTPUT,
    });
  });

  test("finish_task is refused when the same reply also waited, before or after the waiting call", async () => {
    const beforeServer = mock({ tools: ALL_TOOLS });
    const before = await startFlow({
      calls: [
        {
          events: multiToolCall([
            { index: 0, name: "finish_task", args: { result: "early" } },
            { index: 1, name: "mcp__mock__delete_file", args: { path: "/before" } },
          ]),
        },
        { events: textThenFinish("Finished after trying again.") },
      ],
      connector: { url: beforeServer.url },
    });
    const firstTask = await createTask(before.base, before.botId ?? "", before.chatId, "Finish before");
    await waitFor(() => getTask(before.db, firstTask.id)?.status === "waiting_approval", 4000, "waiting before");
    const beforeApproval = (await listApprovals(before.base, `?taskId=${firstTask.id}`))[0];
    if (beforeApproval === undefined) throw new Error("missing approval");
    expect((await answer(before.base, beforeApproval.id, { decision: "approve" })).status).toBe(200);
    await waitFor(() => getTask(before.db, firstTask.id)?.status === "completed", 4000, "finished before");
    expect(getTask(before.db, firstTask.id)?.result).toBe("Finished after trying again.");
    const finishResult = before.driver.requests[1]?.messages.find(
      (message) => message.role === "tool" && message.callId === "call_0",
    );
    expect(finishResult).toMatchObject({
      role: "tool",
      callId: "call_0",
      output: "error: an action was waiting for an answer, so the task is not finished. Look at the results and call finish_task again.",
    });

    const afterServer = mock({ tools: ALL_TOOLS });
    const after = await startFlow({
      calls: [
        {
          events: multiToolCall([
            { index: 0, name: "mcp__mock__delete_file", args: { path: "/after" } },
            { index: 1, name: "finish_task", args: { result: "early" } },
          ]),
        },
        { events: textThenFinish("Finished later.") },
      ],
      connector: { url: afterServer.url },
    });
    const secondTask = await createTask(after.base, after.botId ?? "", after.chatId, "Finish after");
    await waitFor(() => getTask(after.db, secondTask.id)?.status === "waiting_approval", 4000, "waiting after");
    expect(getTask(after.db, secondTask.id)?.status).not.toBe("completed");
    const afterApproval = (await listApprovals(after.base, `?taskId=${secondTask.id}`))[0];
    if (afterApproval === undefined) throw new Error("missing approval");
    expect((await answer(after.base, afterApproval.id, { decision: "approve" })).status).toBe(200);
    await waitFor(() => getTask(after.db, secondTask.id)?.status === "completed", 4000, "finished after");
    expect(getTask(after.db, secondTask.id)?.result).toBe("Finished later.");
    const laterFinish = after.driver.requests[1]?.messages.find(
      (message) => message.role === "tool" && message.callId === "call_1",
    );
    expect(laterFinish).toMatchObject({
      role: "tool",
      callId: "call_1",
      output: "error: an action was waiting for an answer, so the task is not finished. Look at the results and call finish_task again.",
    });
  });
});

async function waitUntilApprovals(h: Flow, taskId: string, count: number): Promise<void> {
  const deadline = Date.now() + 4000;
  while (Date.now() < deadline) {
    const rows = await listApprovals(h.base, `?taskId=${taskId}`);
    if (rows.length >= count) return;
    await Bun.sleep(10);
  }
  throw new Error("timed out waiting for approvals");
}

describe("approval choice flow", () => {
  test("chat choices validate the option, continue in a task and record the choice", async () => {
    const h = await startFlow({
      calls: [
        {
          events: toolCall("ask_choice", {
            question: "Which route?",
            detail: "Pick one.",
            options: [{ label: "Brightwell", detail: "The fast one" }, { label: "Other" }],
            recommended: 1,
            actionLabel: "Take it",
          }),
        },
        { events: sendMessageCall("Waiting for your choice.") },
        { events: textThenFinish("Route set.") },
      ],
    });
    await sendChatTurn(h.base, h.chatId ?? "");
    const [approval] = await listApprovals(h.base, `?chatId=${h.chatId ?? ""}`);
    if (approval === undefined) throw new Error("missing approval");
    expect(approval).toMatchObject({
      kind: "choice",
      title: "Which route?",
      detail: "Pick one.",
      actionLabel: "Take it",
      recommendedOptionId: "1",
      selectedOptionId: null,
      risk: "normal",
      execution: "none",
      facts: [],
      factsCut: false,
    });
    expect(approval.options).toEqual([
      { id: "1", label: "Brightwell", detail: "The fast one" },
      { id: "2", label: "Other", detail: "" },
    ]);
    expect((await answer(h.base, approval.id, { decision: "approve", optionId: "9" })).status).toBe(400);
    expect((await answer(h.base, approval.id, { decision: "approve" })).status).toBe(400);
    expect(getApproval(h.db, approval.id)?.status).toBe("pending");
    expect((await answer(h.base, approval.id, { decision: "approve", optionId: "1" })).status).toBe(200);
    await waitFor(() => {
      const row = h.db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM tasks WHERE status = 'completed'").get();
      return (row?.n ?? 0) === 1;
    });
    expect(visibleTexts(h.db, h.chatId ?? "")).toEqual(["Do it.", "Waiting for your choice.", "Route set."]);
    expect(approvalBlocks(h.db, h.chatId ?? "")).toEqual([
      {
        type: "approval",
        approvalId: approval.id,
        title: "Which route",
        state: "approved",
        choice: "Brightwell",
        answeredAt: expect.any(String),
      },
    ]);
    expect(h.driver.requests[2]?.messages.at(-1)).toEqual({
      role: "tool",
      callId: "call_0",
      output: "The user chose: Brightwell (option 1).",
    });
  });

  test("task choices pass the recommended option and use the chosen option on resume", async () => {
    const h = await startFlow({
      calls: [
        {
          events: toolCall("ask_choice", {
            question: "Which colour?",
            options: [{ label: "Blue" }, { label: "Green" }],
            recommended: 2,
          }),
        },
        { events: textThenFinish("Painted green.") },
      ],
    });
    const task = await createTask(h.base, h.botId ?? "", h.chatId, "Colour");
    await waitFor(() => getTask(h.db, task.id)?.status === "waiting_approval", 4000, "waiting");
    const [approval] = await listApprovals(h.base, `?taskId=${task.id}`);
    if (approval === undefined) throw new Error("missing approval");
    expect(approval.recommendedOptionId).toBe("2");
    expect(approval.actionLabel).toBe("Choose");
    expect((await answer(h.base, approval.id, { decision: "approve", optionId: "2" })).status).toBe(200);
    await waitFor(() => getTask(h.db, task.id)?.status === "completed", 4000, "completed");
    expect(getTask(h.db, task.id)?.result).toBe("Painted green.");
    expect(h.driver.requests[1]?.messages.at(-1)).toEqual({
      role: "tool",
      callId: "call_0",
      output: "The user chose: Green (option 2).",
    });
    expect(listTaskEvents(h.db, task.id, 10).map((event) => [event.type, event.message])).toContainEqual([
      "progress",
      "You chose: Green",
    ]);
  });

  test("a denied task choice tells the model none were chosen", async () => {
    const h = await startFlow({
      calls: [
        {
          events: toolCall("ask_choice", {
            question: "Which colour?",
            options: [{ label: "Blue" }, { label: "Green" }],
          }),
        },
        { events: textThenFinish("No colour picked.") },
      ],
    });
    const task = await createTask(h.base, h.botId ?? "", h.chatId, "Colour deny");
    await waitFor(() => getTask(h.db, task.id)?.status === "waiting_approval", 4000, "waiting");
    const [approval] = await listApprovals(h.base, `?taskId=${task.id}`);
    if (approval === undefined) throw new Error("missing approval");
    expect((await answer(h.base, approval.id, { decision: "deny" })).status).toBe(200);
    await waitFor(() => getTask(h.db, task.id)?.status === "completed", 4000, "completed");
    expect(h.driver.requests[1]?.messages.at(-1)).toEqual({
      role: "tool",
      callId: "call_0",
      output: "The user chose none of these.",
    });
  });
});

describe("approval restarts, cancellation and connector changes", () => {
  test("a pending approval survives a restart and executes once after the answer", async () => {
    const dir = tempDir();
    const path = join(dir, "taps.sqlite");
    const server = mock({ tools: ALL_TOOLS });
    const first = await startFlow({ dbPath: path, calls: [{ events: toolCall("mcp__mock__delete_file", { path: "/restart" }) }], connector: { url: server.url } });
    const task = await createTask(first.base, first.botId ?? "", first.chatId, "Restart task");
    await waitFor(() => getTask(first.db, task.id)?.status === "waiting_approval", 4000, "waiting");
    const approvalId = (await listApprovals(first.base, `?taskId=${task.id}`))[0]?.id;
    if (approvalId === undefined) throw new Error("missing approval");
    expect(connectorCalls(server)).toHaveLength(0);
    const botId = first.botId ?? "";
    const chatId = first.chatId ?? "";
    await stopFlow(first);

    const second = await startFlow({
      dbPath: path,
      calls: [{ events: textThenFinish("Done after restart.") }],
      bot: false,
      recover: true,
    });
    expect(getTask(second.db, task.id)?.status).toBe("waiting_approval");
    expect((await listApprovals(second.base, `?taskId=${task.id}`)).map((item) => item.id)).toEqual([approvalId]);
    expect((await answer(second.base, approvalId, { decision: "approve" })).status).toBe(200);
    await waitFor(() => getTask(second.db, task.id)?.status === "completed", 4000, "resumed task");
    expect(getTask(second.db, task.id)?.result).toBe("Done after restart.");
    expect(connectorCalls(server)).toHaveLength(1);
    expect(callParams(server, 0)).toEqual({ name: "delete_file", arguments: { path: "/restart" } });
    expect(getBot(second.db, botId)?.id).toBe(botId);
    expect(getChat(second.db, chatId)?.id).toBe(chatId);
  });

  test("approval answered before a restart keeps the checkpoint and runs once after restart", async () => {
    const dir = tempDir();
    const path = join(dir, "taps.sqlite");
    const server = mock({ tools: ALL_TOOLS });
    const first = await startFlow({ dbPath: path, calls: [{ events: toolCall("mcp__mock__delete_file", { path: "/queued" }) }], connector: { url: server.url } });
    const task = await createTask(first.base, first.botId ?? "", first.chatId, "Queued");
    await waitFor(() => getTask(first.db, task.id)?.status === "waiting_approval", 4000, "waiting");
    const approvalId = (await listApprovals(first.base, `?taskId=${task.id}`))[0]?.id;
    if (approvalId === undefined) throw new Error("missing approval");
    await stopFlow(first);

    const middleDb = openDatabase(path);
    const events = new TaskEvents();
    const manager = new ConnectorManager({ db: middleDb, limits: { prepareWaitMs: 200 } });
    const service = new ApprovalService({ db: middleDb, events, connectors: manager });
    try {
      const approve = service.answer(approvalId, { decision: "approve" });
      expect(approve.status).toBe("approved");
      expect(approve.execution).toBe("ready");
      expect(getTask(middleDb, task.id)?.status).toBe("queued");
      expect(getCheckpoint(middleDb, task.id)).not.toBeNull();
    } finally {
      service.stop();
      await manager.shutdown();
      middleDb.close();
    }

    const second = await startFlow({
      dbPath: path,
      calls: [{ events: textThenFinish("Ran once.") }],
      bot: false,
      recover: true,
    });
    await waitFor(() => getTask(second.db, task.id)?.status === "completed", 4000, "resumed");
    expect(getTask(second.db, task.id)?.result).toBe("Ran once.");
    expect(connectorCalls(server)).toHaveLength(1);
    expect(callParams(server, 0)).toEqual({ name: "delete_file", arguments: { path: "/queued" } });
    expect(getApproval(second.db, approvalId)?.execution).toBe("succeeded");
    expect(getCheckpoint(second.db, task.id)).toBeNull();
  });

  test("a restart during execution never runs the action again and marks execution unknown", async () => {
    const dir = tempDir();
    const path = join(dir, "taps.sqlite");
    const server = mock({
      tools: ALL_TOOLS,
      delayFor(message) {
        return message["method"] === "tools/call" ? 3000 : 0;
      },
    });
    const first = await startFlow({ dbPath: path, calls: [{ events: toolCall("mcp__mock__delete_file", { path: "/slow" }) }], connector: { url: server.url } });
    const task = await createTask(first.base, first.botId ?? "", first.chatId, "Slow");
    await waitFor(() => getTask(first.db, task.id)?.status === "waiting_approval", 4000, "waiting");
    const approvalId = (await listApprovals(first.base, `?taskId=${task.id}`))[0]?.id;
    if (approvalId === undefined) throw new Error("missing approval");
    expect((await answer(first.base, approvalId, { decision: "approve" })).status).toBe(200);
    await waitFor(() => connectorCalls(server).length === 1, 4000, "connector call");
    await stopFlow(first);
    expect(connectorCalls(server)).toHaveLength(1);

    const second = await startFlow({ dbPath: path, calls: [], bot: false, recover: true });
    await waitFor(() => getApproval(second.db, approvalId)?.execution === "unknown", 4000, "unknown execution");
    await Bun.sleep(50);
    expect(connectorCalls(server)).toHaveLength(1);
    expect(getApproval(second.db, approvalId)?.execution).toBe("unknown");
    const failed = getTask(second.db, task.id);
    expect(failed?.status).toBe("failed");
    expect(failed?.error?.code).toBe("interrupted");
  });

  test("a corrupt checkpoint fails the task with internal_error and executes nothing", async () => {
    const server = mock({ tools: ALL_TOOLS });
    const h = await startFlow({
      calls: [{ events: toolCall("mcp__mock__delete_file", { path: "/corrupt" }) }],
      connector: { url: server.url },
    });
    const task = await createTask(h.base, h.botId ?? "", h.chatId, "Corrupt");
    await waitFor(() => getTask(h.db, task.id)?.status === "waiting_approval", 4000, "waiting");
    const approvalId = (await listApprovals(h.base, `?taskId=${task.id}`))[0]?.id;
    if (approvalId === undefined) throw new Error("missing approval");
    const requestsBefore = server.requests.length;
    h.db.run("UPDATE task_checkpoints SET state_json = ? WHERE task_id = ?", ['{"bad":true}', task.id]);
    expect((await answer(h.base, approvalId, { decision: "approve" })).status).toBe(200);
    await waitFor(() => getTask(h.db, task.id)?.status === "failed", 4000, "failed corrupt");
    expect(getTask(h.db, task.id)?.error?.code).toBe("internal_error");
    expect(getCheckpoint(h.db, task.id)).toBeNull();
    expect(connectorCalls(server)).toHaveLength(0);
    expect(server.requests).toHaveLength(requestsBefore);
    expect((await listApprovals(h.base, `?taskId=${task.id}`))[0]?.execution).toBe("skipped");
  });

  test("a task cancel cancels pending approval and skips an approved-but-not-started action", async () => {
    const server = mock({ tools: ALL_TOOLS });
    const h = await startFlow({
      calls: [{ events: toolCall("mcp__mock__delete_file", { path: "/cancel" }) }],
      connector: { url: server.url },
    });
    const task = await createTask(h.base, h.botId ?? "", h.chatId, "Cancel pending");
    await waitFor(() => getTask(h.db, task.id)?.status === "waiting_approval", 4000, "waiting");
    const approvalId = (await listApprovals(h.base, `?taskId=${task.id}`))[0]?.id;
    if (approvalId === undefined) throw new Error("missing approval");
    const canceled = await jsonReq(h.base, "POST", `/v1/tasks/${task.id}/cancel`, {});
    expect(canceled.status).toBe(200);
    expect(getApproval(h.db, approvalId)?.status).toBe("canceled");
    expect(getCheckpoint(h.db, task.id)).toBeNull();
    expect(connectorCalls(server)).toHaveLength(0);

    const db = openDatabase(":memory:");
    const events = new TaskEvents();
    const manager = new ConnectorManager({ db, config: [{ id: "mock", name: "Mock", enabled: true, transport: "streamable-http", url: server.url, headers: {} }] });
    const connectors = manager;
    const service = new ApprovalService({ db, events, connectors });
    const runner = new TaskRunner({ db, providers: new ProviderRegistry([]), events, connectors, approvals: service });
    try {
      const bot = insertBot(db, { name: "B", instructions: "", provider: "mock", model: "m" });
      const chat = insertChat(db, { botId: bot.id, title: "c" });
      const task2 = insertTask(db, { botId: bot.id, chatId: chat.id, title: "T", prompt: "P" });
      claimNextQueuedTask(db);
      const call = { id: "call_x", name: "mcp__mock__delete_file", arguments: '{"path":"/skip"}' };
      const request = {
        connectorId: "mock",
        connectorName: "Mock",
        toolName: "delete_file",
        toolTitle: null,
        args: { path: "/skip" },
        toolClass: "permanent" as const,
        connectionHash: connectorConnectionHash({ id: "mock", name: "Mock", enabled: true, transport: "streamable-http", url: server.url, headers: {} }),
      };
      const approval = service.requestForTask({
        task: getTask(db, task2.id)!,
        call,
        request,
        checkpoint: {
          version: 1,
          transcript: [
            { role: "user", text: "T\n\nP" },
            { role: "assistant", text: "", toolCalls: [call] },
          ],
          steps: 1,
          nudged: false,
          reply: { text: "", calls: [call], outputs: [], index: 0 },
        },
      });
      if (approval === null) throw new Error("missing approval");
      service.answer(approval.id, { decision: "approve" });
      expect(getTask(db, task2.id)?.status).toBe("queued");
      expect(getApproval(db, approval.id)?.execution).toBe("ready");
      const canceled2 = runner.cancel(task2.id);
      expect(canceled2?.status).toBe("canceled");
      expect(getApproval(db, approval.id)?.execution).toBe("skipped");
      expect(getCheckpoint(db, task2.id)).toBeNull();
    } finally {
      service.stop();
      await runner.shutdown();
      await manager.shutdown();
      db.close();
    }
  });

  test("connector disabled, removed or pointed elsewhere after asking is not executed", async () => {
    const scenarios: readonly {
      readonly name: string;
      readonly setup: (base: string, server: MockMcp, second: MockMcp) => Promise<void>;
    }[] = [
      { name: "disabled", setup: async (base) => {
        expect((await jsonReq(base, "PATCH", "/v1/connectors/mock", { enabled: false })).status).toBe(200);
      } },
      { name: "removed", setup: async (base) => {
        expect((await jsonReq(base, "DELETE", "/v1/connectors/mock")).status).toBe(204);
      } },
      { name: "moved", setup: async (base, _server, second) => {
        expect((await jsonReq(base, "PATCH", "/v1/connectors/mock", { url: second.url })).status).toBe(200);
      } },
    ];
    for (const scenario of scenarios) {
      const server = mock({ tools: ALL_TOOLS });
      const second = mock({ tools: ALL_TOOLS });
      const h = await startFlow({
        calls: [
          { events: toolCall("mcp__mock__delete_file", { path: `/${scenario.name}` }) },
          { events: textThenFinish(`Handled ${scenario.name}.`) },
        ],
        connector: { url: server.url },
      });
      const task = await createTask(h.base, h.botId ?? "", h.chatId, `Task ${scenario.name}`);
      await waitFor(() => getTask(h.db, task.id)?.status === "waiting_approval", 4000, `${scenario.name} waiting`);
      const approvalId = (await listApprovals(h.base, `?taskId=${task.id}`))[0]?.id;
      if (approvalId === undefined) throw new Error("missing approval");
      await scenario.setup(h.base, server, second);
      expect((await answer(h.base, approvalId, { decision: "approve" })).status).toBe(200);
      await waitFor(() => getTask(h.db, task.id)?.status === "completed", 4000, `${scenario.name} completed`);
      expect(connectorCalls(server)).toHaveLength(0);
      expect(connectorCalls(second)).toHaveLength(0);
      expect(getApproval(h.db, approvalId)?.execution).toBe("failed");
      const result = getTask(h.db, task.id)?.result ?? "";
      expect(result).toBe(`Handled ${scenario.name}.`);
      const toolResult = h.driver.requests[1]?.messages.at(-1);
      expect(toolResult?.role).toBe("tool");
      if (toolResult?.role === "tool") {
        expect(toolResult.output).toStartWith("error: ");
        if (scenario.name === "disabled") expect(toolResult.output).toBe("error: this connector is turned off");
        if (scenario.name === "removed") expect(toolResult.output).toBe("error: this connector was removed");
        if (scenario.name === "moved") expect(toolResult.output).toBe("error: this connector was changed after the approval");
      }
      await stopFlow(h);
    }
  });

  test("expired approval answers 409 and fails the task with the fixed reason", async () => {
    let now = "2026-01-01T00:00:00.000Z";
    const server = mock({ tools: ALL_TOOLS });
    const h = await startFlow({
      calls: [{ events: toolCall("mcp__mock__delete_file", { path: "/old" }) }],
      connector: { url: server.url },
      approvals: { now: () => now, ttlMs: 1000, sweepMs: 60_000 },
    });
    await h.app.recoverTasks();
    const turn = insertTurn(h.db, { chatId: h.chatId ?? "", provider: "mock", model: "m" });
    h.db.run("UPDATE turns SET status = 'completed', finished_at = ? WHERE id = ?", ["2026-01-01T00:00:00.000Z", turn.id]);
    const task = await createTask(h.base, h.botId ?? "", h.chatId, "Expire");
    await waitFor(() => getTask(h.db, task.id)?.status === "waiting_approval", 4000, "waiting");
    const approvalId = (await listApprovals(h.base, `?taskId=${task.id}`))[0]?.id;
    if (approvalId === undefined) throw new Error("missing approval");
    now = "2026-01-01T00:00:01.001Z";
    const expired = await answer(h.base, approvalId, { decision: "approve" });
    expect(expired.status).toBe(409);
    expect(expired.json).toEqual({ error: "approval_expired", message: "This question has expired." });
    expect(getTask(h.db, task.id)).toMatchObject({
      status: "failed",
      error: { code: "approval_expired", message: "Nobody answered within 24 hours, so nothing was done." },
    });
    expect(getApproval(h.db, approvalId)?.status).toBe("expired");
    expect(connectorCalls(server)).toHaveLength(0);
    expect(approvalBlocks(h.db, h.chatId ?? "")).toEqual([
      { type: "approval", approvalId, title: "Delete file", state: "denied", outcome: "expired" },
    ]);
  });
});

describe("approval events and configuration", () => {
  class SseReader {
    private readonly reader: ReadableStreamDefaultReader<Uint8Array>;
    private readonly decoder = new TextDecoder();
    private buffer = "";

    constructor(response: Response) {
      if (response.body === null) throw new Error("expected a response body");
      this.reader = response.body.getReader() as ReadableStreamDefaultReader<Uint8Array>;
    }

    async nextEvent(): Promise<{ id: string; event: string; data: Record<string, unknown> }> {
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

    async close(): Promise<void> {
      await this.reader.cancel().catch(() => {});
    }
  }

  test("approval events arrive on task and task-collection streams and never close them early", async () => {
    let openGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      openGate = resolve;
    });
    const h = await startFlow({
      calls: [
        {
          gate,
          events: toolCall("ask_choice", {
            question: "Stream choice?",
            options: [{ label: "Yes" }, { label: "No" }],
          }),
        },
        { events: textThenFinish("Done streaming.") },
      ],
    });
    const allResponse = await fetch(`${h.base}/v1/tasks/events?chatId=${h.chatId ?? ""}`);
    const allReader = new SseReader(allResponse);
    const task = await createTask(h.base, h.botId ?? "", h.chatId, "Stream task");
    const taskResponse = await fetch(`${h.base}/v1/tasks/${task.id}/events`);
    const taskReader = new SseReader(taskResponse);
    const allTypes: string[] = [];
    const taskTypes: string[] = [];
    const collectUntilFinal = async (reader: SseReader, types: string[]): Promise<void> => {
      while (true) {
        const event = await reader.nextEvent();
        types.push(event.event);
        if (event.event === "task.completed" || event.event === "task.failed" || event.event === "task.canceled") return;
      }
    };
    const allDone = collectUntilFinal(allReader, allTypes);
    const taskDone = collectUntilFinal(taskReader, taskTypes);
    openGate();
    await waitFor(() => getTask(h.db, task.id)?.status === "waiting_approval", 4000, "waiting");
    const approvalId = (
      await listApprovals(h.base, `?taskId=${task.id}`)
    )[0]?.id;
    if (approvalId === undefined) throw new Error("missing approval");
    await answer(h.base, approvalId, { decision: "approve", optionId: "1" });
    await Promise.all([allDone, taskDone]);
    expect(allTypes).toContain("approval.created");
    expect(allTypes).toContain("approval.updated");
    expect(allTypes).toContain("task.completed");
    expect(taskTypes).toContain("approval.created");
    expect(taskTypes).toContain("approval.updated");
    expect(taskTypes).toContain("task.completed");
    expect(taskTypes.at(-1)).toBe("task.completed");
    await allReader.close();
  });

  test("config connector approval can be patched, rejects other fields and survives restart", async () => {
    const dir = tempDir();
    const path = join(dir, "taps.sqlite");
    const server = mock({ tools: [READ_FILE] });
    const config: readonly Connector[] = [
      { id: "cfg", name: "Config", enabled: true, transport: "streamable-http", url: server.url, headers: {} },
    ];
    const h = await startFlow({ dbPath: path, calls: [], configConnectors: config });
    const listed = (await (await fetch(`${h.base}/v1/connectors`)).json()) as {
      connectors: Array<Record<string, unknown>>;
    };
    expect(listed.connectors[0]).toMatchObject({ id: "cfg", approval: "changes" });
    const patched = await jsonReq(h.base, "PATCH", "/v1/connectors/cfg", { approval: "always" });
    expect(patched.status).toBe(200);
    expect((patched.json["connector"] as Record<string, unknown>)["approval"]).toBe("always");
    const otherField = await jsonReq(h.base, "PATCH", "/v1/connectors/cfg", { name: "Nope" });
    expect(otherField.status).toBe(403);
    expect(otherField.json).toEqual({
      error: "connector_read_only",
      message: "This connector is set in the server's configuration and can only be changed there.",
    });
    const mixed = await jsonReq(h.base, "PATCH", "/v1/connectors/cfg", { approval: "never", name: "Nope" });
    expect(mixed.status).toBe(403);
    const invalid = await jsonReq(h.base, "PATCH", "/v1/connectors/cfg", { approval: "sometimes" });
    expect(invalid.status).toBe(400);
    expect((await jsonReq(h.base, "PATCH", "/v1/connectors/cfg", {})).status).toBe(400);
    await stopFlow(h);

    const second = await startFlow({ dbPath: path, calls: [], bot: false, configConnectors: config });
    const listedAgain = (await (await fetch(`${second.base}/v1/connectors`)).json()) as {
      connectors: Array<Record<string, unknown>>;
    };
    expect(listedAgain.connectors[0]).toMatchObject({ id: "cfg", approval: "always" });
    await stopFlow(second);
  });
});
