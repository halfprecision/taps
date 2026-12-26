import { describe, expect, test } from "bun:test";
import { openDatabase } from "../src/db/database.ts";
import { insertBot } from "../src/store/bots.ts";
import { insertMemoryNode } from "../src/store/memory.ts";
import { MEMORY_PROMPT_BUDGET, memoryPrompt } from "../src/turns/memory-prompt.ts";
import { systemPrompt } from "../src/turns/send-message.ts";

function setup() {
  const db = openDatabase(":memory:");
  const bot = insertBot(db, {
    name: "Promptbot",
    instructions: "Be precise.",
    provider: "mock",
    model: "m",
  });
  const other = insertBot(db, { name: "Other", instructions: "", provider: "mock", model: "m" });
  return { db, bot, other };
}

function section(prompt: string, heading: string, next?: string): string {
  const start = prompt.indexOf(heading);
  expect(start).toBeGreaterThanOrEqual(0);
  const end = next === undefined ? prompt.length : prompt.indexOf(next, start);
  expect(end).toBeGreaterThan(start);
  return prompt.slice(start, end).trimEnd();
}

describe("memoryPrompt", () => {
  test("with no relevant nodes the note stands alone and fits the note limit", () => {
    const { db, bot } = setup();
    insertMemoryNode(db, { botId: bot.id, path: "notes", title: "Scratch", body: "a note" });
    insertMemoryNode(db, { botId: bot.id, path: "archive/old", title: "Old", body: "done" });
    insertMemoryNode(db, { botId: bot.id, path: "world/paris", title: "Paris", body: "A city" });
    const prompt = memoryPrompt(db, bot.id);
    expect(prompt.length).toBeLessThanOrEqual(500);
    expect(prompt).toContain("recall_memory");
    expect(prompt).toContain("update_memory");
    expect(prompt).not.toContain("below");
    expect(prompt).not.toContain("Rules to follow");
    expect(prompt).not.toContain("About the user");
    expect(prompt).not.toContain("Active workstreams");
    db.close();
  });

  test("each part appears only when it has nodes, with own and shared nodes but not another bot's", () => {
    const { db, bot, other } = setup();
    const rule = insertMemoryNode(db, {
      botId: bot.id,
      path: "rules",
      title: "Rule one",
      body: "Always be kind.",
    });
    let prompt = memoryPrompt(db, bot.id);
    expect(prompt).toContain("Rules to follow (rules):");
    expect(prompt).toContain(`- [${rule.id}] Rule one: Always be kind.`);
    expect(prompt).not.toContain("About the user (profile):");
    expect(prompt).not.toContain("Active workstreams (workstreams):");

    const sharedRule = insertMemoryNode(db, {
      botId: null,
      path: "rules/safety",
      title: "Shared rule",
      body: "Own up to mistakes.",
    });
    insertMemoryNode(db, {
      botId: other.id,
      path: "rules",
      title: "Otherbot secret",
      body: "otherbotsecretbody",
    });
    const profile = insertMemoryNode(db, {
      botId: bot.id,
      path: "profile/contact",
      title: "Contact",
      body: "Likes email.",
    });
    const workstream = insertMemoryNode(db, {
      botId: bot.id,
      path: "workstreams/launch",
      title: "Launch plan",
      body: "workstreambodysecret",
    });
    insertMemoryNode(db, { botId: bot.id, path: "archive/old", title: "Archived", body: "archivedsecret" });

    prompt = memoryPrompt(db, bot.id);
    const noteEnd = prompt.indexOf("\n\n");
    expect(noteEnd).toBeGreaterThan(0);
    expect(noteEnd).toBeLessThanOrEqual(500);
    for (const heading of [
      "Rules to follow (rules):",
      "About the user (profile):",
      "Active workstreams (workstreams):",
    ]) {
      expect(prompt).toContain(heading);
    }
    expect(prompt).toContain(`- [${sharedRule.id}] Shared rule: Own up to mistakes.`);
    expect(prompt).toContain(`- [${profile.id}] Contact: Likes email.`);
    expect(prompt).toContain(`- [${workstream.id}] workstreams/launch: Launch plan`);
    expect(prompt).not.toContain("Otherbot secret");
    expect(prompt).not.toContain("otherbotsecretbody");
    expect(prompt).not.toContain("workstreambodysecret");
    expect(prompt).not.toContain("archivedsecret");
    expect(prompt).not.toContain("Archived");
    expect(prompt).toContain("The lists below may be incomplete.");
    expect(prompt.length).toBeLessThanOrEqual(MEMORY_PROMPT_BUDGET);
    db.close();
  });

  test("sections are newest update first", () => {
    const { db, bot } = setup();
    const older = insertMemoryNode(db, { botId: bot.id, path: "rules", title: "Older", body: "old" });
    const newer = insertMemoryNode(db, { botId: bot.id, path: "rules", title: "Newer", body: "new" });
    db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-01T00:00:00.000Z", older.id]);
    db.run("UPDATE memory_nodes SET updated_at = ? WHERE id = ?", ["2024-01-02T00:00:00.000Z", newer.id]);
    const prompt = memoryPrompt(db, bot.id);
    expect(prompt.indexOf(`[${newer.id}]`)).toBeLessThan(prompt.indexOf(`[${older.id}]`));
    db.close();
  });

  test("titles collapse whitespace, bodies keep lines indented and long bodies are cut safely", () => {
    const { db, bot } = setup();
    const multiline = insertMemoryNode(db, {
      botId: bot.id,
      path: "rules",
      title: "  Multi \n\t title  ",
      body: "first line\nsecond line\r\n- [fake] heading\n\nlast",
    });
    const exact = insertMemoryNode(db, {
      botId: bot.id,
      path: "rules",
      title: "Exact",
      body: "x".repeat(1000),
    });
    const emojiBody = `${"a".repeat(999)}😀${"b".repeat(50)}`;
    const emoji = insertMemoryNode(db, {
      botId: bot.id,
      path: "profile",
      title: "Emoji",
      body: emojiBody,
    });

    const prompt = memoryPrompt(db, bot.id);
    expect(prompt.isWellFormed()).toBe(true);
    expect(prompt).toContain(
      `- [${multiline.id}] Multi title: first line\n  second line\n  - [fake] heading\n  \n  last`,
    );
    expect(prompt.split("\n").some((line) => line === "- [fake] heading")).toBe(false);
    expect(prompt).toContain(`- [${exact.id}] Exact: ${"x".repeat(1000)}`);
    expect(prompt).not.toContain(`${"x".repeat(1000)} … [cut`);
    const emojiLine = prompt.split("\n").find((line) => line.startsWith(`- [${emoji.id}] Emoji:`));
    expect(emojiLine).toBeDefined();
    expect(emojiLine?.endsWith(" … [cut, recall it to read the rest]")).toBe(true);
    expect(emojiLine).not.toContain("😀");
    expect(emojiLine).toContain(`${"a".repeat(999)} …`);
    db.close();
  });

  test("hundreds of maximum-size nodes stay within the budget, all parts appear and counts are right", () => {
    const { db, bot } = setup();
    const totalPerPart = 120;
    for (let i = 0; i < totalPerPart; i++) {
      insertMemoryNode(db, {
        botId: bot.id,
        path: "rules",
        title: `Rule ${i} ${"r".repeat(180)}`,
        body: `rule${i} ${"x".repeat(3980)}`,
      });
      insertMemoryNode(db, {
        botId: bot.id,
        path: "profile",
        title: `Profile ${i} ${"p".repeat(180)}`,
        body: `profile${i} ${"y".repeat(3975)}`,
      });
      insertMemoryNode(db, {
        botId: bot.id,
        path: "workstreams/w",
        title: `Work ${i} ${"w".repeat(180)}`,
        body: `work${i} ${"z".repeat(3980)}`,
      });
    }
    const prompt = memoryPrompt(db, bot.id);
    expect(prompt.length).toBeLessThanOrEqual(MEMORY_PROMPT_BUDGET);
    expect(prompt.length).toBeLessThanOrEqual(8000);
    const rulesHeading = "Rules to follow (rules):";
    const profileHeading = "About the user (profile):";
    const workHeading = "Active workstreams (workstreams):";
    expect(prompt.indexOf(rulesHeading)).toBeGreaterThanOrEqual(0);
    expect(prompt.indexOf(profileHeading)).toBeGreaterThan(prompt.indexOf(rulesHeading));
    expect(prompt.indexOf(workHeading)).toBeGreaterThan(prompt.indexOf(profileHeading));

    const rules = section(prompt, rulesHeading, profileHeading);
    const profile = section(prompt, profileHeading, workHeading);
    const work = section(prompt, workHeading);
    expect(rules.length).toBeLessThanOrEqual(3000);
    expect(profile.length).toBeLessThanOrEqual(3000);
    expect(work.length).toBeLessThanOrEqual(1500);
    for (const [text, base] of [
      [rules, "rules"],
      [profile, "profile"],
      [work, "workstreams"],
    ] as const) {
      const entries = text.split("\n").filter((line) => line.startsWith("- [")).length;
      const cutoff = text.match(
        new RegExp(`\\((\\d+) more not shown; use recall_memory with path "${base}" or "${base}/"\\)`),
      );
      expect(cutoff).not.toBeNull();
      expect(entries).toBeLessThanOrEqual(100);
      expect(entries + Number(cutoff?.[1] ?? "0")).toBe(totalPerPart);
      expect(Number(cutoff?.[1] ?? "0")).toBeGreaterThan(0);
    }
    db.close();
  });

  test("bot instructions and the send_message rule still come before the memory section", () => {
    const { db, bot } = setup();
    insertMemoryNode(db, { botId: bot.id, path: "rules", title: "Rule", body: "Keep it short." });
    const combined = `${systemPrompt(bot)}\n\n${memoryPrompt(db, bot.id)}`;
    expect(combined.startsWith(systemPrompt(bot))).toBe(true);
    expect(combined.startsWith("Be precise.")).toBe(true);
    expect(combined.indexOf("send_message")).toBeLessThan(combined.indexOf("Long-term memory"));
    expect(systemPrompt(bot)).toContain("send_message");
    db.close();
  });
});
