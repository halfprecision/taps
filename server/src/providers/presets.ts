export interface ProviderPreset {
  readonly id: string;
  readonly name: string;
  readonly kind: "chat-completions";
  readonly baseUrl: string;
  readonly key: "required" | "none";
  readonly keyUrl: string | null;
}

const PRESETS: readonly ProviderPreset[] = [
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
];

// Not offered: this driver cannot use OpenAI's newest models with tools yet.
const OPENAI: ProviderPreset = {
  id: "openai",
  name: "OpenAI",
  kind: "chat-completions",
  baseUrl: "https://api.openai.com",
  key: "required",
  keyUrl: "https://platform.openai.com/api-keys",
};

const ALL: readonly ProviderPreset[] = [...PRESETS, OPENAI];

export function listPresets(): readonly ProviderPreset[] {
  return PRESETS;
}

function parseUrl(value: string): URL | null {
  try {
    return new URL(value);
  } catch {
    return null;
  }
}

export function presetIdFor(baseUrl: string): string | null {
  const url = parseUrl(baseUrl);
  if (url === null) return null;
  if (
    url.protocol === "http:" &&
    url.port === "11434" &&
    (url.hostname === "127.0.0.1" || url.hostname === "localhost" || url.hostname === "[::1]")
  ) {
    return "ollama";
  }
  for (const preset of ALL) {
    const expected = parseUrl(preset.baseUrl);
    if (expected === null) continue;
    if (url.protocol === expected.protocol && url.hostname === expected.hostname && url.port === expected.port) {
      return preset.id;
    }
  }
  return null;
}
