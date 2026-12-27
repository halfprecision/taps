import { describe, expect, test } from "bun:test";
import { listPresets, presetIdFor } from "../src/providers/presets.ts";

describe("provider presets", () => {
  test("lists the offered presets in order with their fields", () => {
    expect(listPresets()).toEqual([
      {
        id: "anthropic",
        name: "Anthropic",
        kind: "chat-completions",
        baseUrl: "https://api.anthropic.com/v1",
        key: "required",
        keyUrl: "https://platform.claude.com/settings/keys",
      },
      {
        id: "deepseek",
        name: "DeepSeek",
        kind: "chat-completions",
        baseUrl: "https://api.deepseek.com",
        key: "required",
        keyUrl: "https://platform.deepseek.com/api_keys",
      },
      {
        id: "mistral",
        name: "Mistral",
        kind: "chat-completions",
        baseUrl: "https://api.mistral.ai/v1",
        key: "required",
        keyUrl: "https://console.mistral.ai/api-keys",
      },
      {
        id: "openrouter",
        name: "OpenRouter",
        kind: "chat-completions",
        baseUrl: "https://openrouter.ai/api/v1",
        key: "required",
        keyUrl: "https://openrouter.ai/settings/keys",
      },
      {
        id: "xai",
        name: "xAI",
        kind: "chat-completions",
        baseUrl: "https://api.x.ai/v1",
        key: "required",
        keyUrl: "https://console.x.ai",
      },
      {
        id: "gemini",
        name: "Gemini",
        kind: "chat-completions",
        baseUrl: "https://generativelanguage.googleapis.com/v1beta/openai",
        key: "required",
        keyUrl: "https://aistudio.google.com/apikey",
      },
      {
        id: "ollama",
        name: "Ollama",
        kind: "chat-completions",
        baseUrl: "http://127.0.0.1:11434/v1",
        key: "none",
        keyUrl: null,
      },
      {
        id: "openai",
        name: "OpenAI",
        kind: "openai-responses",
        baseUrl: "https://api.openai.com/v1",
        key: "required",
        keyUrl: "https://platform.openai.com/api-keys",
      },
    ]);
  });

  test("matches protocol, host and port exactly and ignores the path", () => {
    expect(presetIdFor("https://api.anthropic.com/v1")).toBe("anthropic");
    expect(presetIdFor("https://api.anthropic.com/other/path")).toBe("anthropic");
    expect(presetIdFor("https://api.deepseek.com")).toBe("deepseek");
    expect(presetIdFor("https://api.deepseek.com/v1/")).toBe("deepseek");
    expect(presetIdFor("https://api.mistral.ai/v1")).toBe("mistral");
    expect(presetIdFor("https://openrouter.ai/api/v1/")).toBe("openrouter");
    expect(presetIdFor("https://api.x.ai/v1")).toBe("xai");
    expect(presetIdFor("https://generativelanguage.googleapis.com/v1beta/openai")).toBe("gemini");
  });

  test("openai is offered and recognised", () => {
    expect(listPresets().find((preset) => preset.id === "openai")).toEqual({
      id: "openai",
      name: "OpenAI",
      kind: "openai-responses",
      baseUrl: "https://api.openai.com/v1",
      key: "required",
      keyUrl: "https://platform.openai.com/api-keys",
    });
    expect(presetIdFor("https://api.openai.com/v1")).toBe("openai");
    expect(presetIdFor("https://api.openai.com:8443/v1")).toBeNull();
  });

  test("look-alike hosts, other schemes and ports get no preset", () => {
    expect(presetIdFor("https://api.deepseek.com.evil.test/v1")).toBeNull();
    expect(presetIdFor("https://evil-api.deepseek.com/v1")).toBeNull();
    expect(presetIdFor("http://api.deepseek.com/v1")).toBeNull();
    expect(presetIdFor("https://api.deepseek.com:8443/v1")).toBeNull();
    expect(presetIdFor("https://api.anthropic.com.evil.test/v1")).toBeNull();
    expect(presetIdFor("https://api.openai.com.evil.test/v1")).toBeNull();
    expect(presetIdFor("http://api.openai.com/v1")).toBeNull();
    expect(presetIdFor("not a url")).toBeNull();
    expect(presetIdFor("")).toBeNull();
    expect(presetIdFor("http://127.0.0.1:1234/v1")).toBeNull();
  });

  test("ollama matches loopback hosts on port 11434 with http", () => {
    expect(presetIdFor("http://127.0.0.1:11434/v1")).toBe("ollama");
    expect(presetIdFor("http://localhost:11434/v1")).toBe("ollama");
    expect(presetIdFor("http://[::1]:11434/v1")).toBe("ollama");
    expect(presetIdFor("http://localhost:11434/other")).toBe("ollama");
    expect(presetIdFor("https://127.0.0.1:11434/v1")).toBeNull();
    expect(presetIdFor("http://127.0.0.1:11435/v1")).toBeNull();
    expect(presetIdFor("http://127.0.0.1/v1")).toBeNull();
    expect(presetIdFor("http://example.com:11434/v1")).toBeNull();
    expect(presetIdFor("http://127.0.0.1:11434.evil.test/v1")).toBeNull();
  });
});
