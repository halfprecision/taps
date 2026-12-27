import { describe, expect, test } from "bun:test";
import { openDatabase } from "../src/db/database.ts";
import { MemoryCleanupService } from "../src/memory/cleanup.ts";
import { insertBot } from "../src/store/bots.ts";
import { listMemoryNodes } from "../src/store/memory.ts";
import {
  insertMemoryNode,
  getMemoryNode,
} from "../src/store/memory.ts";

const NOW = "2026-06-01T12:00:00.000Z";

describe("MemoryCleanupService", () => {
  test("archives expired notes and duplicate active notes, preferring confirmed notes", () => {
    const db = openDatabase(":memory:");
    const bot = insertBot(db, { name: "A", instructions: "", provider: "mock", model: "m" });
    const expired = insertMemoryNode(db, {
      botId: bot.id,
      title: "Old plan",
      body: "Expired plan body.",
      expiresAt: "2026-05-01T00:00:00.000Z",
    });
    const unique = insertMemoryNode(db, { botId: bot.id, title: "Unique", body: "Unique active fact." });
    const confirmed = insertMemoryNode(db, {
      botId: bot.id,
      title: "Tea",
      body: "Likes green tea.",
      confidence: "confirmed",
      origin: "user",
    });
    const inferred = insertMemoryNode(db, {
      botId: bot.id,
      title: "Tea auto",
      body: "likes green TEA!",
      confidence: "inferred",
      origin: "auto",
      sourceQuote: "I like green tea",
      now: "2030-01-01T00:00:00.000Z",
    });
    const sharedConfirmed = insertMemoryNode(db, {
      botId: null,
      title: "Shared coffee",
      body: "Drinks coffee in the morning.",
      confidence: "confirmed",
    });
    const botInferred = insertMemoryNode(db, {
      botId: bot.id,
      title: "Coffee auto",
      body: "drinks coffee in the morning",
      confidence: "inferred",
      origin: "auto",
    });
    const service = new MemoryCleanupService({ db, now: () => NOW });
    const result = service.runOnce(NOW);
    expect(result.expiredArchived).toBe(1);
    expect(result.duplicatesArchived).toBe(2);

    expect(getMemoryNode(db, expired.id)).toMatchObject({
      status: "archived",
      archiveReason: "expired",
      archivedAt: NOW,
    });
    expect(getMemoryNode(db, unique.id)?.status).toBe("active");
    expect(getMemoryNode(db, confirmed.id)?.status).toBe("active");
    expect(getMemoryNode(db, inferred.id)).toMatchObject({
      status: "archived",
      archiveReason: "duplicate",
      supersededBy: confirmed.id,
    });
    expect(getMemoryNode(db, sharedConfirmed.id)?.status).toBe("active");
    expect(getMemoryNode(db, botInferred.id)).toMatchObject({
      status: "archived",
      archiveReason: "duplicate",
      supersededBy: sharedConfirmed.id,
    });
    expect(listMemoryNodes(db, { status: "active", limit: 20 }).map((node) => node.id).sort()).toEqual(
      [confirmed.id, sharedConfirmed.id, unique.id].sort(),
    );
    db.close();
  });

  test("start and stop are safe to call", () => {
    const db = openDatabase(":memory:");
    const service = new MemoryCleanupService({ db, intervalMs: 10 });
    service.start();
    service.start();
    service.stop();
    service.stop();
    db.close();
  });
});
