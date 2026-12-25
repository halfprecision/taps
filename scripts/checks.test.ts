import { describe, expect, test } from "bun:test";
import { scanMessage } from "./attribution-check.ts";
import { scanText } from "./leak-check.ts";

const vendor = "Clau" + "de";

describe("leak scan", () => {
  const bad: [string, string][] = [
    ["tailnet host", "https://server." + "ts" + ".net/"],
    ["tailscale address", "100." + "100.1.2"],
    ["job folder", "/root/" + "opus-jobs/example"],
    ["private host", "mini" + "pc"],
    ["personal name", "Mar" + "kus"],
    ["home city", "N" + String.fromCodePoint(252) + "rnberg"],
    ["mailbox", "someone@" + "gmail.com"],
  ];

  for (const [label, text] of bad) {
    test(`flags ${label}`, () => {
      expect(scanText("sample.txt", text).length).toBeGreaterThan(0);
    });
  }

  test("allows ordinary text and public addresses", () => {
    expect(scanText("sample.txt", "Taps server listens on 127.0.0.1 and 100." + "12.0.1 is public.")).toEqual([]);
  });
});

describe("attribution scan", () => {
  test("flags an AI co-author trailer", () => {
    expect(scanMessage("commit", "Fix health route\n\nCo-Authored-By: " + vendor + " <noreply@example.com>\n").length).toBe(1);
  });

  test("flags a generation banner", () => {
    expect(scanMessage("body", "Generated with [" + vendor + " Code]\n").length).toBe(1);
  });

  test("flags a bot co-author trailer", () => {
    expect(scanMessage("commit", "Co-authored-by: helper[bot] <1+helper[bot]@users.noreply.github.com>\n").length).toBe(1);
  });

  test("allows a human co-author", () => {
    expect(scanMessage("commit", "Co-authored-by: Jane Doe <jane@example.org>\n")).toEqual([]);
  });
});
