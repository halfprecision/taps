import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createApp, type App } from "../src/app.ts";
import { DEFAULT_CONFIG } from "../src/config/config.ts";
import { openDatabase } from "../src/db/database.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { listPresets } from "../src/providers/presets.ts";
import { ProviderError } from "../src/providers/types.ts";
import { startServer } from "../src/server.ts";
import { MockDriver, sendMessageCall, sendMessageCallFragmented, textThenFinish, type MockCall } from "./support/mock-driver.ts";

interface ApiHarness {
  readonly db: Database;
  readonly driver: MockDriver;
  readonly app: App;
  readonly server: Server<undefined>;
  readonly base: string;
  readonly bot: Bot;
  readonly chat: Chat;
}

const running: ApiHarness[] = [];

async function harness(
  calls: readonly MockCall[],
  options: { pingIntervalMs?: number; disconnectGraceMs?: number } = {},
): Promise<ApiHarness> {
  const db = openDatabase(":memory:");
  const driver = new MockDriver(calls);
  const app = createApp({
    db,
    providers: new ProviderRegistry([driver]),
    pingIntervalMs: options.pingIntervalMs,
    disconnectGraceMs: options.disconnectGraceMs,
  });
  const server = startServer(DEFAULT_CONFIG, 0, app);
  const base = `http://127.0.0.1:${server.port}`;

  const botResponse = await fetch(`${base}/v1/bots`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ name: "Testbot", provider: "mock", model: "test-model" }),
  });
  const bot = ((await botResponse.json()) as { bot: Bot }).bot;
  const chatResponse = await fetch(`${base}/v1/chats`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ botId: bot.id, title: "chat" }),
  });
  const chat = ((await chatResponse.json()) as { chat: Chat }).chat;

  const h: ApiHarness = { db, driver, app, server, base, bot, chat };
  running.push(h);
  return h;
}

afterEach(async () => {
  while (running.length > 0) {
    const h = running.pop();
    if (h === undefined) break;
    await h.app.shutdown().catch(() => {});
    await h.server.stop(true);
    h.db.close();
  }
});

function postJson(base: string, path: string, body: unknown, headers: Record<string, string> = {}): Promise<Response> {
  return fetch(`${base}${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

interface SseEvent {
  readonly id: string;
  readonly event: string;
  readonly data: Record<string, unknown>;
}

function parseSse(text: string): SseEvent[] {
  const events: SseEvent[] = [];
  for (const block of text.split("\n\n")) {
    if (block === "" || block.startsWith(":")) continue;
    let id = "";
    let event = "";
    let data = "";
    for (const line of block.split("\n")) {
      if (line.startsWith("id: ")) id = line.slice(4);
      else if (line.startsWith("event: ")) event = line.slice(7);
      else if (line.startsWith("data: ")) data = line.slice(6);
    }
    if (event !== "") {
      events.push({ id, event, data: JSON.parse(data) as Record<string, unknown> });
    }
  }
  return events;
}

async function readStream(response: Response): Promise<string> {
  return await response.text();
}

describe("HTTP API", () => {
  test("health keeps working through the app", async () => {
    const h = await harness([]);
    const response = await fetch(`${h.base}/health`);
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ status: "ok" });
    const missing = await fetch(`${h.base}/nope`);
    expect(missing.status).toBe(404);
  });

  test("providers lists the registered drivers", async () => {
    const h = await harness([]);
    const response = await fetch(`${h.base}/v1/providers`);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      providers: [{ id: "mock", preset: null, source: "config" }],
      presets: listPresets(),
      canManageProviders: true,
      requiresAdminToken: false,
      cliProviders: [],
    });
  });

  test("bot CRUD", async () => {
    const h = await harness([]);
    const created = await postJson(h.base, "/v1/bots", { name: "Second", instructions: "Be nice.", provider: "mock", model: "m2" });
    expect(created.status).toBe(201);
    const bot = ((await created.json()) as { bot: Bot }).bot;
    expect(bot.name).toBe("Second");
    expect(bot.instructions).toBe("Be nice.");

    const list = await (await fetch(`${h.base}/v1/bots`)).json() as { bots: Bot[] };
    expect(list.bots.map((b) => b.name)).toEqual(["Testbot", "Second"]);

    const got = await (await fetch(`${h.base}/v1/bots/${bot.id}`)).json() as { bot: Bot };
    expect(got.bot.id).toBe(bot.id);

    const patched = await fetch(`${h.base}/v1/bots/${bot.id}`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ name: "Renamed" }),
    });
    expect(patched.status).toBe(200);
    expect(((await patched.json()) as { bot: Bot }).bot.name).toBe("Renamed");

    expect((await fetch(`${h.base}/v1/bots/missing`)).status).toBe(404);
  });

  test("chat CRUD and filtering", async () => {
    const h = await harness([]);
    const other = await postJson(h.base, "/v1/bots", { name: "Other", provider: "mock", model: "m" });
    const otherBot = ((await other.json()) as { bot: Bot }).bot;

    const created = await postJson(h.base, "/v1/chats", { botId: otherBot.id, title: "second chat" });
    expect(created.status).toBe(201);
    const chat = ((await created.json()) as { chat: Chat }).chat;
    expect(chat.botId).toBe(otherBot.id);

    const all = await (await fetch(`${h.base}/v1/chats`)).json() as { chats: Chat[] };
    expect(all.chats).toHaveLength(2);
    const filtered = await (await fetch(`${h.base}/v1/chats?botId=${otherBot.id}`)).json() as { chats: Chat[] };
    expect(filtered.chats.map((c) => c.id)).toEqual([chat.id]);

    const patched = await fetch(`${h.base}/v1/chats/${chat.id}`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ title: "new title" }),
    });
    // Renaming is not activity, so it must not reorder the chat list.
    expect(((await patched.json()) as { chat: Chat }).chat).toEqual({ ...chat, title: "new title" });

    expect((await postJson(h.base, "/v1/chats", { botId: "missing" })).status).toBe(404);
    expect((await fetch(`${h.base}/v1/chats/missing`)).status).toBe(404);
  });

  test("error codes: 400 invalid_json, 400 invalid_request, 404, 405, 415", async () => {
    const h = await harness([]);

    const badJson = await postJson(h.base, "/v1/bots", "{not json");
    expect(badJson.status).toBe(400);
    expect(await badJson.json()).toMatchObject({ error: "invalid_json" });

    const unknownField = await postJson(h.base, "/v1/bots", { name: "x", provider: "mock", model: "m", extra: 1 });
    expect(unknownField.status).toBe(400);
    expect(await unknownField.json()).toMatchObject({ error: "invalid_request" });

    const badName = await postJson(h.base, "/v1/bots", { name: "   ", provider: "mock", model: "m" });
    expect(badName.status).toBe(400);

    const unknownProvider = await postJson(h.base, "/v1/bots", { name: "x", provider: "nope", model: "m" });
    expect(unknownProvider.status).toBe(400);

    const emptyPatch = await fetch(`${h.base}/v1/bots/${h.bot.id}`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({}),
    });
    expect(emptyPatch.status).toBe(400);

    const wrongType = await fetch(`${h.base}/v1/bots`, {
      method: "POST",
      headers: { "Content-Type": "text/plain" },
      body: "hello",
    });
    expect(wrongType.status).toBe(415);
    expect(await wrongType.json()).toMatchObject({ error: "unsupported_media_type" });

    const wrongMethod = await fetch(`${h.base}/v1/bots`, { method: "DELETE" });
    expect(wrongMethod.status).toBe(405);
    expect(wrongMethod.headers.get("allow")).toBe("GET, POST");
    expect(await wrongMethod.json()).toMatchObject({ error: "method_not_allowed" });

    const unknownPath = await fetch(`${h.base}/v1/nope`, { method: "DELETE" });
    expect(unknownPath.status).toBe(404);

    const badLimit = await fetch(`${h.base}/v1/chats/${h.chat.id}/messages?limit=0`);
    expect(badLimit.status).toBe(400);
    const badBefore = await fetch(`${h.base}/v1/chats/${h.chat.id}/messages?before=abc`);
    expect(badBefore.status).toBe(400);
  });

  test("413 payload_too_large from the handler check", async () => {
    const h = await harness([]);
    const big = JSON.stringify({ name: "x".repeat(2 * 1024 * 1024) });
    // Directly at the app: no server-level limit, so the handler check responds.
    const response = await h.app.fetch(
      new Request("http://localhost/v1/bots", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: big,
      }),
    );
    expect(response.status).toBe(413);
    expect(await response.json()).toMatchObject({ error: "payload_too_large" });

    // Over real HTTP the server rejects the oversized body itself.
    const overHttp = await postJson(h.base, "/v1/bots", big);
    expect(overHttp.status).toBe(413);
  });

  test("500 internal_error when the database is gone", async () => {
    const h = await harness([]);
    h.db.close();
    const response = await fetch(`${h.base}/v1/bots`);
    expect(response.status).toBe(500);
    expect(await response.json()).toMatchObject({ error: "internal_error" });
  });

  test("empty message list and paging", async () => {
    const h = await harness([
      { events: sendMessageCall("one") },
      { events: sendMessageCall("two") },
      { events: sendMessageCall("three") },
    ]);
    const empty = await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages`)).json() as {
      messages: unknown[];
      nextBefore: unknown;
    };
    expect(empty).toEqual({ messages: [], nextBefore: null });

    for (const text of ["a", "b", "c"]) {
      const response = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text });
      expect(response.status).toBe(200);
      await readStream(response);
    }

    const page1 = await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages?limit=2`)).json() as {
      messages: { seq: number; role: string }[];
      nextBefore: number | null;
    };
    expect(page1.messages.map((m) => m.seq)).toEqual([5, 6]);
    expect(page1.nextBefore).toBe(5);

    const page2 = await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages?limit=2&before=${page1.nextBefore}`)).json() as {
      messages: { seq: number }[];
      nextBefore: number | null;
    };
    expect(page2.messages.map((m) => m.seq)).toEqual([3, 4]);
    expect(page2.nextBefore).toBe(3);

    const page3 = await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages?limit=2&before=${page2.nextBefore}`)).json() as {
      messages: { seq: number }[];
      nextBefore: number | null;
    };
    expect(page3.messages.map((m) => m.seq)).toEqual([1, 2]);
    expect(page3.nextBefore).toBeNull();
  });

  test("a full turn streams SSE events in order and stores matching history", async () => {
    const h = await harness([{ events: sendMessageCallFragmented("hello world", 5) }]);
    const response = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text: "hi there" });
    expect(response.status).toBe(200);
    expect(response.headers.get("content-type")).toBe("text/event-stream; charset=utf-8");
    expect(response.headers.get("cache-control")).toBe("no-store");
    expect(response.headers.get("x-accel-buffering")).toBe("no");

    const events = parseSse(await readStream(response));
    expect(events.map((e) => e.event)).toEqual([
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
    expect(events.map((e) => e.id)).toEqual(["1", "2", "3", "4", "5", "6", "7", "8", "9"]);
    for (const event of events) {
      expect(event.data["type"]).toBe(event.event);
    }
    const started = events[0]?.data;
    expect(started).toMatchObject({ chatId: h.chat.id });
    const deltas = events.filter((e) => e.event === "block.delta").map((e) => (e.data["delta"] as { text: string }).text);
    expect(deltas.join("")).toBe("hello world");
    const completed = events.find((e) => e.event === "message.completed")?.data["message"] as {
      blocks: { type: string; text: string }[];
      status: string;
    };
    expect(completed.status).toBe("complete");
    expect(completed.blocks).toEqual([{ type: "text", text: "hello world" }]);

    // Stored history matches the stream.
    const history = await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages`)).json() as {
      messages: {
        role: string;
        status: string;
        blocks: unknown[];
        turn?: { status: string; error: unknown };
      }[];
      nextBefore: unknown;
    };
    expect(history.messages).toHaveLength(2);
    expect(history.messages[0]).toMatchObject({ role: "user", status: "complete", turn: { status: "completed", error: null } });
    expect(history.messages[0]?.blocks).toEqual([{ type: "text", text: "hi there" }]);
    expect(history.messages[1]).toMatchObject({ role: "assistant", status: "complete" });
    expect(history.messages[1]?.blocks).toEqual([{ type: "text", text: "hello world" }]);
    expect("visibility" in (history.messages[1] ?? {})).toBe(false);
  });

  test("409 while a turn runs, then the chat is usable again", async () => {
    let openGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      openGate = resolve;
    });
    const h = await harness([{ gate, events: sendMessageCall("done") }, { events: sendMessageCall("next") }]);

    const first = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text: "first" });
    expect(first.status).toBe(200);
    const reader = first.body?.getReader();
    const decoder = new TextDecoder();
    let firstText = "";
    const firstChunk = await reader?.read();
    if (firstChunk?.value) firstText += decoder.decode(firstChunk.value, { stream: true });

    const second = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text: "second" });
    expect(second.status).toBe(409);
    expect(await second.json()).toMatchObject({ error: "turn_in_progress" });

    openGate();
    while (true) {
      const chunk = await reader?.read();
      if (chunk?.done) break;
      if (chunk?.value) firstText += decoder.decode(chunk.value, { stream: true });
    }
    expect(parseSse(firstText).map((e) => e.event)).toContain("turn.completed");

    const third = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text: "third" });
    expect(third.status).toBe(200);
    await readStream(third);
  });

  test("disconnecting aborts the turn and the chat stays usable", async () => {
    let openGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      openGate = resolve;
    });
    const h = await harness([
      { gate, ignoreSignal: true, events: sendMessageCall("late") },
      { events: sendMessageCall("after") },
    ]);

    const response = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text: "hi" });
    expect(response.status).toBe(200);
    const reader = response.body?.getReader();
    await reader?.read();
    await reader?.cancel();

    // Give the server a moment to observe the disconnect and finalise.
    let turnStatus = "";
    for (let i = 0; i < 100; i++) {
      const history = await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages`)).json() as {
        messages: { turn?: { status: string; error: { code: string } | null } }[];
      };
      turnStatus = history.messages[0]?.turn?.status ?? "";
      if (turnStatus === "aborted") break;
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
    expect(turnStatus).toBe("aborted");
    const history = await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages`)).json() as {
      messages: { turn?: { status: string; error: { code: string } | null } }[];
    };
    expect(history.messages[0]?.turn?.error?.code).toBe("aborted");
    openGate();

    const again = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text: "again" });
    expect(again.status).toBe(200);
    const events = parseSse(await readStream(again));
    expect(events[events.length - 1]?.event).toBe("turn.completed");
  });

  test("disconnecting within the grace period lets a finishing turn complete and save its answer", async () => {
    let openGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      openGate = resolve;
    });
    const h = await harness([{ gate, ignoreSignal: true, events: sendMessageCall("saved reply") }], {
      disconnectGraceMs: 2000,
    });

    const response = await postJson(
      h.base,
      `/v1/chats/${h.chat.id}/messages`,
      { text: "hi" },
      { "X-Taps-Disconnect-Grace": "1" },
    );
    expect(response.status).toBe(200);
    const reader = response.body?.getReader();
    const decoder = new TextDecoder();
    let received = "";
    while (!received.includes("event: turn.started")) {
      const chunk = await reader?.read();
      if (chunk?.done) break;
      if (chunk?.value) received += decoder.decode(chunk.value, { stream: true });
    }
    expect(received).toContain("event: turn.started");
    await reader?.cancel();
    setTimeout(openGate, 80);

    let turnStatus = "";
    let assistantBlocks: unknown = null;
    for (let i = 0; i < 200; i++) {
      const history = (await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages`)).json()) as {
        messages: { role: string; blocks: unknown; turn?: { status: string } }[];
      };
      const user = history.messages.find((message) => message.role === "user");
      turnStatus = user?.turn?.status ?? "";
      const assistant = history.messages.find((message) => message.role === "assistant");
      assistantBlocks = assistant?.blocks ?? null;
      if (turnStatus !== "" && turnStatus !== "running") break;
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
    openGate();
    expect(turnStatus).toBe("completed");
    expect(assistantBlocks).toEqual([{ type: "text", text: "saved reply" }]);
  });

  test("disconnecting past the grace period aborts when the grace header was sent", async () => {
    const gate = new Promise<void>(() => {});
    const h = await harness([{ gate, ignoreSignal: true, events: sendMessageCall("late") }], {
      disconnectGraceMs: 50,
    });

    const response = await postJson(
      h.base,
      `/v1/chats/${h.chat.id}/messages`,
      { text: "hi" },
      { "X-Taps-Disconnect-Grace": "1" },
    );
    expect(response.status).toBe(200);
    const reader = response.body?.getReader();
    await reader?.read();
    await reader?.cancel();

    let turnStatus = "";
    for (let i = 0; i < 100; i++) {
      const history = (await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages`)).json()) as {
        messages: { turn?: { status: string; error: { code: string } | null } }[];
      };
      turnStatus = history.messages[0]?.turn?.status ?? "";
      if (turnStatus === "aborted") break;
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
    expect(turnStatus).toBe("aborted");
    const history = (await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages`)).json()) as {
      messages: { turn?: { status: string; error: { code: string } | null } }[];
    };
    expect(history.messages[0]?.turn?.error?.code).toBe("aborted");
  });

  test("POST /v1/turns/:id/cancel aborts a running turn immediately during a long grace period", async () => {
    const gate = new Promise<void>(() => {});
    const h = await harness([{ gate, ignoreSignal: true, events: sendMessageCall("late") }], {
      disconnectGraceMs: 30_000,
    });

    const response = await postJson(
      h.base,
      `/v1/chats/${h.chat.id}/messages`,
      { text: "hi" },
      { "X-Taps-Disconnect-Grace": "1" },
    );
    expect(response.status).toBe(200);
    const reader = response.body?.getReader();
    const decoder = new TextDecoder();
    let received = "";
    while (!received.includes("event: turn.started")) {
      const chunk = await reader?.read();
      if (chunk?.done) break;
      if (chunk?.value) received += decoder.decode(chunk.value, { stream: true });
    }
    const started = parseSse(received).find((event) => event.event === "turn.started");
    const turnId = String(started?.data["turnId"] ?? "");
    expect(turnId).not.toBe("");
    await reader?.cancel();

    const cancelResponse = await fetch(`${h.base}/v1/turns/${turnId}/cancel`, { method: "POST" });
    expect(cancelResponse.status).toBe(200);
    const cancelBody = (await cancelResponse.json()) as { turn: { id: string; status: string } };
    expect(cancelBody.turn.id).toBe(turnId);

    const startedAt = Date.now();
    let turnStatus = "";
    for (let i = 0; i < 100; i++) {
      const history = (await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages`)).json()) as {
        messages: { role: string; turn?: { status: string } }[];
      };
      const user = history.messages.find((message) => message.role === "user");
      turnStatus = user?.turn?.status ?? "";
      if (turnStatus === "aborted") break;
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
    expect(Date.now() - startedAt).toBeLessThan(1500);
    expect(turnStatus).toBe("aborted");

    const unknown = await fetch(`${h.base}/v1/turns/missing-turn/cancel`, { method: "POST" });
    expect(unknown.status).toBe(404);
    const wrongMethod = await fetch(`${h.base}/v1/turns/${turnId}/cancel`);
    expect(wrongMethod.status).toBe(405);
    expect(wrongMethod.headers.get("allow")).toBe("POST");
  });

  test("a provider failure is HTTP 200 with turn.failed and a failed history state", async () => {
    const h = await harness([
      { error: new ProviderError("provider_unavailable", "The provider is unavailable (HTTP 503).") },
    ]);
    const response = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text: "hi" });
    expect(response.status).toBe(200);
    const events = parseSse(await readStream(response));
    expect(events.map((e) => e.event)).toEqual(["turn.started", "turn.failed"]);
    expect(events[1]?.data).toMatchObject({
      type: "turn.failed",
      error: { code: "provider_unavailable", message: "The provider is unavailable (HTTP 503)." },
    });

    const history = await (await fetch(`${h.base}/v1/chats/${h.chat.id}/messages`)).json() as {
      messages: { turn?: { status: string; error: { code: string; message: string } | null } }[];
    };
    expect(history.messages[0]?.turn).toMatchObject({
      status: "failed",
      error: { code: "provider_unavailable", message: "The provider is unavailable (HTTP 503)." },
    });
  });

  test("pings keep the stream alive while the provider is slow", async () => {
    let openGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      openGate = resolve;
    });
    const h = await harness([{ gate, events: sendMessageCall("slow") }], { pingIntervalMs: 20 });

    const response = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text: "hi" });
    const reader = response.body?.getReader();
    const decoder = new TextDecoder();
    let received = "";
    const deadline = Date.now() + 500;
    while (!received.includes(": ping") && Date.now() < deadline) {
      const chunk = await reader?.read();
      if (chunk?.done) break;
      if (chunk?.value) received += decoder.decode(chunk.value, { stream: true });
    }
    expect(received).toContain(": ping");
    openGate();
    while (true) {
      const chunk = await reader?.read();
      if (chunk?.done) break;
      if (chunk?.value) received += decoder.decode(chunk.value, { stream: true });
    }
    expect(parseSse(received).map((e) => e.event)).toContain("turn.completed");
  });

  test("shutdown aborts an open stream and refuses new turns", async () => {
    let openGate: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      openGate = resolve;
    });
    const h = await harness([{ gate, ignoreSignal: true, events: sendMessageCall("late") }]);

    const response = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text: "hi" });
    expect(response.status).toBe(200);
    const bodyPromise = readStream(response);

    await h.app.shutdown();
    const events = parseSse(await bodyPromise);
    expect(events[events.length - 1]?.event).toBe("turn.failed");
    expect(events[events.length - 1]?.data).toMatchObject({ error: { code: "aborted" } });
    openGate();

    const refused = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text: "again" });
    expect(refused.status).toBe(503);
    expect(await refused.json()).toMatchObject({ error: "shutting_down" });
  });

  test("a nudge round happens over HTTP when the model first sends nothing", async () => {
    const h = await harness([{ events: textThenFinish("thinking") }, { events: sendMessageCall("hello") }]);
    const response = await postJson(h.base, `/v1/chats/${h.chat.id}/messages`, { text: "hi" });
    const events = parseSse(await readStream(response));
    expect(events[events.length - 1]?.event).toBe("turn.completed");
    expect(h.driver.requests).toHaveLength(2);
  });
});
