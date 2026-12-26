import { describe, expect, test } from "bun:test";
import {
  DEFAULT_MEMORY_PATH,
  MAX_BODY_LENGTH,
  MAX_PATH_LENGTH,
  MAX_PATH_SEGMENTS,
  MAX_QUERY_LENGTH,
  MAX_TITLE_LENGTH,
  parseMemoryBody,
  parseMemoryPath,
  parseMemoryPathFilter,
  parseMemoryQuery,
  parseMemoryTitle,
} from "../src/domain/memory.ts";

describe("memory constants", () => {
  test("match the documented limits", () => {
    expect(DEFAULT_MEMORY_PATH).toBe("notes");
    expect(MAX_PATH_LENGTH).toBe(200);
    expect(MAX_PATH_SEGMENTS).toBe(8);
    expect(MAX_TITLE_LENGTH).toBe(200);
    expect(MAX_BODY_LENGTH).toBe(4000);
    expect(MAX_QUERY_LENGTH).toBe(500);
  });
});

describe("parseMemoryPath", () => {
  test("accepts valid paths and limits", () => {
    const maxTotal =
      `${"a".repeat(64)}/${"b".repeat(64)}/${"c".repeat(64)}/${"d".repeat(5)}`;
    expect(maxTotal.length).toBe(200);
    const valid = [
      "notes",
      "a",
      "0",
      "a_b-c",
      "a1/b2/c3",
      "a".repeat(64),
      Array(8).fill("a").join("/"),
      maxTotal,
    ];
    for (const path of valid) {
      expect(parseMemoryPath(path)).toEqual({ ok: true, value: path });
    }
  });

  test("refuses every bad shape without repairing it", () => {
    const tooLong = `${"a".repeat(64)}/${"b".repeat(64)}/${"c".repeat(64)}/${"d".repeat(6)}`;
    expect(tooLong.length).toBe(201);
    const invalid: unknown[] = [
      "World",
      "my notes",
      "/notes",
      "notes/",
      "a//b",
      "..",
      ".",
      "a".repeat(65),
      Array(9).fill("a").join("/"),
      tooLong,
      "",
      " notes",
      "notes ",
      "-abc",
      "_abc",
      "a.b",
      "é",
      5,
      null,
    ];
    for (const value of invalid) {
      const parsed = parseMemoryPath(value);
      expect(parsed.ok, String(value)).toBe(false);
      if (!parsed.ok) expect(parsed.reason).toContain("path");
    }
  });
});

describe("parseMemoryPathFilter", () => {
  test("parses exact paths and one trailing slash as below", () => {
    expect(parseMemoryPathFilter("world")).toEqual({ ok: true, value: { kind: "exact", path: "world" } });
    expect(parseMemoryPathFilter("world/")).toEqual({ ok: true, value: { kind: "below", prefix: "world" } });
    expect(parseMemoryPathFilter("world/a")).toEqual({ ok: true, value: { kind: "exact", path: "world/a" } });
    expect(parseMemoryPathFilter("world/a/")).toEqual({ ok: true, value: { kind: "below", prefix: "world/a" } });
  });

  test("applies path rules and refuses extra slashes or bad input", () => {
    for (const value of ["world//", "/", "World/", "", "a/b/c/d/e/f/g/h/i/", "world/a//b/", null, 1]) {
      const parsed = parseMemoryPathFilter(value);
      expect(parsed.ok, String(value)).toBe(false);
      if (!parsed.ok) expect(parsed.reason).toContain("path");
    }
  });
});

describe("memory text parsers", () => {
  test("titles are trimmed, well formed and 1 to 200 characters", () => {
    expect(parseMemoryTitle("  hello  ")).toEqual({ ok: true, value: "hello" });
    expect(parseMemoryTitle("a".repeat(200))).toEqual({ ok: true, value: "a".repeat(200) });
    const lone = parseMemoryTitle(" \uD800 ");
    expect(lone.ok).toBe(true);
    if (lone.ok) {
      expect(lone.value).toBe("\uFFFD");
      expect(lone.value.isWellFormed()).toBe(true);
    }
    for (const value of ["", "   ", "a".repeat(201), 7, null]) {
      const parsed = parseMemoryTitle(value);
      expect(parsed.ok, String(value)).toBe(false);
      if (!parsed.ok) expect(parsed.reason).toContain("title");
    }
  });

  test("bodies are trimmed, well formed and 1 to 4000 characters", () => {
    expect(parseMemoryBody("  body text \n")).toEqual({ ok: true, value: "body text" });
    expect(parseMemoryBody("a".repeat(4000))).toEqual({ ok: true, value: "a".repeat(4000) });
    expect(parseMemoryBody(` ${"a".repeat(4000)} `)).toEqual({ ok: true, value: "a".repeat(4000) });
    for (const value of ["", " \n ", "a".repeat(4001), false, undefined]) {
      const parsed = parseMemoryBody(value);
      expect(parsed.ok, String(value)).toBe(false);
      if (!parsed.ok) expect(parsed.reason).toContain("body");
    }
  });

  test("queries are trimmed and 1 to 500 characters", () => {
    expect(parseMemoryQuery("  find me  ")).toEqual({ ok: true, value: "find me" });
    expect(parseMemoryQuery("a".repeat(500))).toEqual({ ok: true, value: "a".repeat(500) });
    for (const value of ["", "   ", "a".repeat(501), 3, null]) {
      const parsed = parseMemoryQuery(value);
      expect(parsed.ok, String(value)).toBe(false);
      if (!parsed.ok) expect(parsed.reason).toContain("query");
    }
  });
});
