import { describe, expect, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { openDatabase } from "../src/db/database.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { MemoryLearningService } from "../src/memory/learning.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { ProviderError, type ProviderMessage } from "../src/providers/types.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import {
  archiveMemoryNode,
  getMemoryNode,
  hasManuallyArchivedFact,
  insertMemoryNode,
  isFactForgotten,
  listMemoryNodes,
  permanentlyForgetMemoryNode,
  restoreMemoryNode,
} from "../src/store/memory.ts";
import {
  getEffectiveMemorySettings,
  getProcessedMessage,
  listSweepCandidateMessages,
  updateMemorySettings,
} from "../src/store/memory-settings.ts";
import { insertMessage } from "../src/store/messages.ts";
import { insertTask } from "../src/store/tasks.ts";
import { insertTurn } from "../src/store/turns.ts";
import { runMemoryTool } from "../src/turns/memory-tools.ts";
import type { TurnEvent } from "../src/turns/events.ts";
import { TurnRunner } from "../src/turns/runner.ts";
import {
  MockDriver,
  sendMessageCall,
  textThenFinish,
  type MockCall,
} from "./support/mock-driver.ts";

const NOW = "2026-06-01T12:00:00.000Z";

function jsonReply(ops: readonly unknown[], raw?: string): MockCall {
  const text = raw ?? JSON.stringify({ ops });
  return { events: textThenFinish(text) };
}

function makeGate(): { readonly promise: Promise<void>; readonly open: () => void } {
  let open: () => void = () => {};
  const promise = new Promise<void>((resolve) => {
    open = resolve;
  });
  return { promise, open };
}

interface Setup {
  readonly db: Database;
  readonly driver: MockDriver;
  readonly providers: ProviderRegistry;
  readonly learning: MemoryLearningService;
  readonly bot: Bot;
  readonly chat: Chat;
}

function setup(calls: readonly MockCall[], options: { now?: () => string | Date; timeoutMs?: number } = {}): Setup {
  const db = openDatabase(":memory:");
  const driver = new MockDriver(calls, "mock");
  const providers = new ProviderRegistry([driver]);
  const learning = new MemoryLearningService({
    db,
    providers,
    now: options.now ?? (() => NOW),
    timeoutMs: options.timeoutMs ?? 1000,
    sweepMs: 60 * 60 * 1000,
  });
  const bot = insertBot(db, { name: "Bot", instructions: "", provider: "mock", model: "chat-model" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
  return { db, driver, providers, learning, bot, chat };
}

interface CompletedMessage {
  readonly turnId: string;
  readonly messageId: string;
}

function addMessage(
  db: Database,
  bot: Bot,
  chat: Chat,
  text: string,
  options: {
    readonly role?: "user" | "assistant";
    readonly visibility?: "visible" | "internal";
    readonly status?: "complete" | "failed" | "aborted";
    readonly turnStatus?: "completed" | "failed" | "aborted";
    readonly createdAt?: string;
    readonly blocks?: readonly any[];
  } = {},
): CompletedMessage {
  const turn = insertTurn(db, { chatId: chat.id, provider: bot.provider, model: bot.model });
  const status = options.status ?? "complete";
  const message = insertMessage(db, {
    chatId: chat.id,
    turnId: turn.id,
    role: options.role ?? "user",
    visibility: options.visibility ?? "visible",
    status,
    blocks: options.blocks ?? [{ type: "text", text }],
  });
  const createdAt = options.createdAt ?? NOW;
  db.run("UPDATE messages SET created_at = ?, completed_at = ? WHERE id = ?", [createdAt, createdAt, message.id]);
  db.run("UPDATE turns SET status = ?, finished_at = ? WHERE id = ?", [
    options.turnStatus ?? "completed",
    createdAt,
    turn.id,
  ]);
  return { turnId: turn.id, messageId: message.id };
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

function firstUserText(request: { readonly messages: readonly ProviderMessage[] } | undefined): string {
  const message = request?.messages[0];
  return message !== undefined && message.role === "user" ? message.text : "";
}

function addOp(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    op: "add",
    path: "profile",
    title: "Loves hiking",
    body: "The user loves hiking in the Alps.",
    sourceQuote: "I love hiking in the Alps.",
    sensitive: false,
    ...overrides,
  };
}

async function cleanupLearning(h: Setup): Promise<void> {
  await h.learning.stop();
  h.db.close();
}

describe("MemoryLearningService", () => {
  test("post-turn extraction is non-blocking and saves inferred provenance after the reply", async () => {
    const gate = makeGate();
    let markStarted: () => void = () => {};
    const started = new Promise<void>((resolve) => {
      markStarted = resolve;
    });
    const h = setup([
      { events: sendMessageCall("Enjoy the Alps!") },
      {
        gate: gate.promise,
        onStart: markStarted,
        events: textThenFinish(JSON.stringify({ ops: [addOp()] })),
      },
    ]);
    const runner = new TurnRunner({
      db: h.db,
      providers: h.providers,
      onTurnCompleted: (info) => h.learning.onTurnCompleted(info),
    });
    h.learning.start();
    const c = collector();
    runner.start({
      chat: h.chat,
      bot: h.bot,
      text: "I love hiking in the Alps.",
      signal: new AbortController().signal,
      emit: c.emit,
    });
    await c.finished;
    expect(c.events.at(-1)?.type).toBe("turn.completed");
    await started;
    expect(h.driver.requests).toHaveLength(2);
    expect(listMemoryNodes(h.db, { botId: h.bot.id, limit: 10 })).toEqual([]);
    gate.open();
    await h.learning.waitForIdle();

    expect(h.driver.requests[0]?.model).toBe("chat-model");
    const extractionRequest = h.driver.requests[1];
    expect(extractionRequest?.model).toBe("chat-model");
    expect(extractionRequest?.tools).toEqual([]);
    const payload = JSON.parse(firstUserText(extractionRequest) || "{}") as {
      today: string;
      allowSensitive: boolean;
      userMessage: { text: string };
    };
    expect(payload.today).toBe("2026-06-01");
    expect(payload.allowSensitive).toBe(false);
    expect(payload.userMessage.text).toBe("I love hiking in the Alps.");

    const nodes = listMemoryNodes(h.db, { botId: h.bot.id, limit: 10 });
    expect(nodes).toHaveLength(1);
    const userMessageId = h.db
      .query<{ id: string }, []>("SELECT id FROM messages WHERE role = 'user' LIMIT 1")
      .get()?.id;
    expect(nodes[0]).toMatchObject({
      botId: h.bot.id,
      path: "profile",
      title: "Loves hiking",
      body: "The user loves hiking in the Alps.",
      status: "active",
      confidence: "inferred",
      origin: "auto",
      sourceChatId: h.chat.id,
      sourceMessageId: userMessageId,
      sourceQuote: "I love hiking in the Alps.",
      expiresAt: null,
    });
    await runner.shutdown();
    await cleanupLearning(h);
  });

  test("rejects fabricated source quotes", async () => {
    const h = setup([jsonReply([addOp({ sourceQuote: "I love skydiving every weekend." })])]);
    const { messageId } = addMessage(h.db, h.bot, h.chat, "I enjoy painting watercolors.");
    const result = await h.learning.extractMessage(messageId);
    expect(result).toEqual({ status: "processed", applied: 0, rejected: 1 });
    expect(listMemoryNodes(h.db, { botId: h.bot.id, limit: 10 })).toEqual([]);
    expect(getProcessedMessage(h.db, messageId)?.status).toBe("processed");
    await cleanupLearning(h);
  });

  test("blocks secrets in notes and redacts secrets sent to the extractor", async () => {
    const h = setup([
      jsonReply([
        addOp({ path: "notes", title: "Secret", body: "password=hunter2", sourceQuote: "Hello there." }),
        addOp({ path: "notes", title: "Secret quote", body: "plain", sourceQuote: "password=hunter2" }),
      ]),
    ]);
    const { messageId } = addMessage(h.db, h.bot, h.chat, "Hello there. password=hunter2");
    const result = await h.learning.extractMessage(messageId);
    expect(result).toEqual({ status: "processed", applied: 0, rejected: 2 });
    expect(listMemoryNodes(h.db, { botId: h.bot.id, limit: 10 })).toEqual([]);
    const payloadText = firstUserText(h.driver.requests[0]);
    expect(payloadText).toContain("[redacted]");
    expect(payloadText).not.toContain("hunter2");
    await cleanupLearning(h);
  });

  test("never overwrites or archives confirmed notes and rejects replaces attacks", async () => {
    const db = openDatabase(":memory:");
    const bot = insertBot(db, { name: "Bot", instructions: "", provider: "mock", model: "chat-model" });
    const chat = insertChat(db, { botId: bot.id, title: "chat" });
    const confirmed = insertMemoryNode(db, {
      botId: bot.id,
      path: "profile",
      title: "Favorite color",
      body: "Blue is my favorite color.",
      confidence: "confirmed",
    });
    const driver = new MockDriver(
      [
        jsonReply([
          {
            op: "archive",
            id: confirmed.id,
            reason: "contradicted",
            sourceQuote: "Actually my favorite color is green.",
          },
          addOp({
            path: "profile",
            title: "Favorite color",
            body: "Green is my favorite color.",
            sourceQuote: "Actually my favorite color is green.",
            replaces: [confirmed.id],
          }),
          addOp({
            path: "notes",
            title: "Renamed color note",
            body: "Green is my favorite color.",
            sourceQuote: "Actually my favorite color is green.",
            replaces: [confirmed.id],
          }),
        ]),
      ],
      "mock",
    );
    const providers = new ProviderRegistry([driver]);
    const learning = new MemoryLearningService({ db, providers, now: () => NOW });
    const msg = addMessage(db, bot, chat, "Actually my favorite color is green.");
    const result = await learning.extractMessage(msg.messageId);
    expect(result).toEqual({ status: "processed", applied: 0, rejected: 3 });
    expect(getMemoryNode(db, confirmed.id)).toMatchObject({
      status: "active",
      confidence: "confirmed",
      body: "Blue is my favorite color.",
    });
    expect(listMemoryNodes(db, { status: "archived", limit: 10 })).toEqual([]);
    expect(listMemoryNodes(db, { status: "all", limit: 10 })).toHaveLength(1);
    await learning.stop();
    db.close();
  });
  test("deduplicates matching inferred notes and skips shared duplicates", async () => {
    const calls: MockCall[] = [
      jsonReply([
        addOp({
          path: "notes",
          title: "Jazz",
          body: "likes jazz music!",
          sourceQuote: "I really like jazz music.",
        }),
        addOp({
          path: "notes",
          title: "Shared thing",
          body: "shared favorite thing",
          sourceQuote: "I really like jazz music.",
        }),
      ]),
    ];
    const h = setup(calls);
    const own = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "notes",
      title: "Jazz old",
      body: "Likes jazz music.",
      confidence: "inferred",
      origin: "auto",
    });
    const shared = insertMemoryNode(h.db, {
      botId: null,
      path: "notes",
      title: "Shared",
      body: "Shared favorite thing.",
      confidence: "inferred",
      origin: "auto",
    });
    const msg = addMessage(h.db, h.bot, h.chat, "I really like jazz music.");
    const result = await h.learning.extractMessage(msg.messageId);
    expect(result).toEqual({ status: "processed", applied: 1, rejected: 0 });
    const ownNodes = listMemoryNodes(h.db, { botId: h.bot.id, limit: 20 });
    expect(ownNodes.map((node) => node.id).sort()).toEqual([own.id, shared.id].sort());
    expect(getMemoryNode(h.db, own.id)?.sourceQuote).toBe("I really like jazz music.");
    await cleanupLearning(h);
  });

  test("respects global and per-bot learning_paused including in-flight extraction", async () => {
    const global = setup([jsonReply([addOp()])]);
    updateMemorySettings(global.db, null, { learningPaused: true }, NOW);
    const gMsg = addMessage(global.db, global.bot, global.chat, "I love hiking in the Alps.");
    expect(await global.learning.extractMessage(gMsg.messageId)).toEqual({ status: "skipped", applied: 0 });
    expect(global.driver.requests).toHaveLength(0);
    expect(getProcessedMessage(global.db, gMsg.messageId)?.status).toBe("skipped");
    await cleanupLearning(global);

    const perBot = setup([jsonReply([addOp()])]);
    updateMemorySettings(perBot.db, perBot.bot.id, { learningPaused: true }, NOW);
    const bMsg = addMessage(perBot.db, perBot.bot, perBot.chat, "I love hiking in the Alps.");
    expect(await perBot.learning.extractMessage(bMsg.messageId)).toEqual({ status: "skipped", applied: 0 });
    expect(perBot.driver.requests).toHaveLength(0);
    await cleanupLearning(perBot);

    const gate = makeGate();
    let markStarted: () => void = () => {};
    const started = new Promise<void>((resolve) => {
      markStarted = resolve;
    });
    const inFlight = setup([
      {
        gate: gate.promise,
        onStart: markStarted,
        events: textThenFinish(JSON.stringify({ ops: [addOp()] })),
      },
    ]);
    const msg = addMessage(inFlight.db, inFlight.bot, inFlight.chat, "I love hiking in the Alps.");
    const promise = inFlight.learning.extractMessage(msg.messageId);
    await started;
    updateMemorySettings(inFlight.db, inFlight.bot.id, { learningPaused: true }, NOW);
    gate.open();
    expect(await promise).toEqual({ status: "paused", applied: 0 });
    expect(listMemoryNodes(inFlight.db, { botId: inFlight.bot.id, limit: 10 })).toEqual([]);
    expect(getProcessedMessage(inFlight.db, msg.messageId)?.status).toBe("skipped");
    await cleanupLearning(inFlight);
  });

  test("discards ops when allowSensitive changes generation in flight", async () => {
    const gate = makeGate();
    let markStarted: () => void = () => {};
    const started = new Promise<void>((resolve) => {
      markStarted = resolve;
    });
    const h = setup([
      {
        gate: gate.promise,
        onStart: markStarted,
        events: textThenFinish(JSON.stringify({ ops: [addOp()] })),
      },
    ]);
    const msg = addMessage(h.db, h.bot, h.chat, "I love hiking in the Alps.");
    const promise = h.learning.extractMessage(msg.messageId);
    await started;
    updateMemorySettings(h.db, h.bot.id, { allowSensitive: true }, NOW);
    gate.open();
    expect(await promise).toEqual({ status: "paused", applied: 0 });
    expect(listMemoryNodes(h.db, { botId: h.bot.id, limit: 10 })).toEqual([]);
    expect(getProcessedMessage(h.db, msg.messageId)).toBeNull();
    await cleanupLearning(h);
  });

  test("messages sent while paused are not learned retroactively by the sweep", async () => {
    const h = setup([jsonReply([addOp({ sourceQuote: "After unpausing I went hiking." })])]);
    updateMemorySettings(h.db, h.bot.id, { learningPaused: true }, "2026-06-01T00:00:00.000Z");
    const paused = addMessage(h.db, h.bot, h.chat, "While paused I talked about an old plan.", {
      createdAt: "2026-06-01T01:00:00.000Z",
    });
    updateMemorySettings(h.db, h.bot.id, { learningPaused: false }, "2026-06-01T02:00:00.000Z");
    expect(getEffectiveMemorySettings(h.db, h.bot.id).effectiveWatermark).toBe("2026-06-01T02:00:00.000Z");
    expect(await h.learning.sweep()).toEqual({ processed: 0, applied: 0 });
    expect(h.driver.requests).toHaveLength(0);
    expect(getProcessedMessage(h.db, paused.messageId)?.status).toBe("skipped");

    const after = addMessage(h.db, h.bot, h.chat, "After unpausing I went hiking.", {
      createdAt: "2026-06-01T03:00:00.000Z",
    });
    expect(await h.learning.sweep()).toEqual({ processed: 1, applied: 1 });
    expect(h.driver.requests).toHaveLength(1);
    expect(getProcessedMessage(h.db, after.messageId)?.status).toBe("processed");
    const nodes = listMemoryNodes(h.db, { botId: h.bot.id, limit: 10 });
    expect(nodes).toHaveLength(1);
    await cleanupLearning(h);
  });

  test("skips sensitive notes when allowSensitive is false and allows them when true", async () => {
    const h = setup([
      jsonReply([
        addOp({
          path: "profile",
          title: "Health",
          body: "Has asthma.",
          sourceQuote: "My health condition is asthma.",
          sensitive: true,
        }),
      ]),
      jsonReply([
        addOp({
          path: "profile",
          title: "Health",
          body: "Has asthma.",
          sourceQuote: "My health condition is asthma.",
          sensitive: true,
        }),
      ]),
    ]);
    const first = addMessage(h.db, h.bot, h.chat, "My health condition is asthma.");
    expect(await h.learning.extractMessage(first.messageId)).toEqual({
      status: "processed",
      applied: 0,
      rejected: 0,
    });
    expect(listMemoryNodes(h.db, { botId: h.bot.id, limit: 10 })).toEqual([]);
    updateMemorySettings(h.db, h.bot.id, { allowSensitive: true }, NOW);
    const second = addMessage(h.db, h.bot, h.chat, "My health condition is asthma.");
    expect(await h.learning.extractMessage(second.messageId)).toEqual({
      status: "processed",
      applied: 1,
      rejected: 0,
    });
    const nodes = listMemoryNodes(h.db, { botId: h.bot.id, limit: 10 });
    expect(nodes).toHaveLength(1);
    expect(nodes[0]?.title).toBe("Health");
    await cleanupLearning(h);
  });

  test("uses dedicated memoryProvider and memoryModel while chat keeps the bot provider", async () => {
    const chatDriver = new MockDriver([{ events: sendMessageCall("Nice.") }], "mock");
    const extractDriver = new MockDriver([jsonReply([addOp()])], "extractor");
    const providers = new ProviderRegistry([chatDriver, extractDriver]);
    const db = openDatabase(":memory:");
    const learning = new MemoryLearningService({ db, providers, now: () => NOW });
    const bot = insertBot(db, { name: "Bot", instructions: "", provider: "mock", model: "chat-model" });
    const chat = insertChat(db, { botId: bot.id, title: "chat" });
    updateMemorySettings(
      db,
      bot.id,
      { memoryProvider: "extractor", memoryModel: "extract-model" },
      NOW,
    );
    const runner = new TurnRunner({
      db,
      providers,
      onTurnCompleted: (info) => learning.onTurnCompleted(info),
    });
    learning.start();
    const c = collector();
    runner.start({
      chat,
      bot,
      text: "I love hiking in the Alps.",
      signal: new AbortController().signal,
      emit: c.emit,
    });
    await c.finished;
    await learning.waitForIdle();
    expect(chatDriver.requests).toHaveLength(1);
    expect(chatDriver.requests[0]?.model).toBe("chat-model");
    expect(extractDriver.requests).toHaveLength(1);
    expect(extractDriver.requests[0]?.model).toBe("extract-model");
    expect(extractDriver.requests[0]?.tools).toEqual([]);
    expect(listMemoryNodes(db, { botId: bot.id, limit: 10 })).toHaveLength(1);
    await runner.shutdown();
    await learning.stop();
    db.close();
  });

  test("extraction errors and invalid JSON never fail or delay the user's reply", async () => {
    const failingCalls: MockCall[] = [
      { error: new ProviderError("provider_unreachable", "Broken provider.") },
      jsonReply([], "this is not json"),
    ];
    for (const failingCall of failingCalls) {
      const gate = makeGate();
      let markStarted: () => void = () => {};
      const started = new Promise<void>((resolve) => {
        markStarted = resolve;
      });
      const h = setup([
        { events: sendMessageCall("Reply is ready.") },
        { ...failingCall, gate: gate.promise, onStart: markStarted },
      ]);
      const runner = new TurnRunner({
        db: h.db,
        providers: h.providers,
        onTurnCompleted: (info) => h.learning.onTurnCompleted(info),
      });
      h.learning.start();
      const c = collector();
      runner.start({
        chat: h.chat,
        bot: h.bot,
        text: "I love hiking in the Alps.",
        signal: new AbortController().signal,
        emit: c.emit,
      });
      await c.finished;
      expect(c.events.at(-1)?.type).toBe("turn.completed");
      await started;
      const replies = h.db
        .query<{ role: string; status: string }, []>("SELECT role, status FROM messages ORDER BY seq")
        .all();
      expect(replies).toContainEqual({ role: "assistant", status: "complete" });
      gate.open();
      await h.learning.waitForIdle();
      const userMessage = h.db
        .query<{ id: string }, []>("SELECT id FROM messages WHERE role = 'user' LIMIT 1")
        .get();
      expect(userMessage).toBeDefined();
      const processed = getProcessedMessage(h.db, userMessage?.id ?? "");
      expect(processed?.status).toBe("failed");
      expect(processed?.attempts).toBe(1);
      expect(listMemoryNodes(h.db, { botId: h.bot.id, limit: 10 })).toEqual([]);
      await runner.shutdown();
      await cleanupLearning(h);
    }
  });

  test("does not learn from assistant, internal, attachment-only, failed or aborted turns or tasks", async () => {
    const h = setup([
      jsonReply([
        addOp({
          path: "profile",
          title: "Cat",
          body: "Adopted a cat named Miso.",
          sourceQuote: "I adopted a cat named Miso.",
        }),
      ]),
    ]);
    const assistant = addMessage(h.db, h.bot, h.chat, "Assistant said something.", { role: "assistant" });
    const internal = addMessage(h.db, h.bot, h.chat, "tool output", {
      role: "assistant",
      visibility: "internal",
    });
    const failed = addMessage(h.db, h.bot, h.chat, "I love hiking in the Alps.", { turnStatus: "failed" });
    const aborted = addMessage(h.db, h.bot, h.chat, "I love hiking in the Alps.", { turnStatus: "aborted" });
    const attachmentOnly = addMessage(h.db, h.bot, h.chat, "", {
      blocks: [
        {
          type: "file",
          attachmentId: "att_1",
          mimeType: "application/pdf",
          filename: "bank-statement.pdf",
          sizeBytes: 100,
        },
      ],
    });
    for (const id of [assistant.messageId, internal.messageId, failed.messageId, aborted.messageId, attachmentOnly.messageId]) {
      expect((await h.learning.extractMessage(id)).status).toBe("skipped");
    }
    insertTask(h.db, {
      botId: h.bot.id,
      chatId: h.chat.id,
      title: "Routine task",
      prompt: "Automated prompt with secret words.",
    });
    expect(listSweepCandidateMessages(h.db, 40).map((item) => item.id)).not.toContain(assistant.messageId);
    expect(await h.learning.sweep()).toEqual({ processed: 0, applied: 0 });
    expect(h.driver.requests).toHaveLength(0);
    expect(listMemoryNodes(h.db, { botId: h.bot.id, limit: 10 })).toEqual([]);

    // A visible user message with text plus an attachment only sends its text blocks.
    const withFile = addMessage(h.db, h.bot, h.chat, "I adopted a cat named Miso.", {
      blocks: [
        { type: "text", text: "I adopted a cat named Miso." },
        {
          type: "file",
          attachmentId: "att_secret",
          mimeType: "application/pdf",
          filename: "secret-bank-statement.pdf",
          sizeBytes: 100,
        },
      ],
    });
    const result = await h.learning.extractMessage(withFile.messageId);
    expect(result.status).toBe("processed");
    expect(result.applied).toBe(1);
    const payloadText = firstUserText(h.driver.requests[0]);
    expect(payloadText).not.toContain("secret-bank-statement.pdf");
    expect(payloadText).not.toContain("att_secret");
    expect(payloadText).toContain("I adopted a cat named Miso.");
    await cleanupLearning(h);
  });

  test("processes each message idempotently, sequentially and concurrently", async () => {
    const h = setup([jsonReply([addOp()])]);
    const { messageId } = addMessage(h.db, h.bot, h.chat, "I love hiking in the Alps.");
    expect(await h.learning.extractMessage(messageId)).toEqual({
      status: "processed",
      applied: 1,
      rejected: 0,
    });
    expect(await h.learning.extractMessage(messageId)).toEqual({ status: "skipped", applied: 0 });
    expect(h.driver.requests).toHaveLength(1);
    expect(listMemoryNodes(h.db, { botId: h.bot.id, limit: 10 })).toHaveLength(1);

    const gate = makeGate();
    const started = makeGate();
    const h2 = setup([
      {
        gate: gate.promise,
        onStart: () => started.open(),
        events: textThenFinish(JSON.stringify({ ops: [addOp()] })),
      },
    ]);
    const second = addMessage(h2.db, h2.bot, h2.chat, "I love hiking in the Alps.");
    const p1 = h2.learning.extractMessage(second.messageId);
    const p2 = h2.learning.extractMessage(second.messageId);
    expect(p1).toBe(p2);
    await started.promise;
    gate.open();
    expect(await p1).toEqual({ status: "processed", applied: 1, rejected: 0 });
    expect(h2.driver.requests).toHaveLength(1);
    expect(listMemoryNodes(h2.db, { botId: h2.bot.id, limit: 10 })).toHaveLength(1);
    await cleanupLearning(h2);
    await cleanupLearning(h);
  });

  test("never re-learns permanently forgotten facts and keeps manual tools working", async () => {
    const h = setup([
      jsonReply([
        addOp({
          path: "profile",
          title: "Coffee",
          body: "Likes dark roast coffee.",
          sourceQuote: "I still like dark roast coffee.",
        }),
      ]),
    ]);
    const inserted = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "profile",
      title: "Coffee",
      body: "Likes dark roast coffee.",
    });
    expect(permanentlyForgetMemoryNode(h.db, inserted.id)).toBe(true);
    expect(isFactForgotten(h.db, h.bot.id, "Coffee", "Likes dark roast coffee.")).toBe(true);
    const { messageId } = addMessage(h.db, h.bot, h.chat, "I still like dark roast coffee.");
    const result = await h.learning.extractMessage(messageId);
    expect(result).toEqual({ status: "processed", applied: 0, rejected: 1 });
    expect(listMemoryNodes(h.db, { botId: h.bot.id, status: "all", limit: 10 })).toEqual([]);

    const inferred = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "profile",
      title: "Tea",
      body: "Likes old tea.",
      confidence: "inferred",
      origin: "auto",
    });
    const updated = runMemoryTool(
      h.db,
      h.bot.id,
      "update_memory",
      JSON.stringify({ action: "update", id: inferred.id, body: "Likes new tea." }),
    );
    expect(updated).toMatchObject({ valid: true, ok: true });
    expect(getMemoryNode(h.db, inferred.id)).toMatchObject({
      confidence: "confirmed",
      body: "Likes new tea.",
    });
    const recalled = runMemoryTool(
      h.db,
      h.bot.id,
      "recall_memory",
      JSON.stringify({ query: "new tea" }),
    );
    expect(recalled.ok).toBe(true);
    expect(recalled.output).toContain(inferred.id);
    await cleanupLearning(h);
  });

  test("learning treats the same body on different paths as distinct inferred notes", async () => {
    const h = setup([
      jsonReply([
        addOp({
          path: "workstreams/alpha",
          title: "Alpha",
          body: "In progress",
          sourceQuote: "Alpha is in progress.",
        }),
        addOp({
          path: "workstreams/beta",
          title: "Beta",
          body: "In progress",
          sourceQuote: "Beta is in progress.",
        }),
      ]),
    ]);
    const { messageId } = addMessage(h.db, h.bot, h.chat, "Alpha is in progress. Beta is in progress.");
    expect(await h.learning.extractMessage(messageId)).toEqual({
      status: "processed",
      applied: 2,
      rejected: 0,
    });
    const nodes = listMemoryNodes(h.db, { botId: h.bot.id, status: "active", limit: 10 });
    expect(nodes.map((node) => `${node.path}:${node.title}`).sort()).toEqual([
      "workstreams/alpha:Alpha",
      "workstreams/beta:Beta",
    ]);
    await cleanupLearning(h);
  });

  test("permanent forget during in-flight extraction discards reworded ops and marks the message skipped", async () => {
    const gate = makeGate();
    let markStarted: () => void = () => {};
    const started = new Promise<void>((resolve) => {
      markStarted = resolve;
    });
    const h = setup([
      {
        gate: gate.promise,
        onStart: markStarted,
        events: textThenFinish(
          JSON.stringify({
            ops: [
              addOp({
                path: "profile",
                title: "Coffee",
                body: "Enjoys dark roast coffee.",
                sourceQuote: "I prefer dark roast coffee.",
              }),
            ],
          }),
        ),
      },
    ]);
    const forgotten = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "profile",
      title: "Coffee",
      body: "Likes dark roast coffee.",
    });
    const { messageId } = addMessage(h.db, h.bot, h.chat, "I prefer dark roast coffee.");
    const promise = h.learning.extractMessage(messageId);
    await started;
    expect(permanentlyForgetMemoryNode(h.db, forgotten.id)).toBe(true);
    expect(getEffectiveMemorySettings(h.db, h.bot.id).botForgetGeneration).toBe(1);
    gate.open();
    expect(await promise).toEqual({ status: "skipped", applied: 0 });
    expect(listMemoryNodes(h.db, { botId: h.bot.id, status: "all", limit: 10 })).toEqual([]);
    expect(getProcessedMessage(h.db, messageId)?.status).toBe("skipped");
    const requestsBefore = h.driver.requests.length;
    expect(await h.learning.sweep()).toEqual({ processed: 0, applied: 0 });
    expect(h.driver.requests).toHaveLength(requestsBefore);
    await cleanupLearning(h);
  });

  test("forgetting a shared note invalidates in-flight extraction while another bot's forget does not", async () => {
    const sharedGate = makeGate();
    let markSharedStarted: () => void = () => {};
    const sharedStarted = new Promise<void>((resolve) => {
      markSharedStarted = resolve;
    });
    const h = setup([
      {
        gate: sharedGate.promise,
        onStart: markSharedStarted,
        events: textThenFinish(
          JSON.stringify({
            ops: [
              addOp({
                path: "profile",
                title: "Hobby",
                body: "Enjoys painting.",
                sourceQuote: "I enjoy painting.",
              }),
            ],
          }),
        ),
      },
    ]);
    const sharedNote = insertMemoryNode(h.db, {
      botId: null,
      path: "rules",
      title: "Shared rule",
      body: "Be kind always.",
    });
    const sharedMessage = addMessage(h.db, h.bot, h.chat, "I enjoy painting.");
    const sharedPromise = h.learning.extractMessage(sharedMessage.messageId);
    await sharedStarted;
    expect(permanentlyForgetMemoryNode(h.db, sharedNote.id)).toBe(true);
    expect(getEffectiveMemorySettings(h.db, h.bot.id).globalForgetGeneration).toBe(1);
    sharedGate.open();
    expect(await sharedPromise).toEqual({ status: "skipped", applied: 0 });
    expect(getProcessedMessage(h.db, sharedMessage.messageId)?.status).toBe("skipped");
    expect(listMemoryNodes(h.db, { botId: h.bot.id, status: "all", limit: 10 })).toEqual([]);
    await cleanupLearning(h);

    const otherGate = makeGate();
    let markOtherStarted: () => void = () => {};
    const otherStarted = new Promise<void>((resolve) => {
      markOtherStarted = resolve;
    });
    const h2 = setup([
      {
        gate: otherGate.promise,
        onStart: markOtherStarted,
        events: textThenFinish(
          JSON.stringify({
            ops: [
              addOp({
                path: "profile",
                title: "Hobby",
                body: "Enjoys painting.",
                sourceQuote: "I enjoy painting.",
              }),
            ],
          }),
        ),
      },
    ]);
    const botB = insertBot(h2.db, { name: "Other bot", instructions: "", provider: "mock", model: "chat-model" });
    const otherNote = insertMemoryNode(h2.db, {
      botId: botB.id,
      path: "profile",
      title: "Other note",
      body: "Another bot fact.",
    });
    const otherMessage = addMessage(h2.db, h2.bot, h2.chat, "I enjoy painting.");
    const otherPromise = h2.learning.extractMessage(otherMessage.messageId);
    await otherStarted;
    expect(permanentlyForgetMemoryNode(h2.db, otherNote.id)).toBe(true);
    expect(getEffectiveMemorySettings(h2.db, h2.bot.id).botForgetGeneration).toBe(0);
    expect(getEffectiveMemorySettings(h2.db, h2.bot.id).globalForgetGeneration).toBe(0);
    expect(getEffectiveMemorySettings(h2.db, botB.id).botForgetGeneration).toBe(1);
    otherGate.open();
    expect(await otherPromise).toEqual({ status: "processed", applied: 1, rejected: 0 });
    const learned = listMemoryNodes(h2.db, { botId: h2.bot.id, status: "active", limit: 10 });
    expect(learned).toHaveLength(1);
    expect(learned[0]).toMatchObject({ title: "Hobby", body: "Enjoys painting." });
    await cleanupLearning(h2);
  });

  test("manually archived facts are not recreated by learning and can be restored", async () => {
    const h = setup([
      jsonReply([
        addOp({
          path: "profile",
          title: "Tea",
          body: "Likes green tea.",
          sourceQuote: "I like green tea.",
        }),
      ]),
    ]);
    const archived = insertMemoryNode(h.db, {
      botId: h.bot.id,
      path: "profile",
      title: "Tea",
      body: "Likes green tea.",
    });
    archiveMemoryNode(h.db, archived.id, "manual", { now: NOW });
    expect(hasManuallyArchivedFact(h.db, h.bot.id, "likes GREEN tea!")).toBe(true);
    const { messageId } = addMessage(h.db, h.bot, h.chat, "I like green tea.");
    expect(await h.learning.extractMessage(messageId)).toEqual({
      status: "processed",
      applied: 0,
      rejected: 1,
    });
    expect(getMemoryNode(h.db, archived.id)?.status).toBe("archived");
    expect(listMemoryNodes(h.db, { botId: h.bot.id, status: "active", limit: 10 })).toEqual([]);

    const restored = restoreMemoryNode(h.db, archived.id, NOW);
    expect(restored.kind).toBe("restored");
    if (restored.kind === "restored") {
      expect(restored.node).toMatchObject({ id: archived.id, status: "active", confidence: "confirmed" });
    }
    expect(hasManuallyArchivedFact(h.db, h.bot.id, "Likes green tea.")).toBe(false);
    const second = addMessage(h.db, h.bot, h.chat, "I like green tea.");
    expect(await h.learning.extractMessage(second.messageId)).toEqual({
      status: "processed",
      applied: 0,
      rejected: 0,
    });
    const active = listMemoryNodes(h.db, { botId: h.bot.id, status: "active", limit: 10 });
    expect(active.map((node) => node.id)).toEqual([archived.id]);
    await cleanupLearning(h);
  });

  test("aborts in-flight extraction on stop without marking it failed", async () => {
    const gate = makeGate();
    let markStarted: () => void = () => {};
    const started = new Promise<void>((resolve) => {
      markStarted = resolve;
    });
    const h = setup([
      {
        gate: gate.promise,
        ignoreSignal: true,
        onStart: markStarted,
        events: textThenFinish(JSON.stringify({ ops: [addOp()] })),
      },
    ]);
    const { messageId } = addMessage(h.db, h.bot, h.chat, "I love hiking in the Alps.");
    const promise = h.learning.extractMessage(messageId);
    await started;
    await h.learning.stop();
    const result = await promise;
    expect(result.status).toBe("skipped");
    expect(getProcessedMessage(h.db, messageId)).toBeNull();
    gate.open();
    h.db.close();
  });
});
