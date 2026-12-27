import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createApp, type App } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import { toApprovalView, type Approval, type ApprovalView } from "../src/domain/approvals.ts";
import { newId } from "../src/domain/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { startServer } from "../src/server.ts";
import { insertApproval } from "../src/store/approvals.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { listMessagePage } from "../src/store/messages.ts";
import { insertTask } from "../src/store/tasks.ts";
import { insertTurn } from "../src/store/turns.ts";

interface Harness {
  readonly db: Database;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly botId: string;
  readonly otherBotId: string;
  readonly chatId: string;
  readonly otherChatId: string;
  readonly turnId: string;
}

const harnesses: Harness[] = [];

async function harness(): Promise<Harness> {
  const db = openDatabase(":memory:");
  const app = createApp({ db, providers: new ProviderRegistry([]) });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const base = `http://127.0.0.1:${server.port}`;
  const bot = insertBot(db, { name: "Bot", instructions: "", provider: "mock", model: "m" });
  const other = insertBot(db, { name: "Other", instructions: "", provider: "mock", model: "m" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
  const otherChat = insertChat(db, { botId: other.id, title: "other" });
  const turn = insertTurn(db, { chatId: chat.id, provider: "mock", model: "m" });
  const h: Harness = {
    db,
    app,
    server,
    base,
    botId: bot.id,
    otherBotId: other.id,
    chatId: chat.id,
    otherChatId: otherChat.id,
    turnId: turn.id,
  };
  harnesses.push(h);
  return h;
}

afterEach(async () => {
  for (const h of harnesses.splice(0)) {
    await h.app.shutdown().catch(() => {});
    await h.server.stop(true);
    try {
      h.db.close();
    } catch {
      // Already closed.
    }
  }
});

function approval(h: Harness, overrides: Partial<Approval> = {}): Approval {
  const created = overrides.createdAt ?? "2026-01-01T00:00:00.000Z";
  return {
    id: newId(),
    botId: h.botId,
    chatId: h.chatId,
    taskId: null,
    turnId: h.turnId,
    origin: "chat",
    kind: "choice",
    title: "Which route?",
    detail: "Pick one",
    facts: [],
    factsCut: false,
    options: [
      { id: "1", label: "First", detail: "one" },
      { id: "2", label: "Second", detail: "two" },
    ],
    recommendedOptionId: "1",
    selectedOptionId: null,
    actionLabel: "Choose",
    risk: "normal",
    connectorId: null,
    connectorName: null,
    toolName: null,
    arguments: null,
    connectionHash: null,
    callId: "call_1",
    callName: "ask_choice",
    callArguments: "{}",
    status: "pending",
    execution: "none",
    createdAt: created,
    expiresAt: "2099-01-01T00:00:00.000Z",
    answeredAt: null,
    executedAt: null,
    ...overrides,
  };
}

function actionApproval(h: Harness, overrides: Partial<Approval> = {}): Approval {
  return approval(h, {
    kind: "action",
    title: "Delete item?",
    detail: "Can't be undone",
    facts: [{ label: "Id", value: "42" }],
    factsCut: false,
    options: [],
    recommendedOptionId: null,
    actionLabel: "Delete",
    risk: "permanent",
    connectorId: "mock",
    connectorName: "Mock",
    toolName: "delete_item",
    arguments: { id: "42", nested: { ok: true } },
    connectionHash: "hash",
    callId: "call_action",
    callName: "mcp__mock__delete_item",
    callArguments: '{"id":"42"}',
    ...overrides,
  });
}

async function postJson(base: string, path: string, body: unknown): Promise<Response> {
  return fetch(`${base}${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
}

describe("approvals API", () => {
  test("lists with filters, ordering and limits", async () => {
    const h = await harness();
    const first = approval(h, { createdAt: "2026-01-01T00:00:01.000Z", title: "First?" });
    const second = approval(h, { createdAt: "2026-01-01T00:00:02.000Z", title: "Second?" });
    const third = approval(h, { createdAt: "2026-01-01T00:00:03.000Z", title: "Third?", status: "denied", answeredAt: "2026-01-01T00:00:04.000Z" });
    const other = approval(h, {
      botId: h.otherBotId,
      chatId: h.otherChatId,
      turnId: null,
      createdAt: "2026-01-01T00:00:05.000Z",
    });
    const task = insertTask(h.db, { botId: h.botId, chatId: h.chatId, title: "T", prompt: "P" });
    const withTask = approval(h, { taskId: task.id, origin: "task", createdAt: "2026-01-01T00:00:06.000Z" });
    for (const item of [first, second, third, other, withTask]) insertApproval(h.db, item);

    const pending = (await (await fetch(`${h.base}/v1/approvals?status=pending`)).json()) as { approvals: ApprovalView[] };
    expect(pending.approvals.map((item) => item.id)).toEqual([first.id, second.id, other.id, withTask.id]);
    const all = (await (await fetch(`${h.base}/v1/approvals`)).json()) as { approvals: ApprovalView[] };
    expect(all.approvals.map((item) => item.id)).toEqual([withTask.id, other.id, third.id, second.id, first.id]);
    expect(all.approvals[2]).toEqual(toApprovalView(third));
    const answered = (await (await fetch(`${h.base}/v1/approvals?status=answered`)).json()) as { approvals: ApprovalView[] };
    expect(answered.approvals.map((item) => item.id)).toEqual([third.id]);
    const filtered = (await (
      await fetch(`${h.base}/v1/approvals?botId=${h.botId}&chatId=${h.chatId}&taskId=${task.id}`)
    ).json()) as { approvals: ApprovalView[] };
    expect(filtered.approvals.map((item) => item.id)).toEqual([withTask.id]);
    const limited = (await (await fetch(`${h.base}/v1/approvals?limit=1`)).json()) as { approvals: ApprovalView[] };
    expect(limited.approvals.map((item) => item.id)).toEqual([withTask.id]);
    expect((await fetch(`${h.base}/v1/approvals?status=bogus`)).status).toBe(400);
    expect((await fetch(`${h.base}/v1/approvals?status=&botId=&chatId=&taskId=`)).status).toBe(200);
    expect((await fetch(`${h.base}/v1/approvals?limit=0`)).status).toBe(400);
    expect((await fetch(`${h.base}/v1/approvals?limit=201`)).status).toBe(400);
  });

  test("gets one approval with arguments only for actions", async () => {
    const h = await harness();
    const choice = approval(h);
    const action = actionApproval(h);
    insertApproval(h.db, choice);
    insertApproval(h.db, action);

    const choiceResponse = await fetch(`${h.base}/v1/approvals/${choice.id}`);
    expect(choiceResponse.status).toBe(200);
    const choiceBody = (await choiceResponse.json()) as { approval: Record<string, unknown> };
    expect(Object.keys(choiceBody.approval).sort()).toEqual(Object.keys(toApprovalView(choice)).sort());
    expect(choiceBody.approval["arguments"]).toBeUndefined();

    const actionResponse = await fetch(`${h.base}/v1/approvals/${action.id}`);
    const actionBody = (await actionResponse.json()) as { approval: Record<string, unknown> };
    expect(actionBody.approval["arguments"]).toEqual({ id: "42", nested: { ok: true } });
    expect(actionBody.approval).toMatchObject(toApprovalView(action));
    expect(actionBody.approval).not.toHaveProperty("connectionHash");
    expect(actionBody.approval).not.toHaveProperty("callId");
    expect((await fetch(`${h.base}/v1/approvals/missing`)).status).toBe(404);
  });

  test("answers and cancels with validation and conflicts", async () => {
    const h = await harness();
    const choice = approval(h);
    insertApproval(h.db, choice);
    expect((await postJson(h.base, `/v1/approvals/${choice.id}/answer`, {})).status).toBe(400);
    expect((await postJson(h.base, `/v1/approvals/${choice.id}/answer`, { decision: "maybe" })).status).toBe(400);
    expect((await postJson(h.base, `/v1/approvals/${choice.id}/answer`, { decision: "approve", extra: 1 })).status).toBe(400);
    expect((await postJson(h.base, `/v1/approvals/${choice.id}/answer`, { decision: "approve" })).status).toBe(400);
    expect((await postJson(h.base, `/v1/approvals/${choice.id}/answer`, { decision: "approve", optionId: "9" })).status).toBe(400);
    expect((await postJson(h.base, `/v1/approvals/${choice.id}/answer`, { decision: "deny", optionId: "1" })).status).toBe(400);
    expect((await postJson(h.base, `/v1/approvals/missing/answer`, { decision: "approve" })).status).toBe(404);

    const approveResponse = await postJson(h.base, `/v1/approvals/${choice.id}/answer`, {
      decision: "approve",
      optionId: "2",
    });
    expect(approveResponse.status).toBe(200);
    const approved = (await approveResponse.json()) as { approval: ApprovalView };
    expect(approved.approval).toMatchObject({
      id: choice.id,
      status: "approved",
      selectedOptionId: "2",
      execution: "none",
      risk: "normal",
      recommendedOptionId: "1",
    });
    expect(approved.approval.answeredAt).not.toBeNull();
    const conflict = await postJson(h.base, `/v1/approvals/${choice.id}/answer`, { decision: "deny" });
    expect(conflict.status).toBe(409);
    expect(await conflict.json()).toEqual({
      error: "approval_answered",
      message: "This question was already answered.",
    });

    const action = actionApproval(h);
    insertApproval(h.db, action);
    expect((await postJson(h.base, `/v1/approvals/${action.id}/answer`, { decision: "approve", optionId: "1" })).status).toBe(400);
    const cancelResponse = await postJson(h.base, `/v1/approvals/${action.id}/cancel`, {});
    expect(cancelResponse.status).toBe(200);
    expect(((await cancelResponse.json()) as { approval: ApprovalView }).approval.status).toBe("canceled");
    const cancelAgain = await postJson(h.base, `/v1/approvals/${action.id}/cancel`, {});
    expect(cancelAgain.status).toBe(409);
    expect(((await cancelAgain.json()) as { error: string }).error).toBe("approval_canceled");
    expect((await postJson(h.base, `/v1/approvals/missing/cancel`, {})).status).toBe(404);
  });

  test("two answers at the same time give one 200 and one 409", async () => {
    const h = await harness();
    const choice = approval(h);
    insertApproval(h.db, choice);
    const responses = await Promise.all([
      postJson(h.base, `/v1/approvals/${choice.id}/answer`, { decision: "approve", optionId: "1" }),
      postJson(h.base, `/v1/approvals/${choice.id}/answer`, { decision: "approve", optionId: "1" }),
    ]);
    expect(responses.map((response) => response.status).sort()).toEqual([200, 409]);
    const bodies = await Promise.all(responses.map((response) => response.json()));
    const failure = bodies.find((body) => (body as { error?: string }).error !== undefined) as
      | { error: string; message: string }
      | undefined;
    expect(failure).toEqual({ error: "approval_answered", message: "This question was already answered." });
    const messages = listMessagePage(h.db, h.chatId, { limit: 50, before: null }).messages;
    const lines = messages.flatMap((message) => message.blocks).filter((block) => block.type === "approval");
    expect(lines).toHaveLength(1);
    expect(lines[0]).toMatchObject({ type: "approval", state: "approved", choice: "First" });
  });

  test("wrong methods get 405 with Allow and unknown sub-paths get 404", async () => {
    const h = await harness();
    const collection = await fetch(`${h.base}/v1/approvals`, { method: "POST" });
    expect(collection.status).toBe(405);
    expect(collection.headers.get("allow")).toBe("GET");
    const item = await fetch(`${h.base}/v1/approvals/some`, { method: "DELETE" });
    expect(item.status).toBe(405);
    expect(item.headers.get("allow")).toBe("GET");
    const answerGet = await fetch(`${h.base}/v1/approvals/some/answer`);
    expect(answerGet.status).toBe(405);
    expect(answerGet.headers.get("allow")).toBe("POST");
    const cancelGet = await fetch(`${h.base}/v1/approvals/some/cancel`);
    expect(cancelGet.status).toBe(405);
    expect(cancelGet.headers.get("allow")).toBe("POST");
    expect((await fetch(`${h.base}/v1/approvals/some/other`)).status).toBe(404);
  });
});
