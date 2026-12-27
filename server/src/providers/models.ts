import { isRecord } from "../domain/blocks.ts";
import { ERROR_BODY_LIMIT_BYTES, protocolError, readBodyPrefix, statusError } from "./http.ts";
import { ProviderError } from "./types.ts";

export interface ProviderModel {
  readonly id: string;
  readonly name: string;
}

export interface ModelList {
  readonly models: readonly ProviderModel[];
  readonly truncated: boolean;
  readonly suggestedModel: string | null;
  readonly keyVerified: boolean;
}

export const MODELS_TIMEOUT_MS = 10_000;
export const MODELS_BODY_LIMIT_BYTES = 4 * 1024 * 1024;
export const MAX_MODELS = 1000;
export const MAX_MODEL_ID_LENGTH = 200;
export const MAX_MODEL_NAME_LENGTH = 200;

const NON_CHAT_MODEL =
  /(?<![a-z])(?:embed|moderation|whisper|tts|transcri|speech|voice|audio|image|imagine|video|veo|imagen|lyria|nano-banana|omni|ocr|rerank|realtime|live)/i;

const SUGGESTED_PATTERNS: Readonly<Record<string, readonly string[]>> = {
  anthropic: ["^claude-sonnet-"],
  deepseek: ["^deepseek-flash$", "flash"],
  mistral: ["^mistral-medium-latest$", "^mistral-large-latest$", "^mistral-medium"],
  openrouter: ["^anthropic/claude-sonnet-[0-9.]+$"],
  xai: ["^grok-[0-9]+(\\.[0-9]+)?-latest$", "^grok-[0-9]+(\\.[0-9]+)?$"],
  gemini: ["^gemini-helium$", "^gemini-[0-9.]+-flash$"],
  openai: ["^gpt-5(\\.[0-9]+)?$", "^gpt-4\\.1$", "^gpt-4o$", "^o3$"],
};

interface TimedModel {
  readonly model: ProviderModel;
  readonly created: number | null;
}

interface FetchOptions {
  readonly baseUrl: string;
  readonly apiKey?: string | undefined;
  readonly preset: string | null;
}

function trimmedKey(apiKey: string | undefined): string | undefined {
  const key = apiKey?.trim() ?? "";
  return key === "" ? undefined : key;
}

function headersFor(preset: string | null, key: string | undefined): Record<string, string> {
  const headers: Record<string, string> = {};
  if (preset === "anthropic") {
    headers["anthropic-version"] = "2023-06-01";
    if (key !== undefined) headers["x-api-key"] = key;
    return headers;
  }
  if (key !== undefined) headers["Authorization"] = `Bearer ${key}`;
  return headers;
}

function modelsUrl(baseUrl: string, preset: string | null): string {
  const base = baseUrl.replace(/\/+$/, "");
  if (preset === "anthropic") return `${base}/models?limit=1000`;
  return `${base}/models`;
}

function isControlCharacter(char: string): boolean {
  const code = char.codePointAt(0) ?? 0;
  return code <= 0x1f || (code >= 0x7f && code <= 0x9f);
}

function cleanId(raw: string, preset: string | null): string | null {
  let id = raw;
  if (preset === "gemini" && id.startsWith("models/")) id = id.slice("models/".length);
  if (id.length < 1 || id.length > MAX_MODEL_ID_LENGTH) return null;
  for (const char of id) {
    if (isControlCharacter(char)) return null;
  }
  return id;
}

function nameCandidate(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.trim().toWellFormed();
  if (trimmed === "") return null;
  return Array.from(trimmed).slice(0, MAX_MODEL_NAME_LENGTH).join("");
}

function createdValue(entry: Record<string, unknown>): number | null {
  const created = entry["created"];
  if (typeof created === "number" && Number.isFinite(created)) return created;
  const createdAt = entry["created_at"];
  if (typeof createdAt === "string") {
    const parsed = Date.parse(createdAt);
    if (Number.isFinite(parsed)) return parsed;
  }
  return null;
}

function keepModel(entry: Record<string, unknown>, id: string, preset: string): boolean {
  if (NON_CHAT_MODEL.test(id)) return false;
  if (preset === "mistral") {
    const capabilities = entry["capabilities"];
    if (isRecord(capabilities)) {
      if (capabilities["completion_chat"] === false) return false;
      if (capabilities["function_calling"] === false) return false;
    }
  }
  if (preset === "openrouter") {
    if (id.includes(":batch")) return false;
    const supported = entry["supported_parameters"];
    if (Array.isArray(supported) && !supported.includes("tools")) return false;
    const architecture = entry["architecture"];
    if (isRecord(architecture)) {
      const modalities = architecture["output_modalities"];
      if (Array.isArray(modalities) && !modalities.includes("text")) return false;
    }
  }
  return true;
}

function suggestedFor(
  preset: string | null,
  models: readonly TimedModel[],
): string | null {
  if (preset === null || preset === "ollama") {
    return models.length === 1 ? (models[0]?.model.id ?? null) : null;
  }
  const patterns = SUGGESTED_PATTERNS[preset];
  if (patterns === undefined) return null;
  for (const pattern of patterns) {
    const regex = new RegExp(pattern);
    let firstMatch: TimedModel | null = null;
    let best: TimedModel | null = null;
    let bestCreated = Number.NEGATIVE_INFINITY;
    for (const entry of models) {
      if (!regex.test(entry.model.id)) continue;
      if (firstMatch === null) firstMatch = entry;
      if (entry.created !== null && entry.created > bestCreated) {
        bestCreated = entry.created;
        best = entry;
      }
    }
    if (firstMatch !== null) return (best ?? firstMatch).model.id;
  }
  return null;
}

const MODELS_UNPARSEABLE = Symbol("unparseable-models");

function isUnparseable(value: unknown): boolean {
  return value === MODELS_UNPARSEABLE;
}

function parseModelList(body: unknown, preset: string | null): ModelList {
  if (isUnparseable(body) || !isRecord(body) || !Array.isArray(body["data"])) {
    if (preset === null) {
      return { models: [], truncated: false, suggestedModel: null, keyVerified: false };
    }
    throw protocolError();
  }
  const seen = new Set<string>();
  const kept: TimedModel[] = [];
  for (const raw of body["data"]) {
    if (!isRecord(raw)) continue;
    const rawId = raw["id"];
    if (typeof rawId !== "string") continue;
    const id = cleanId(rawId, preset);
    if (id === null) continue;
    if (seen.has(id)) continue;
    if (preset !== null && !keepModel(raw, id, preset)) continue;
    seen.add(id);
    const name =
      nameCandidate(raw["display_name"]) ??
      nameCandidate(raw["name"]) ??
      Array.from(id.toWellFormed()).slice(0, MAX_MODEL_NAME_LENGTH).join("");
    kept.push({ model: { id, name }, created: createdValue(raw) });
  }
  const truncated = kept.length > MAX_MODELS;
  const models = kept.slice(0, MAX_MODELS);
  return {
    models: models.map((entry) => entry.model),
    truncated,
    suggestedModel: suggestedFor(preset, models),
    keyVerified: false,
  };
}

async function requestJson(
  url: string,
  headers: Record<string, string>,
  signal: AbortSignal,
  state: { timedOut: boolean },
  requestSignal: AbortSignal,
): Promise<unknown> {
  let response: Response;
  try {
    response = await fetch(url, { method: "GET", headers, redirect: "error", signal });
  } catch {
    if (requestSignal.aborted) throw requestSignal.reason;
    if (state.timedOut) throw new ProviderError("provider_timeout", "The provider took too long to respond.");
    throw new ProviderError("provider_unreachable", "Could not reach the provider.");
  }
  if (!response.ok) {
    let bodyText: string | undefined;
    if (response.status === 400) {
      try {
        bodyText = await readBodyPrefix(response, ERROR_BODY_LIMIT_BYTES);
      } catch {
        if (requestSignal.aborted) throw requestSignal.reason;
        if (state.timedOut) throw new ProviderError("provider_timeout", "The provider took too long to respond.");
        bodyText = undefined;
      }
    }
    throw statusError(response.status, bodyText);
  }
  if (response.body === null) {
    if (requestSignal.aborted) throw requestSignal.reason;
    if (state.timedOut) throw new ProviderError("provider_timeout", "The provider took too long to respond.");
    return null;
  }
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const result = await reader.read();
      if (result.done) break;
      const value = result.value;
      if (total + value.byteLength > MODELS_BODY_LIMIT_BYTES) {
        try {
          await reader.cancel();
        } catch {
          // The stream is already closed.
        }
        throw protocolError();
      }
      chunks.push(value);
      total += value.byteLength;
    }
  } catch (error) {
    if (error instanceof ProviderError) throw error;
    if (requestSignal.aborted) throw requestSignal.reason;
    if (state.timedOut) throw new ProviderError("provider_timeout", "The provider took too long to respond.");
    throw new ProviderError("provider_unreachable", "Could not reach the provider.");
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  try {
    return JSON.parse(new TextDecoder().decode(bytes)) as unknown;
  } catch {
    return MODELS_UNPARSEABLE;
  }
}

/**
 * Lists chat-capable models of a chat-completions endpoint. Redirects are
 * refused, the call is limited to 10 seconds and the body to 4 MiB.
 */
export async function fetchModels(options: FetchOptions, signal: AbortSignal): Promise<ModelList> {
  const controller = new AbortController();
  const state = { timedOut: false };
  let timer: ReturnType<typeof setTimeout> | undefined;
  const onAbort = (): void => {
    controller.abort(signal.reason);
  };
  if (signal.aborted) {
    controller.abort(signal.reason);
  } else {
    signal.addEventListener("abort", onAbort, { once: true });
  }
  timer = setTimeout(() => {
    state.timedOut = true;
    controller.abort();
  }, MODELS_TIMEOUT_MS);
  const key = trimmedKey(options.apiKey);
  const preset = options.preset;
  const headers = headersFor(preset, key);
  const baseUrl = options.baseUrl.replace(/\/+$/, "");
  try {
    if (preset === "openrouter") {
      // The model list is public there, so only this call proves the key, or that one is missing.
      await requestJson(`${baseUrl}/key`, headers, controller.signal, state, signal);
    }
    let raw: unknown;
    try {
      raw = await requestJson(modelsUrl(baseUrl, preset), headers, controller.signal, state, signal);
    } catch (error) {
      if (
        preset === null &&
        error instanceof ProviderError &&
        (error.status === 404 || error.status === 405 || error.status === 501)
      ) {
        return { models: [], truncated: false, suggestedModel: null, keyVerified: false };
      }
      throw error;
    }
    const parsed = parseModelList(raw, preset);
    const keyVerified = key !== undefined && preset !== null && preset !== "ollama";
    return { ...parsed, keyVerified };
  } finally {
    if (timer !== undefined) clearTimeout(timer);
    signal.removeEventListener("abort", onAbort);
    controller.abort();
  }
}
