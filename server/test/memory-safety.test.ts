import { describe, expect, test } from "bun:test";
import {
  containsPaymentCard,
  containsSecret,
  factFingerprint,
  foldQuote,
  isPaymentCardNumber,
  normalizeFactKey,
  quoteAppearsInMessage,
  redactSecrets,
  sameFact,
} from "../src/domain/memory-safety.ts";

describe("payment cards and secrets", () => {
  test("detects Luhn-valid cards with spaces, dashes and line breaks", () => {
    const visa = "4111111111111111";
    const mastercard = "5555555555554444";
    const amex = "378282246310005";
    const discover = "6011111111111117";
    const jcb = "3530111333300000";
    expect(isPaymentCardNumber(visa)).toBe(true);
    expect(isPaymentCardNumber(mastercard)).toBe(true);
    expect(isPaymentCardNumber(amex)).toBe(true);
    expect(isPaymentCardNumber(discover)).toBe(true);
    expect(isPaymentCardNumber(jcb)).toBe(true);
    expect(containsPaymentCard("card 4111 1111 1111 1111 please")).toBe(true);
    expect(containsPaymentCard("card 4111-1111-1111-1111 please")).toBe(true);
    expect(containsPaymentCard("4111\n1111 1111 1111")).toBe(true);
    expect(containsSecret("card 5555 5555 5555 4444")).toBe(true);
    expect(containsSecret("order 4111-1111-1111-1111")).toBe(true);
    expect(containsPaymentCard("4111111111111112")).toBe(false);
    expect(containsSecret("not a card 4111111111111112")).toBe(false);
    expect(containsPaymentCard("1234567890123")).toBe(false);
  });

  test("blocks token shapes, auth headers, credential URLs and private keys", () => {
    const pemHeader = ["-----BEGIN ", "RSA ", "PRIVATE KEY-----"].join("");
    const pemGeneric = ["-----BEGIN ", "PRIVATE KEY-----"].join("");
    const secrets = [
      ["sk", "abcdefghijklmnop"].join("-"),
      ["sk", "proj", "abcdefghijklmnop"].join("-"),
      ["ghp", "abcdefghijklmnopqrstuvwx"].join("_"),
      ["github", "pat", "abcdefghijklmnopqrstuvwxyz1234567890"].join("_"),
      ["xoxb", "123456789012", "abcdef"].join("-"),
      `AKIA${"ABCDEFGHIJKLMNOP"}`,
      `AIza${"abcdefghijklmnopqrstuvwxyz1234567890"}`,
      ["glpat", "abcdefghijklmnopqrstuv"].join("-"),
      ["eyJhbGciOiJIUzI1NiJ9", "eyJzdWIiOiIxMjMifQ", "signaturevalue"].join("."),
      `${pemHeader}\nsecret`,
      pemGeneric,
      "Authorization: Bearer abcdefgh12345678",
      `Basic ${Buffer.from("user:pass").toString("base64")}`,
      "https://user:password@example.com/path",
      "password=hunter2",
      "api_key: abc12345",
      "access_token: abcdefgh",
      "client secret is abcdef",
      "secret: abcdefgh",
      "token=abcdefgh",
      "pin: 1234",
      "my cvv is 123",
    ];
    for (const value of secrets) {
      expect(containsSecret(value), value).toBe(true);
    }
    expect(containsSecret("Bearer\nabcdefgh12345678")).toBe(true);
    expect(containsSecret("password =\nhunter2")).toBe(true);
    expect(containsSecret(["-----BEGIN RSA\n ", "PRIVATE KEY-----"].join(""))).toBe(true);
    expect(containsSecret("prefix", null, undefined, ["sk", "abcdefghijklmnop"].join("-"))).toBe(true);
  });

  test("does not flag ordinary sentences", () => {
    for (const text of [
      "The hidden token is lantern.",
      "secret fail body",
      "my password manager",
      "I keep a pin collection.",
      "Basic authentication is simple.",
      `Basic ${Buffer.from("nocolonhere").toString("base64")}`,
      "The river runs through it.",
    ]) {
      expect(containsSecret(text), text).toBe(false);
    }
  });

  test("redacts secrets and cards before sending text out", () => {
    const fakeKey = ["sk", "abcdefghijklmnop"].join("-");
    const text =
      `My password=hunter2 and key ${fakeKey} with card 4111 1111 1111 1111. Keep this sentence. ` +
      `Basic ${Buffer.from("alice:topsecret").toString("base64")}`;
    const redacted = redactSecrets(text);
    expect(redacted).toContain("[redacted]");
    expect(redacted).not.toContain("hunter2");
    expect(redacted).not.toContain(fakeKey);
    expect(redacted).not.toContain("4111");
    expect(redacted).not.toContain("topsecret");
    expect(redacted).toContain("Keep this sentence.");
    expect(containsSecret(redacted)).toBe(false);
    const split = redactSecrets(`key ${fakeKey}\nnext line`);
    expect(containsSecret(split)).toBe(false);
    expect(split).toContain("[redacted]");
  });
});

describe("quote folding", () => {
  test("normalizes accents, curly quotes, whitespace and case", () => {
    expect(foldQuote("  “Café”\n\t‘NAÏVE’  ")).toBe(`"cafe" 'naive'`);
    expect(quoteAppearsInMessage("I love CAFÉ", "well, i love café au lait")).toBe(true);
    expect(quoteAppearsInMessage("“Café”", "She said \"cafe\" today.")).toBe(true);
    expect(quoteAppearsInMessage("", "anything")).toBe(false);
    expect(quoteAppearsInMessage("   ", "anything")).toBe(false);
    expect(quoteAppearsInMessage("not present", "anything")).toBe(false);
  });
});

describe("fact normalization", () => {
  test("normalizes words and fingerprints with sha256", () => {
    const key = normalizeFactKey("Café, the DOG's toy!");
    expect(key).toBe("cafe the dog's toy");
    expect(sameFact("Café the dog's toy!", "cafe the dogs toy")).toBe(false);
    expect(sameFact("Likes tea.", "likes   TEA!")).toBe(true);
    expect(sameFact("...", "!!!")).toBe(false);
    const fingerprint = factFingerprint("Likes tea.");
    expect(fingerprint).toMatch(/^[0-9a-f]{64}$/);
    expect(fingerprint).toBe(factFingerprint("  likes TEA! "));
    expect(factFingerprint("---")).toBe("");
  });
});
