import { afterEach, describe, expect, test } from "bun:test";
import type { Server } from "bun";
import type { Database } from "bun:sqlite";
import { createHash } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { openDatabase } from "../src/db/database.ts";
import type { Attachment } from "../src/domain/attachments.ts";
import type { Bot, Chat } from "../src/domain/types.ts";
import { buildPrompt } from "../src/providers/cli/protocol.ts";
import { ChatCompletionsDriver } from "../src/providers/chat-completions.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";
import { ProviderError, type ProviderRequest } from "../src/providers/types.ts";
import { AttachmentFiles } from "../src/store/attachment-files.ts";
import * as attachmentsStore from "../src/store/attachments.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { insertMessage } from "../src/store/messages.ts";
import { insertTurn } from "../src/store/turns.ts";
import {
  MAX_IMAGE_TOTAL_BYTES,
  MAX_TEXT_PREVIEW_BYTES,
} from "../src/turns/attachments.ts";
import type { TurnEvent } from "../src/turns/events.ts";
import { TurnRunner } from "../src/turns/runner.ts";
import { MockDriver, sendMessageCall, type MockCall } from "./support/mock-driver.ts";

interface TurnHarness {
  readonly db: Database;
  readonly dir: string;
  readonly files: AttachmentFiles;
  readonly driver: MockDriver;
  readonly runner: TurnRunner;
  readonly bot: Bot;
  readonly chat: Chat;
}

const harnesses: TurnHarness[] = [];
const extraDirs: string[] = [];

afterEach(() => {
  while (harnesses.length > 0) {
    const h = harnesses.pop();
    if (h === undefined) break;
    h.db.close();
    rmSync(h.dir, { recursive: true, force: true });
  }
  while (extraDirs.length > 0) {
    const dir = extraDirs.pop();
    if (dir !== undefined) rmSync(dir, { recursive: true, force: true });
  }
});

function makeHarness(
  calls: readonly MockCall[],
  options: { maxSteps?: number; withAttachments?: boolean } = {},
): TurnHarness {
  const dir = mkdtempSync(join(tmpdir(), "taps-attachments-turn-"));
  const db = openDatabase(":memory:");
  const files = new AttachmentFiles(join(dir, "attachments"), 32 * 1024 * 1024);
  const driver = new MockDriver(calls);
  const runner = new TurnRunner({
    db,
    providers: new ProviderRegistry([driver]),
    maxSteps: options.maxSteps,
    attachments: options.withAttachments === false ? undefined : files,
  });
  const bot = insertBot(db, { name: "Testbot", instructions: "Be brief.", provider: "mock", model: "test-model" });
  const chat = insertChat(db, { botId: bot.id, title: "chat" });
  const h: TurnHarness = { db, dir, files, driver, runner, bot, chat };
  harnesses.push(h);
  return h;
}

const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 2, 4, 6, 8]);
const PDF = new TextEncoder().encode("%PDF-1.7\nbody");

function addAttachment(
  h: TurnHarness,
  bytes: Uint8Array,
  options: { filename: string; mimeType: string; chatId?: string | null },
): Attachment {
  const storagePath = h.files.write(bytes);
  return attachmentsStore.insertAttachment(h.db, {
    chatId: options.chatId ?? null,
    messageId: null,
    filename: options.filename,
    mimeType: options.mimeType,
    sizeBytes: bytes.length,
    sha256: createHash("sha256").update(bytes).digest("hex"),
    storagePath,
  });
}

function runTurn(
  h: TurnHarness,
  args: { text: string; attachmentIds?: readonly string[]; chat?: Chat; bot?: Bot },
): Promise<{ events: TurnEvent[]; status: "completed" | "failed" }> {
  return new Promise((resolve) => {
    const events: TurnEvent[] = [];
    let settled = false;
    const finish = (status: "completed" | "failed"): void => {
      if (settled) return;
      settled = true;
      resolve({ events, status });
    };
    h.runner.start({
      chat: args.chat ?? h.chat,
      bot: args.bot ?? h.bot,
      text: args.text,
      ...(args.attachmentIds === undefined ? {} : { attachmentIds: args.attachmentIds }),
      signal: new AbortController().signal,
      emit: (event) => {
        events.push(event);
        if (event.type === "turn.completed") finish("completed");
        if (event.type === "turn.failed") finish("failed");
      },
    });
  });
}

function lastUser(request: ProviderRequest | undefined): Extract<ProviderRequest["messages"][number], { role: "user" }> {
  const message = request?.messages.filter((entry) => entry.role === "user").at(-1);
  if (message === undefined || message.role !== "user") throw new Error("expected a user message");
  return message;
}

function userMessages(request: ProviderRequest | undefined): Array<Extract<ProviderRequest["messages"][number], { role: "user" }>> {
  return (request?.messages ?? []).filter((entry) => entry.role === "user");
}

function sseStream(events: readonly string[]): Response {
  const encoder = new TextEncoder();
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      for (const event of events) controller.enqueue(encoder.encode(event));
      controller.close();
    },
  });
  return new Response(stream, { headers: { "Content-Type": "text/event-stream" } });
}

describe("turn attachments", () => {
  test("chat-completions request body has text parts, a file preview and an image data URI", async () => {
    const captured: Array<Record<string, unknown>> = [];
    const providerServer: Server<undefined> = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      async fetch(request) {
        captured.push((await request.json()) as Record<string, unknown>);
        return sseStream([
          `data: ${JSON.stringify({
            choices: [
              {
                delta: {
                  tool_calls: [
                    {
                      index: 0,
                      id: "c1",
                      type: "function",
                      function: { name: "send_message", arguments: JSON.stringify({ text: "ok" }) },
                    },
                  ],
                },
              },
            ],
          })}\n\n`,
          `data: ${JSON.stringify({ choices: [{ delta: {}, finish_reason: "tool_calls" }] })}\n\n`,
          "data: [DONE]\n\n",
        ]);
      },
    });
    const dir = mkdtempSync(join(tmpdir(), "taps-attachments-turn-"));
    extraDirs.push(dir);
    const db = openDatabase(":memory:");
    try {
      const files = new AttachmentFiles(join(dir, "attachments"), 1024 * 1024);
      const driver = new ChatCompletionsDriver({ baseUrl: `http://127.0.0.1:${providerServer.port}/v1` });
      const runner = new TurnRunner({ db, providers: new ProviderRegistry([driver]), attachments: files });
      const bot = insertBot(db, { name: "Testbot", instructions: "", provider: "chat-completions", model: "test-model" });
      const chat = insertChat(db, { botId: bot.id, title: "chat" });
      const h: TurnHarness = { db, dir, files, driver: new MockDriver([]), runner, bot, chat };
      const textBytes = new TextEncoder().encode("hello world");
      const file = addAttachment(h, textBytes, { filename: "notes.txt", mimeType: "text/plain" });
      const image = addAttachment(h, PNG, { filename: "cat.png", mimeType: "image/png" });

      const first = await runTurn(h, { text: "look", attachmentIds: [file.id, image.id] });
      expect(first.status).toBe("completed");
      const second = await runTurn(h, { text: "just text" });
      expect(second.status).toBe("completed");

      expect(captured).toHaveLength(2);
      const firstMessages = (captured[0]?.["messages"] ?? []) as Array<{ role: string; content: unknown }>;
      const firstUser = firstMessages.filter((message) => message.role === "user").at(-1);
      expect(firstUser?.content).toEqual([
        { type: "text", text: "look" },
        {
          type: "text",
          text: '[File "notes.txt" (text/plain, 11 bytes)]\nhello world\n[End of file "notes.txt"]',
        },
        {
          type: "image_url",
          image_url: { url: `data:image/png;base64,${Buffer.from(PNG).toString("base64")}` },
        },
      ]);
      expect(JSON.stringify(captured[0])).not.toContain("storagePath");

      const secondMessages = (captured[1]?.["messages"] ?? []) as Array<{ role: string; content: unknown }>;
      const secondUsers = secondMessages.filter((message) => message.role === "user");
      expect(secondUsers.at(-1)).toEqual({ role: "user", content: "just text" });
    } finally {
      db.close();
      await providerServer.stop(true);
    }
  });

  test("text previews keep text unchanged, strip BOM and controls, and cut at a UTF-8 boundary", async () => {
    const h = makeHarness([{ events: sendMessageCall("ok") }]);
    const plain = new TextEncoder().encode("hello world");
    const file = addAttachment(h, plain, { filename: "notes.txt", mimeType: "text/plain" });
    const controlled = new TextEncoder().encode("\uFEFFa\u0001b\tc\rd\ne");
    const second = addAttachment(h, controlled, { filename: "clean.txt", mimeType: "text/plain" });

    const first = await runTurn(h, { text: "see", attachmentIds: [file.id, second.id] });
    expect(first.status).toBe("completed");
    const preview = '[File "notes.txt" (text/plain, 11 bytes)]\nhello world\n[End of file "notes.txt"]';
    const cleanPreview = `[File "clean.txt" (text/plain, ${controlled.length} bytes)]\nab\tc\rd\ne\n[End of file "clean.txt"]`;
    const user = lastUser(h.driver.requests[0]);
    expect(user.text).toBe(`see\n\n${preview}\n\n${cleanPreview}`);
    expect(user.parts).toEqual([
      { type: "text", text: "see" },
      { type: "text", text: preview },
      { type: "text", text: cleanPreview },
    ]);

    // The last byte of the preview is the first byte of a two-byte character.
    const aCount = MAX_TEXT_PREVIEW_BYTES - 1;
    const cutBytes = new TextEncoder().encode(`${"a".repeat(aCount)}é${"b".repeat(30)}`);
    expect(cutBytes.length).toBeGreaterThan(MAX_TEXT_PREVIEW_BYTES);
    const h2 = makeHarness([{ events: sendMessageCall("ok") }]);
    const cut = addAttachment(h2, cutBytes, { filename: "cut.txt", mimeType: "text/plain" });
    const secondTurn = await runTurn(h2, { text: "cut", attachmentIds: [cut.id] });
    expect(secondTurn.status).toBe("completed");
    const cutUser = lastUser(h2.driver.requests[0]);
    const expectedHeader = `[File "cut.txt" (text/plain, ${cutBytes.length} bytes)]`;
    const expectedFooter = '[End of the preview of "cut.txt"; the rest is not included]';
    expect(cutUser.text).toContain(expectedHeader);
    expect(cutUser.text).toContain(expectedFooter);
    expect(cutUser.text).not.toContain("\uFFFD");
    expect(cutUser.text).toBe(
      `cut\n\n${expectedHeader}\n${"a".repeat(aCount)}\n${expectedFooter}`,
    );
  });

  test("PDF gets a note and missing files or rows give missing notes without failing the turn", async () => {
    const h = makeHarness([{ events: sendMessageCall("ok") }]);
    const pdf = addAttachment(h, PDF, { filename: "doc.pdf", mimeType: "application/pdf" });
    const first = await runTurn(h, { text: "read", attachmentIds: [pdf.id] });
    expect(first.status).toBe("completed");
    const pdfNote = `[File "doc.pdf" (application/pdf, ${PDF.length} bytes); its content is not included]`;
    const firstUser = lastUser(h.driver.requests[0]);
    expect(firstUser.text).toBe(`read\n\n${pdfNote}`);
    expect(firstUser.parts).toEqual([
      { type: "text", text: "read" },
      { type: "text", text: pdfNote },
    ]);

    // Row gone: the old message's block becomes a missing note in later history.
    attachmentsStore.deleteAttachment(h.db, pdf.id);
    const second = await runTurn(h, { text: "again" });
    expect(second.status).toBe("completed");
    const historyUsers = userMessages(h.driver.requests[1]);
    expect(historyUsers[0]?.text).toContain('[File "doc.pdf" is no longer available]');
    expect(historyUsers[0]?.parts).toEqual([
      { type: "text", text: "read" },
      { type: "text", text: '[File "doc.pdf" is no longer available]' },
    ]);

    // File missing on disk: same missing note and the turn completes.
    const file = addAttachment(h, PDF, { filename: "gone.pdf", mimeType: "application/pdf" });
    h.files.remove(file.storagePath);
    const third = await runTurn(h, { text: "gone", attachmentIds: [file.id] });
    expect(third.status).toBe("completed");
    const goneUser = lastUser(h.driver.requests[2]);
    expect(goneUser.text).toBe('gone\n\n[File "gone.pdf" is no longer available]');
    expect(goneUser.parts).toEqual([
      { type: "text", text: "gone" },
      { type: "text", text: '[File "gone.pdf" is no longer available]' },
    ]);
  });

  test("image budget spends newest first and always includes the newest image", async () => {
    const h = makeHarness([{ events: sendMessageCall("ok") }]);
    const oldSize = 11 * 1024 * 1024;
    const newSize = MAX_IMAGE_TOTAL_BYTES + 1;
    const oldBytes = new Uint8Array(oldSize);
    oldBytes.set(PNG.subarray(0, 8));
    const newBytes = new Uint8Array(newSize);
    newBytes.set(PNG.subarray(0, 8));
    const oldImage = addAttachment(h, oldBytes, { filename: "old.png", mimeType: "image/png" });
    const newImage = addAttachment(h, newBytes, { filename: "new.png", mimeType: "image/png" });

    const first = await runTurn(h, { text: "old", attachmentIds: [oldImage.id] });
    expect(first.status).toBe("completed");
    const second = await runTurn(h, { text: "new", attachmentIds: [newImage.id] });
    expect(second.status).toBe("completed");

    const users = userMessages(h.driver.requests[1]);
    expect(users).toHaveLength(2);
    const oldRender = users[0];
    expect(oldRender?.text).toContain(
      `[Image "old.png" (image/png, ${oldSize} bytes); the picture itself is not included]`,
    );
    expect(oldRender?.parts?.some((part) => part.type === "image")).toBe(false);
    const newRender = users[1];
    expect(newRender?.text).toContain(
      `[Image "new.png" (image/png, ${newSize} bytes); the picture itself is not included]`,
    );
    const imagePart = newRender?.parts?.find((part) => part.type === "image");
    expect(imagePart?.type).toBe("image");
    if (imagePart?.type === "image") {
      expect(imagePart.mimeType).toBe("image/png");
      expect(imagePart.data.length).toBeGreaterThan(0);
      const prefix = Buffer.from(newBytes.subarray(0, 8)).toString("base64").slice(0, 8);
      expect(imagePart.data.startsWith(prefix)).toBe(true);
    }
  });

  test("later turns replay the image, and user messages without attachments have no parts key", async () => {
    const h = makeHarness([{ events: sendMessageCall("ok") }]);
    const image = addAttachment(h, PNG, { filename: "cat.png", mimeType: "image/png" });
    const first = await runTurn(h, { text: "picture", attachmentIds: [image.id] });
    expect(first.status).toBe("completed");
    const second = await runTurn(h, { text: "later" });
    expect(second.status).toBe("completed");

    const request = h.driver.requests[1];
    const users = userMessages(request);
    expect(users).toHaveLength(2);
    expect(users[0]?.parts?.some((part) => part.type === "image")).toBe(true);
    const later = users[1];
    expect(later).toEqual({ role: "user", text: "later" });
    expect("parts" in (later ?? {})).toBe(false);
  });

  test("the CLI prompt contains previews and image notes and no base64", async () => {
    const h = makeHarness([{ events: sendMessageCall("ok") }]);
    const textBytes = new TextEncoder().encode("line one\nline two");
    const file = addAttachment(h, textBytes, { filename: "notes.txt", mimeType: "text/plain" });
    const image = addAttachment(h, PNG, { filename: "cat.png", mimeType: "image/png" });
    const result = await runTurn(h, { text: "see", attachmentIds: [file.id, image.id] });
    expect(result.status).toBe("completed");
    const prompt = buildPrompt(h.driver.requests[0] as ProviderRequest);
    expect(prompt).toContain('[File \\"notes.txt\\" (text/plain, 17 bytes)]\\nline one\\nline two\\n[End of file \\"notes.txt\\"]');
    expect(prompt).toContain(`[Image \\"cat.png\\" (image/png, ${PNG.length} bytes); the picture itself is not included]`);
    expect(prompt).not.toContain(Buffer.from(PNG).toString("base64"));
    expect(prompt).not.toContain("data:image");
  });

  test("history without an attachment store treats image and file blocks as missing", async () => {
    const h = makeHarness([{ events: sendMessageCall("ok") }], { withAttachments: false });
    const turn = insertTurn(h.db, { chatId: h.chat.id, provider: "mock", model: "test-model" });
    insertMessage(h.db, {
      chatId: h.chat.id,
      turnId: turn.id,
      role: "user",
      visibility: "visible",
      status: "complete",
      blocks: [
        { type: "text", text: "old" },
        { type: "image", attachmentId: "a1", mimeType: "image/png", filename: "cat.png", sizeBytes: 10 },
        { type: "file", attachmentId: "a2", mimeType: "application/pdf", filename: "doc.pdf", sizeBytes: 20 },
      ],
    });
    h.db.run("UPDATE turns SET status = 'completed', finished_at = ? WHERE id = ?", [
      new Date().toISOString(),
      turn.id,
    ]);
    const result = await runTurn(h, { text: "next" });
    expect(result.status).toBe("completed");
    const users = userMessages(h.driver.requests[0]);
    expect(users[0]?.text).toBe(
      'old\n\n[Image "cat.png" is no longer available]\n\n[File "doc.pdf" is no longer available]',
    );
    expect(users[0]?.parts).toEqual([
      { type: "text", text: "old" },
      { type: "text", text: '[Image "cat.png" is no longer available]' },
      { type: "text", text: '[File "doc.pdf" is no longer available]' },
    ]);
  });
});

describe("fallback for providers that reject images", () => {
  const rejected = new ProviderError("provider_rejected", "The provider rejected the request (HTTP 400).");

  test("repeats once with plain text and does not count the repeat as a step", async () => {
    const h = makeHarness([{ error: rejected }, { events: sendMessageCall("recovered") }], { maxSteps: 1 });
    const image = addAttachment(h, PNG, { filename: "cat.png", mimeType: "image/png" });
    const result = await runTurn(h, { text: "see", attachmentIds: [image.id] });
    expect(result.status).toBe("completed");
    expect(h.driver.requests).toHaveLength(2);
    const firstUser = lastUser(h.driver.requests[0]);
    expect(firstUser.parts?.some((part) => part.type === "image")).toBe(true);
    const secondRequest = h.driver.requests[1];
    for (const message of userMessages(secondRequest)) {
      expect("parts" in message).toBe(false);
    }
    const plainUser = lastUser(secondRequest);
    expect(plainUser.text).toContain('[Image "cat.png"');
    expect(plainUser.text).toContain("the picture itself is not included");
  });

  test("rejected twice fails after exactly two calls", async () => {
    const h = makeHarness([{ error: rejected }]);
    const image = addAttachment(h, PNG, { filename: "cat.png", mimeType: "image/png" });
    const result = await runTurn(h, { text: "see", attachmentIds: [image.id] });
    expect(result.status).toBe("failed");
    expect(h.driver.requests).toHaveLength(2);
    expect(result.events.at(-1)).toMatchObject({ type: "turn.failed", error: { code: "provider_rejected" } });
  });

  test("a text-only turn is never repeated", async () => {
    const h = makeHarness([{ error: rejected }]);
    const result = await runTurn(h, { text: "plain" });
    expect(result.status).toBe("failed");
    expect(h.driver.requests).toHaveLength(1);
    expect(result.events.at(-1)).toMatchObject({ type: "turn.failed", error: { code: "provider_rejected" } });
  });

  test("provider_auth is not retried even with images", async () => {
    const h = makeHarness([
      { error: new ProviderError("provider_auth", "The provider rejected the credentials (HTTP 401).") },
    ]);
    const image = addAttachment(h, PNG, { filename: "cat.png", mimeType: "image/png" });
    const result = await runTurn(h, { text: "see", attachmentIds: [image.id] });
    expect(result.status).toBe("failed");
    expect(h.driver.requests).toHaveLength(1);
    expect(result.events.at(-1)).toMatchObject({ type: "turn.failed", error: { code: "provider_auth" } });
  });
});
