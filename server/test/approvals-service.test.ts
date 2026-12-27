import { afterEach, describe, expect, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { ApiError } from "../src/api/errors.ts";
import { ApprovalService, OLD_APPROVAL_OUTPUT, PENDING_CAP_OUTPUT, WAITING_ACTION_OUTPUT, WAITING_CHOICE_OUTPUT } from "../src/approvals/service.ts";
import type { CheckpointState } from "../src/approvals/checkpoint.ts";
import { parseCheckpointState } from "../src/approvals/checkpoint.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Connector } from "../src/domain/connectors.ts";
import type { JsonObject } from "../src/domain/blocks.ts";
import { plainTitle } from "../src/domain/approvals.ts";
import type { Approval, ApprovalOption } from "../src/domain/approvals.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { getMessage, listMessagePage } from "../src/store/messages.ts";
import { insertTurn } from "../src/store/turns.ts";
import { cancelTask, claimNextQueuedTask, getTask, insertTask, listTaskEvents } from "../src/store/tasks.ts";
import { getApproval, getCheckpoint } from "../src/store/approvals.ts";
import { connectorConnectionHash, ConnectorManager, type ConnectorApprovalRequest, type ConnectorLimits } from "../src/mcp/manager.ts";
import { TaskEvents, type TaskStreamEvent } from "../src/tasks/events.ts";
import { startMockMcp, type MockMcp } from "./support/mock-mcp.ts";

const managers: ConnectorManager[] = [];
const dbs: Database[] = [];
const mocks: MockMcp[] = [];

const FAST: Partial<ConnectorLimits> = {
  connectTimeoutMs: 1000,
  callTimeoutMs: 1000,
  prepareWaitMs: 800,
  retryDelayMs: 50,
  maxResponseBytes: 4 * 1024 * 1024,
};

function signal(): AbortSignal {
  return new AbortController().signal;
}

function connector(url: string): Connector {
  return {
    id: "mock",
    name: "Mock",
    enabled: true,
    transport: "streamable-http",
    url,
    headers: {},
  };
}

const DELETE_TOOL = {
  name: "delete_item",
  description: "Delete an item.",
  inputSchema: { type: "object", properties: { id: { type: "string" } } },
};

function mock(tools: readonly unknown[] = [DELETE_TOOL], extra: Parameters<typeof startMockMcp>[0] = {}): MockMcp {
  const started = startMockMcp({ tools, ...extra });
  mocks.push(started);
  return started;
}

interface Harness {
  readonly db: Database;
  readonly botId: string;
  readonly chatId: string;
  readonly turnId: string;
  readonly events: TaskEvents;
  readonly manager: ConnectorManager;
  readonly service: ApprovalService;
  readonly stream: TaskStreamEvent[];
  now: string;
}

function setup(options: {
  url?: string;
  connectors?: readonly Connector[];
  ttlMs?: number;
  now?: string;
} = {}): Harness {
  const db = openDatabase(":memory:");
  dbs.push(db);
  const bot = insertBot(db, { name: "Bot", instructions: "", provider: "mock", model: "m" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
  const turn = insertTurn(db, { chatId: chat.id, provider: "mock", model: "m" });
  const events = new TaskEvents();
  const config = options.connectors ?? [connector(options.url ?? "http://127.0.0.1:1/mcp")];
  const manager = new ConnectorManager({ db, config, limits: FAST });
  managers.push(manager);
  let now = options.now ?? "2026-01-01T00:00:00.000Z";
  const service = new ApprovalService({
    db,
    events,
    connectors: manager,
    now: () => now,
    ...(options.ttlMs === undefined ? {} : { ttlMs: options.ttlMs }),
    sweepMs: 60_000,
  });
  const stream: TaskStreamEvent[] = [];
  events.subscribe({}, { onEvent: (event) => stream.push(event), onClose: () => {} });
  return {
    db,
    botId: bot.id,
    chatId: chat.id,
    turnId: turn.id,
    events,
    manager,
    service,
    stream,
    get now() {
      return now;
    },
    set now(value: string) {
      now = value;
    },
  };
}

function actionRequest(url = "http://127.0.0.1:1/mcp", args: JsonObject = { id: "42" }): ConnectorApprovalRequest {
  return {
    connectorId: "mock",
    connectorName: "Mock",
    toolName: "delete_item",
    toolTitle: null,
    args,
    toolClass: "permanent",
    connectionHash: connectorConnectionHash(connector(url)),
  };
}

function choice(question: string, extra: Partial<{ detail: string; options: ApprovalOption[]; recommendedOptionId: string | null; actionLabel: string }> = {}) {
  return {
    question,
    detail: extra.detail ?? "",
    options: extra.options ?? [
      { id: "1", label: "First", detail: "" },
      { id: "2", label: "Second", detail: "" },
    ],
    recommendedOptionId: extra.recommendedOptionId === undefined ? null : extra.recommendedOptionId,
    actionLabel: extra.actionLabel ?? "Choose",
  };
}

function chatAction(h: Harness, request: ConnectorApprovalRequest, callId = "call_1"): Approval {
  const result = h.service.requestForChat({
    botId: h.botId,
    chatId: h.chatId,
    turnId: h.turnId,
    call: { id: callId, name: "mcp__mock__delete_item", arguments: JSON.stringify(request.args) },
    request,
  });
  if (result.approval === null) throw new Error("expected an approval");
  return result.approval;
}

function chatChoice(h: Harness, question = "Which?", extra: Parameters<typeof choice>[1] = {}): Approval {
  const choiceValue = choice(question, extra);
  const result = h.service.requestForChat({
    botId: h.botId,
    chatId: h.chatId,
    turnId: h.turnId,
    call: { id: "call_choice", name: "ask_choice", arguments: JSON.stringify({ question: question, options: [{ label: "First" }, { label: "Second" }] }) },
    choice: choiceValue,
  });
  if (result.approval === null) throw new Error("expected an approval");
  return result.approval;
}

function checkpointState(h: Harness, callId = "call_1", name = "mcp__mock__delete_item", args = '{"id":"42"}'): CheckpointState {
  return {
    version: 1,
    transcript: [
      { role: "user", text: "Task\n\nDo it." },
      { role: "assistant", text: "", toolCalls: [{ id: callId, name, arguments: args }] },
    ],
    steps: 1,
    nudged: false,
    reply: { text: "", calls: [{ id: callId, name, arguments: args }], outputs: [], index: 0 },
  };
}

function taskWithPending(h: Harness, request = actionRequest()): { taskId: string; approval: Approval } {
  const task = insertTask(h.db, { botId: h.botId, chatId: h.chatId, title: "Task", prompt: "Do it." });
  claimNextQueuedTask(h.db);
  const callId = "call_1";
  const approval = h.service.requestForTask({
    task: getTask(h.db, task.id)!,
    call: { id: callId, name: "mcp__mock__delete_item", arguments: JSON.stringify(request.args) },
    request,
    checkpoint: checkpointState(h, callId),
  });
  if (approval === null) throw new Error("expected an approval");
  return { taskId: task.id, approval };
}

function expectApiError(fn: () => unknown, status: number, code: string, message?: string): void {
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
    if (message !== undefined) expect(caught.message).toBe(message);
  }
}

afterEach(async () => {
  for (const manager of managers.splice(0)) await manager.shutdown().catch(() => {});
  for (const db of dbs.splice(0)) {
    try {
      db.close();
    } catch {
      // Already closed.
    }
  }
  for (const server of mocks.splice(0)) await server.stop();
});

describe("ApprovalService charges", () => {
  test("chat action asks once, deduplicates equal arguments and caps at 50 pending per bot", () => {
    const h = setup();
    const first = h.service.requestForChat({
      botId: h.botId,
      chatId: h.chatId,
      turnId: h.turnId,
      call: { id: "call_a", name: "mcp__mock__delete_item", arguments: '{"id":"42","meta":{"b":2,"a":1}}' },
      request: actionRequest("http://127.0.0.1:1/mcp", { id: "42", meta: { b: 2, a: 1 } }),
    });
    expect(first.output).toBe(WAITING_ACTION_OUTPUT);
    expect(first.approval).not.toBeNull();
    if (first.approval === null) return;
    expect(first.approval.title).toBe("Delete item?");
    expect(first.approval.actionLabel).toBe("Delete");
    expect(first.approval.risk).toBe("permanent");
    expect(first.approval.detail).toBe("Can't be undone");
    expect(first.approval.facts).toEqual([
      { label: "Id", value: "42" },
      { label: "Meta b", value: "2" },
      { label: "Meta a", value: "1" },
    ]);
    const second = h.service.requestForChat({
      botId: h.botId,
      chatId: h.chatId,
      turnId: h.turnId,
      call: { id: "call_b", name: "mcp__mock__delete_item", arguments: '{"meta":{"a":1,"b":2},"id":"42"}' },
      request: actionRequest("http://127.0.0.1:1/mcp", { meta: { a: 1, b: 2 }, id: "42" }),
    });
    expect(second.approval?.id).toBe(first.approval.id);
    expect(second.output).toBe(WAITING_ACTION_OUTPUT);
    expect(h.service.list({ chatId: h.chatId })).toHaveLength(1);
    expect(h.stream.filter((event) => event.type === "approval.created")).toHaveLength(1);

    const different = h.service.requestForChat({
      botId: h.botId,
      chatId: h.chatId,
      turnId: h.turnId,
      call: { id: "call_c", name: "mcp__mock__delete_item", arguments: '{"id":"43"}' },
      request: actionRequest("http://127.0.0.1:1/mcp", { id: "43" }),
    });
    expect(different.approval?.id).not.toBe(first.approval.id);

    for (let i = 3; i <= 50; i += 1) chatChoice(h, `Question ${i}?`);
    const full = h.service.requestForChat({
      botId: h.botId,
      chatId: h.chatId,
      turnId: h.turnId,
      call: { id: "call_full", name: "ask_choice", arguments: "{}" },
      choice: choice("Over the cap?"),
    });
    expect(full).toEqual({ approval: null, output: PENDING_CAP_OUTPUT });
    expect(full.output).toBe(PENDING_CAP_OUTPUT);
    expect(h.service.list({ status: "pending", botId: h.botId, limit: 200 })).toHaveLength(50);
  });

  test("chat choice stores options and requires a valid option to approve", () => {
    const h = setup();
    const approval = chatChoice(h, "Which route?", {
      detail: "Pick one.",
      recommendedOptionId: "1",
      actionLabel: "Continue",
    });
    expect(approval.kind).toBe("choice");
    expect(approval.title).toBe("Which route?");
    expect(approval.detail).toBe("Pick one.");
    expect(approval.options).toEqual([
      { id: "1", label: "First", detail: "" },
      { id: "2", label: "Second", detail: "" },
    ]);
    expect(approval.recommendedOptionId).toBe("1");
    expect(approval.selectedOptionId).toBeNull();
    expect(approval.actionLabel).toBe("Continue");
    expect(approval.risk).toBe("normal");
    expect(approval.facts).toEqual([]);
    expect(approval.factsCut).toBe(false);
    expect(approval.connectorId).toBeNull();
    expect(h.service.requestForChat({
      botId: h.botId,
      chatId: h.chatId,
      turnId: h.turnId,
      call: { id: "c", name: "ask_choice", arguments: "{}" },
      choice: choice("Other?"),
    }).output).toBe(WAITING_CHOICE_OUTPUT);

    expectApiError(() => h.service.answer(approval.id, { decision: "approve" }), 400, "invalid_request");
    expectApiError(() => h.service.answer(approval.id, { decision: "approve", optionId: "9" }), 400, "invalid_request");
    const answered = h.service.answer(approval.id, { decision: "approve", optionId: "2" });
    expect(answered.status).toBe("approved");
    expect(answered.selectedOptionId).toBe("2");
    expect(answered.execution).toBe("none");
    expect(answered.answeredAt).toBe(h.now);
    expectApiError(() => h.service.answer(approval.id, { decision: "deny" }), 409, "approval_answered", "This question was already answered.");
    const messages = listMessagePage(h.db, h.chatId, { limit: 50, before: null }).messages;
    const line = messages.at(-1);
    expect(line?.role).toBe("assistant");
    expect(line?.visibility).toBe("visible");
    expect(line?.blocks).toEqual([
      {
        type: "approval",
        approvalId: approval.id,
        title: "Which route",
        state: "approved",
        answeredAt: h.now,
        choice: "Second",
      },
    ]);
  });

  test("action answers validate optionId and write one record line", () => {
    const h = setup();
    const approval = chatAction(h, actionRequest(), "call_a");
    expectApiError(
      () => h.service.answer(approval.id, { decision: "approve", optionId: "1" }),
      400,
      "invalid_request",
    );
    expectApiError(
      () => h.service.answer(approval.id, { decision: "deny", optionId: "1" }),
      400,
      "invalid_request",
    );
    expectApiError(() => h.service.answer("missing", { decision: "approve" }), 404, "not_found");
    const denied = h.service.answer(approval.id, { decision: "deny" });
    expect(denied.status).toBe("denied");
    expect(denied.execution).toBe("none");
    expect(denied.answeredAt).toBe(h.now);
    const messages = listMessagePage(h.db, h.chatId, { limit: 50, before: null }).messages;
    expect(messages).toHaveLength(1);
    expect(messages[0]?.blocks).toEqual([
      {
        type: "approval",
        approvalId: approval.id,
        title: "Delete item",
        state: "denied",
        answeredAt: h.now,
      },
    ]);
    expect(messages[0]?.turnId).toBe(h.turnId);
    expect(h.stream.filter((event) => event.type === "approval.updated")).toHaveLength(1);
  });

  test("canceling a chat approval leaves no record line and can only happen while pending", () => {
    const h = setup();
    const approval = chatAction(h, actionRequest(), "call_c");
    const canceled = h.service.cancel(approval.id);
    expect(canceled.status).toBe("canceled");
    expect(canceled.answeredAt).toBeNull();
    expect(listMessagePage(h.db, h.chatId, { limit: 50, before: null }).messages).toEqual([]);
    expectApiError(() => h.service.cancel(approval.id), 409, "approval_canceled", "This question was canceled.");
    expectApiError(() => h.service.cancel("missing"), 404, "not_found");
  });
});

describe("ApprovalService expiry, tasks and execution", () => {
  test("expiry with a fake clock records the line and fails task-origin tasks", () => {
    const h = setup({ ttlMs: 1000 });
    const chatApproval = chatAction(h, actionRequest(), "call_exp");
    h.now = "2026-01-01T00:00:01.001Z";
    expectApiError(
      () => h.service.answer(chatApproval.id, { decision: "approve" }),
      409,
      "approval_expired",
      "This question has expired.",
    );
    expect(getApproval(h.db, chatApproval.id)?.status).toBe("expired");
    const line = listMessagePage(h.db, h.chatId, { limit: 50, before: null }).messages.at(-1);
    expect(line?.blocks).toEqual([
      {
        type: "approval",
        approvalId: chatApproval.id,
        title: "Delete item",
        state: "denied",
        outcome: "expired",
      },
    ]);

    const { taskId, approval: taskApproval } = taskWithPending(h);
    const taskProgress = listTaskEvents(h.db, taskId, 10).map((event) => [event.type, event.message]);
    expect(taskProgress).toEqual([
      ["created", ""],
      ["started", ""],
      ["progress", "Asked you: Delete item?"],
    ]);
    expect(getTask(h.db, taskId)?.status).toBe("waiting_approval");
    h.now = "2026-01-01T00:00:02.002Z";
    h.service.expireDue();
    expect(getApproval(h.db, taskApproval.id)?.status).toBe("expired");
    const failedTask = getTask(h.db, taskId);
    expect(failedTask).toMatchObject({
      status: "failed",
      error: { code: "approval_expired", message: "Nobody answered within 24 hours, so nothing was done." },
    });
    expect(getCheckpoint(h.db, taskId)).toBeNull();
    expect(h.stream.some((event) => event.type === "task.failed" && event.task.id === taskId)).toBe(true);
    expect(h.stream.some((event) => event.type === "approval.updated" && event.approval.id === taskApproval.id)).toBe(true);
  });

  test("answering a task approval requeues it with progress, keeping the checkpoint", () => {
    const h = setup();
    const { taskId, approval } = taskWithPending(h);
    const answered = h.service.answer(approval.id, { decision: "approve" });
    expect(answered.status).toBe("approved");
    expect(answered.execution).toBe("ready");
    expect(answered.taskId).toBe(taskId);
    const task = getTask(h.db, taskId);
    expect(task?.status).toBe("queued");
    expect(task?.startedAt).not.toBeNull();
    expect(getCheckpoint(h.db, taskId)?.approvalId).toBe(approval.id);
    expect(listTaskEvents(h.db, taskId, 10).map((event) => [event.type, event.message])).toEqual([
      ["created", ""],
      ["started", ""],
      ["progress", "Asked you: Delete item?"],
      ["progress", "You approved: Delete item?"],
    ]);
    expect(h.stream.some((event) => event.type === "task.progress")).toBe(true);
    expect(h.stream.some((event) => event.type === "task.updated" && event.task.id === taskId)).toBe(true);
    const lines = listMessagePage(h.db, h.chatId, { limit: 50, before: null }).messages;
    expect(lines.at(-1)?.blocks).toEqual([
      { type: "approval", approvalId: approval.id, title: "Delete item", state: "approved", answeredAt: h.now },
    ]);
    cancelTask(h.db, taskId);

    const choiceTask = insertTask(h.db, { botId: h.botId, chatId: h.chatId, title: "Choose", prompt: "P" });
    claimNextQueuedTask(h.db);
    const choiceApproval = h.service.requestForTask({
      task: getTask(h.db, choiceTask.id)!,
      call: { id: "ask", name: "ask_choice", arguments: "{}" },
      choice: choice("Which?"),
      checkpoint: checkpointState(h, "ask", "ask_choice", "{}"),
    });
    if (choiceApproval === null) throw new Error("expected approval");
    h.service.answer(choiceApproval.id, { decision: "approve", optionId: "2" });
    expect(listTaskEvents(h.db, choiceTask.id, 10).at(-1)).toMatchObject({
      type: "progress",
      message: "You chose: Second",
    });
    cancelTask(h.db, choiceTask.id);
    const deniedTask = insertTask(h.db, { botId: h.botId, chatId: h.chatId, title: "Deny", prompt: "P" });
    claimNextQueuedTask(h.db);
    const deniedApproval = h.service.requestForTask({
      task: getTask(h.db, deniedTask.id)!,
      call: { id: "call_d", name: "mcp__mock__delete_item", arguments: '{"id":"42"}' },
      request: actionRequest(),
      checkpoint: checkpointState(h, "call_d"),
    });
    if (deniedApproval === null) throw new Error("expected approval");
    h.service.answer(deniedApproval.id, { decision: "deny" });
    expect(listTaskEvents(h.db, deniedTask.id, 10).at(-1)).toMatchObject({
      type: "progress",
      message: "You said no: Delete item?",
    });
  });

  test("canceling a task approval cancels the task and its checkpoint", () => {
    const h = setup();
    const { taskId, approval } = taskWithPending(h);
    const canceled = h.service.cancel(approval.id);
    expect(canceled.status).toBe("canceled");
    expect(getTask(h.db, taskId)?.status).toBe("canceled");
    expect(getCheckpoint(h.db, taskId)).toBeNull();
    expect(listTaskEvents(h.db, taskId, 10).at(-1)?.type).toBe("canceled");
    expect(h.stream.some((event) => event.type === "task.canceled" && event.task.id === taskId)).toBe(true);
    expect(listMessagePage(h.db, h.chatId, { limit: 50, before: null }).messages).toEqual([]);

    const second = taskWithPending(h);
    const changed = h.service.cancelForTask(second.taskId);
    expect(changed.map((item) => item.id)).toEqual([second.approval.id]);
    expect(getApproval(h.db, second.approval.id)?.status).toBe("canceled");
    expect(getCheckpoint(h.db, second.taskId)).toBeNull();
  });

  test("beginAnswer claims once, deletes the checkpoint before the call, and execute marks unknown on abort", async () => {
    const server = mock(undefined, {
      delayFor(message) {
        return message["method"] === "tools/call" ? 300 : 0;
      },
    });
    const h = setup({ url: server.url });
    const { taskId, approval } = taskWithPending(h, actionRequest(server.url, { id: "42" }));
    h.service.answer(approval.id, { decision: "approve" });
    claimNextQueuedTask(h.db);
    expect(getCheckpoint(h.db, taskId)).not.toBeNull();
    const begin = h.service.beginAnswer(taskId);
    expect(begin).not.toBeNull();
    if (begin === null) return;
    expect(begin.run).toBe(true);
    expect(begin.approval.execution).toBe("running");
    expect(getCheckpoint(h.db, taskId)).toBeNull();
    expect(h.service.beginAnswer(taskId)).toBeNull();
    const controller = new AbortController();
    const promise = h.service.execute(begin.approval, controller.signal);
    const deadline = Date.now() + 1000;
    while (Date.now() < deadline && !server.requests.some((request) => request.rpcMethod === "tools/call")) {
      await Bun.sleep(5);
    }
    expect(server.requests.some((request) => request.rpcMethod === "tools/call")).toBe(true);
    controller.abort();
    const result = await promise;
    expect(result.approval.execution).toBe("unknown");
    expect(result.approval.executedAt).not.toBeNull();
    expect(server.requests.filter((request) => request.rpcMethod === "tools/call")).toHaveLength(1);
  });

  test("execute runs an approved action once with its exact arguments", async () => {
    const server = mock();
    const h = setup({ url: server.url });
    const { taskId, approval } = taskWithPending(h, actionRequest(server.url, { id: "77" }));
    h.service.answer(approval.id, { decision: "approve" });
    claimNextQueuedTask(h.db);
    const begin = h.service.beginAnswer(taskId);
    if (begin === null) throw new Error("expected begin");
    const result = await h.service.execute(begin.approval, signal());
    expect(result.approval.execution).toBe("succeeded");
    expect(result.output).toBe("ok");
    const calls = server.requests.filter((request) => request.rpcMethod === "tools/call");
    expect(calls).toHaveLength(1);
    const body = calls[0]?.body as { params?: { name?: string; arguments?: Record<string, unknown> } };
    expect(body.params).toEqual({ name: "delete_item", arguments: { id: "77" } });
    expect(h.stream.some((event) => event.type === "approval.updated" && event.approval.execution === "running")).toBe(true);
    expect(h.stream.some((event) => event.type === "approval.updated" && event.approval.execution === "succeeded")).toBe(true);
  });

  test("execute reconnects once when the session expired while waiting", async () => {
    const server = mock(undefined, { sessions: true });
    const h = setup({ url: server.url });
    await h.manager.prepare(signal());
    const { taskId, approval } = taskWithPending(h, actionRequest(server.url));
    server.expireSession();
    h.service.answer(approval.id, { decision: "approve" });
    claimNextQueuedTask(h.db);
    const begin = h.service.beginAnswer(taskId);
    if (begin === null) throw new Error("expected begin");
    const result = await h.service.execute(begin.approval, signal());
    expect(result.output).toBe("ok");
    expect(result.approval.execution).toBe("succeeded");
    // The first call was refused because of its old session, the second one ran.
    expect(server.requests.filter((request) => request.rpcMethod === "tools/call")).toHaveLength(2);
    expect(server.requests.filter((request) => request.rpcMethod === "initialize")).toHaveLength(2);
  });

  test("execute does not call a tool that is gone after the reconnect", async () => {
    let offered = true;
    const server = mock(undefined, {
      sessions: true,
      override: (message, request) =>
        !offered && message["method"] === "tools/list"
          ? Response.json({ jsonrpc: "2.0", id: request.rpcId, result: { tools: [] } })
          : undefined,
    });
    const h = setup({ url: server.url });
    await h.manager.prepare(signal());
    const { taskId, approval } = taskWithPending(h, actionRequest(server.url));
    offered = false;
    server.expireSession();
    h.service.answer(approval.id, { decision: "approve" });
    claimNextQueuedTask(h.db);
    const begin = h.service.beginAnswer(taskId);
    if (begin === null) throw new Error("expected begin");
    const result = await h.service.execute(begin.approval, signal());
    expect(result.output).toBe("error: the connector no longer offers this tool");
    expect(result.approval.execution).toBe("failed");
    expect(server.requests.filter((request) => request.rpcMethod === "tools/call")).toHaveLength(1);
  });

  test("execute marks an action unknown when its answer never arrives", async () => {
    const server = mock(undefined, { delayFor: (message) => (message["method"] === "tools/call" ? 1500 : 0) });
    const h = setup({ url: server.url });
    const { taskId, approval } = taskWithPending(h, actionRequest(server.url));
    h.service.answer(approval.id, { decision: "approve" });
    claimNextQueuedTask(h.db);
    const begin = h.service.beginAnswer(taskId);
    if (begin === null) throw new Error("expected begin");
    const result = await h.service.execute(begin.approval, signal());
    expect(result.approval.execution).toBe("unknown");
    expect(result.output).toBe(
      "error: the connector did not answer in time. The action may have been done. Check before trying it again.",
    );
    expect(server.requests.filter((request) => request.rpcMethod === "tools/call")).toHaveLength(1);
  });

  test("expiry and cancel tell the task runner that the task ended", () => {
    const h = setup();
    const ended: string[] = [];
    h.service.attach({ wake: () => {}, postTaskEnd: (id, status) => ended.push(`${id} ${status}`) });
    const first = taskWithPending(h);
    h.service.cancel(first.approval.id);
    const second = taskWithPending(h);
    h.now = "2026-01-03T00:00:00.000Z";
    h.service.expireDue();
    expect(ended).toEqual([`${first.taskId} canceled`, `${second.taskId} failed`]);
  });

  test("execute skips an answer older than the lifetime without contacting the connector", async () => {
    const server = mock();
    const h = setup({ url: server.url, ttlMs: 1000 });
    const { taskId, approval } = taskWithPending(h, actionRequest(server.url, { id: "78" }));
    h.service.answer(approval.id, { decision: "approve" });
    h.now = "2026-01-01T00:00:01.001Z";
    claimNextQueuedTask(h.db);
    const begin = h.service.beginAnswer(taskId);
    if (begin === null) throw new Error("expected begin");
    const result = await h.service.execute(begin.approval, signal());
    expect(result.approval.execution).toBe("skipped");
    expect(result.output).toBe(OLD_APPROVAL_OUTPUT);
    expect(server.requests).toHaveLength(0);
  });

  test("a chat approval answer creates a continuation task with a checkpoint", () => {
    const h = setup();
    const approval = chatAction(h, actionRequest(), "call_chat");
    const before = listMessagePage(h.db, h.chatId, { limit: 50, before: null }).messages.length;
    const answered = h.service.answer(approval.id, { decision: "approve" });
    expect(answered.taskId).not.toBeNull();
    if (answered.taskId === null) return;
    const task = getTask(h.db, answered.taskId);
    expect(task).toMatchObject({ botId: h.botId, chatId: h.chatId, title: "Delete item", status: "queued" });
    expect(task?.prompt).toContain("In the chat you asked the user before doing the action below, and they said yes.");
    expect(listMessagePage(h.db, h.chatId, { limit: 50, before: null }).messages).toHaveLength(before + 1);
    expect(h.stream.some((event) => event.type === "task.created" && event.task.id === answered.taskId)).toBe(true);
    const row = getCheckpoint(h.db, answered.taskId);
    expect(row).not.toBeNull();
    const state = parseCheckpointState(row?.stateJson ?? "");
    expect(state).not.toBeNull();
    if (state === null) return;
    expect(state.transcript).toHaveLength(2);
    expect(state.transcript[0]?.role).toBe("user");
    expect(state.transcript[1]).toMatchObject({
      role: "assistant",
      toolCalls: [{ id: "call_chat", name: "mcp__mock__delete_item", arguments: '{"id":"42"}' }],
    });
    expect(state.reply).toEqual({
      text: "",
      calls: [{ id: "call_chat", name: "mcp__mock__delete_item", arguments: '{"id":"42"}' }],
      outputs: [],
      index: 0,
    });
    expect(getApproval(h.db, approval.id)?.taskId).toBe(answered.taskId);
  });

  test("events filter by the approval's task, bot and chat", () => {
    const h = setup();
    const task = insertTask(h.db, { botId: h.botId, chatId: h.chatId, title: "T", prompt: "P" });
    const matching: TaskStreamEvent[] = [];
    const other: TaskStreamEvent[] = [];
    h.events.subscribe(
      { taskId: task.id },
      { onEvent: (event) => matching.push(event), onClose: () => {} },
    );
    h.events.subscribe(
      { taskId: "other" },
      { onEvent: (event) => other.push(event), onClose: () => {} },
    );
    claimNextQueuedTask(h.db);
    const approval = h.service.requestForTask({
      task: getTask(h.db, task.id)!,
      call: { id: "call_e", name: "mcp__mock__delete_item", arguments: '{"id":"42"}' },
      request: actionRequest(),
      checkpoint: checkpointState(h, "call_e"),
    });
    if (approval === null) throw new Error("expected approval");
    h.service.answer(approval.id, { decision: "deny" });
    expect(matching.some((event) => event.type === "approval.created")).toBe(true);
    expect(matching.some((event) => event.type === "approval.updated")).toBe(true);
    expect(other).toEqual([]);
    expect(h.service.get(approval.id)?.status).toBe("denied");
    expect(plainTitle("Question?")).toBe("Question");
    expect(getMessage(h.db, "missing")).toBeNull();
  });
});
