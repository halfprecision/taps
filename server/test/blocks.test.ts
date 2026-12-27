import { describe, expect, test } from "bun:test";
import { BlockError, decodeBlock, encodeBlock, parseBlock, type MessageBlock } from "../src/domain/blocks.ts";
import { openDatabase } from "../src/db/database.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertChat } from "../src/store/chats.ts";
import { getMessage, insertMessage } from "../src/store/messages.ts";
import { insertTurn } from "../src/store/turns.ts";

const BLOCKS: readonly MessageBlock[] = [
  { type: "text", text: "hello" },
  { type: "tool_call", callId: "c1", name: "send_message", arguments: { text: "hi", n: 1, deep: { list: [true, null] } } },
  { type: "tool_result", callId: "c1", name: "send_message", ok: true, output: "sent" },
  { type: "status", state: "working", text: "thinking" },
  { type: "approval", approvalId: "a1", title: "Allow?", state: "pending" },
  { type: "approval", approvalId: "a2", title: "Saved?", state: "approved", answeredAt: "2026-01-01T00:00:00.000Z" },
  { type: "approval", approvalId: "a3", title: "Expired?", state: "denied", outcome: "expired" },
  { type: "approval", approvalId: "a4", title: "Chosen?", state: "approved", answeredAt: "2026-01-01T00:00:00.000Z", choice: "Brightwell" },
];

describe("blocks", () => {
  test("every block type round trips through storage encoding", () => {
    for (const block of BLOCKS) {
      const data = encodeBlock(block);
      expect(JSON.parse(data)).not.toHaveProperty("type");
      expect(decodeBlock(block.type, data)).toEqual(block);
    }
  });

  test("parseBlock rejects wrong shapes", () => {
    expect(() => parseBlock(null)).toThrow(BlockError);
    expect(() => parseBlock({})).toThrow(BlockError);
    expect(() => parseBlock({ type: "bogus" })).toThrow(BlockError);
    expect(() => parseBlock({ type: "text" })).toThrow(BlockError);
    expect(() => parseBlock({ type: "text", text: 42 })).toThrow(BlockError);
    expect(() => parseBlock({ type: "tool_call", callId: "c", name: "n" })).toThrow(BlockError);
    expect(() => parseBlock({ type: "tool_call", callId: "c", name: "n", arguments: [1] })).toThrow(BlockError);
    expect(() => parseBlock({ type: "tool_result", callId: "c", name: "n", ok: "yes", output: "o" })).toThrow(BlockError);
    expect(() => parseBlock({ type: "status", state: "bogus", text: "t" })).toThrow(BlockError);
    expect(() => parseBlock({ type: "approval", approvalId: "a", title: "t", state: "maybe" })).toThrow(BlockError);
    expect(() => parseBlock({ type: "approval", approvalId: "a", title: "t", state: "denied", answeredAt: 1 })).toThrow(BlockError);
    expect(() => parseBlock({ type: "approval", approvalId: "a", title: "t", state: "denied", outcome: "other" })).toThrow(BlockError);
    expect(() => parseBlock({ type: "approval", approvalId: "a", title: "t", state: "denied", choice: 1 })).toThrow(BlockError);
  });

  test("older approval blocks without the optional fields still parse", () => {
    expect(decodeBlock("approval", JSON.stringify({ approvalId: "a", title: "Old", state: "approved" }))).toEqual({
      type: "approval",
      approvalId: "a",
      title: "Old",
      state: "approved",
    });
  });

  test("a corrupted row is detected on read", () => {
    const db = openDatabase(":memory:");
    const bot = insertBot(db, { name: "Bot", instructions: "", provider: "mock", model: "m" });
    const chat = insertChat(db, { botId: bot.id, title: "" });
    const turn = insertTurn(db, { chatId: chat.id, provider: "mock", model: "m" });
    const message = insertMessage(db, {
      chatId: chat.id,
      turnId: turn.id,
      role: "assistant",
      visibility: "visible",
      status: "complete",
      blocks: [{ type: "text", text: "hi" }],
    });
    expect(getMessage(db, message.id)?.blocks).toEqual([{ type: "text", text: "hi" }]);

    // Passes the SQL CHECK (valid JSON object) but not block validation.
    db.run("UPDATE message_blocks SET data = '{\"text\": 42}' WHERE message_id = ?", [message.id]);
    expect(() => getMessage(db, message.id)).toThrow(BlockError);
    db.close();
  });
});

describe("attachment blocks", () => {
  test("image and file blocks round trip through storage encoding", () => {
    const attachmentBlocks: readonly MessageBlock[] = [
      {
        type: "image",
        attachmentId: "a1",
        mimeType: "image/png",
        filename: "cat.png",
        sizeBytes: 12,
      },
      {
        type: "file",
        attachmentId: "a2",
        mimeType: "application/pdf",
        filename: "doc.pdf",
        sizeBytes: 0,
      },
    ];
    for (const block of attachmentBlocks) {
      const data = encodeBlock(block);
      expect(JSON.parse(data)).not.toHaveProperty("type");
      expect(decodeBlock(block.type, data)).toEqual(block);
    }
  });

  test("parseBlock rejects malformed attachment blocks", () => {
    const base = { attachmentId: "a1", mimeType: "image/png", filename: "cat.png", sizeBytes: 1 };
    expect(parseBlock({ type: "image", ...base })).toEqual({ type: "image", ...base });
    expect(parseBlock({ ...base, type: "file", mimeType: "text/plain" })).toEqual({
      type: "file",
      ...base,
      mimeType: "text/plain",
    });
    expect(() => parseBlock({ type: "image", ...base, attachmentId: 1 })).toThrow(BlockError);
    expect(() => parseBlock({ type: "image", ...base, mimeType: 1 })).toThrow(BlockError);
    expect(() => parseBlock({ type: "image", ...base, filename: 1 })).toThrow(BlockError);
    expect(() => parseBlock({ type: "image", ...base, sizeBytes: -1 })).toThrow(BlockError);
    expect(() => parseBlock({ type: "image", ...base, sizeBytes: 1.5 })).toThrow(BlockError);
    expect(() => parseBlock({ type: "image", ...base, sizeBytes: Number.MAX_SAFE_INTEGER + 1 })).toThrow(BlockError);
    expect(() => parseBlock({ type: "image", ...base, mimeType: "text/plain" })).toThrow(BlockError);
    expect(() => parseBlock({ type: "file", ...base, mimeType: "image/png" })).toThrow(BlockError);
  });
});
