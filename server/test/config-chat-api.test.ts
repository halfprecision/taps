import { describe, expect, test } from "bun:test";
import { ConfigError, DEFAULT_CONFIG, loadConfig } from "../src/config/config.ts";

describe("loadConfig chat api settings", () => {
  test("unset provider settings are left out of the config", () => {
    expect(loadConfig({})).toEqual(DEFAULT_CONFIG);
    expect(loadConfig({ TAPS_CHAT_API_URL: "", TAPS_CHAT_API_KEY: "" })).toEqual(DEFAULT_CONFIG);
    expect("chatApi" in loadConfig({})).toBe(false);
  });

  test("reads a base URL without a key", () => {
    const config = loadConfig({ TAPS_CHAT_API_URL: "https://api.example.com/v1" });
    expect(config.chatApi).toEqual({ baseUrl: "https://api.example.com/v1" });
    expect("apiKey" in (config.chatApi ?? {})).toBe(false);
  });

  test("reads a base URL with a key", () => {
    const config = loadConfig({ TAPS_CHAT_API_URL: "http://127.0.0.1:9000/v1", TAPS_CHAT_API_KEY: "k" });
    expect(config.chatApi).toEqual({ baseUrl: "http://127.0.0.1:9000/v1", apiKey: "k" });
  });

  test("a key without a URL is refused", () => {
    expect(() => loadConfig({ TAPS_CHAT_API_KEY: "secret-key-value" })).toThrow(ConfigError);
    try {
      loadConfig({ TAPS_CHAT_API_KEY: "secret-key-value" });
    } catch (error) {
      expect((error as Error).message).not.toContain("secret-key-value");
    }
  });

  test("invalid URLs are refused without echoing the value", () => {
    const bad: readonly string[] = [
      "not a url",
      "ftp://example.com/x",
      "https://user@example.com/v1",
      "https://user:pass@example.com/v1",
      "https://example.com/v1?q=1",
      "https://example.com/v1#frag",
    ];
    for (const value of bad) {
      expect(() => loadConfig({ TAPS_CHAT_API_URL: value })).toThrow(ConfigError);
      try {
        loadConfig({ TAPS_CHAT_API_URL: value });
      } catch (error) {
        expect((error as Error).message).not.toContain(value);
      }
    }
  });
});
